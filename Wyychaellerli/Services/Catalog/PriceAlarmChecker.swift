import BackgroundTasks
import CoreData
import Foundation
import OSLog
import UserNotifications

/// Prüft die beobachteten Weine und meldet Treffer als lokale Mitteilung (Docs/Preisalarm.md, 4).
///
/// Zwei Anlässe: iOS weckt die App im Hintergrund (`BGAppRefreshTask`, höchstens einmal am
/// Tag angefragt), und beim Öffnen prüft sie selbst, höchstens alle sechs Stunden. Neue Preise
/// gibt es nur nach dem Wochenlauf am Donnerstag; die übrigen Tage fangen auf, wenn iOS am
/// Donnerstag nicht prüfen lässt.
@MainActor
enum PriceAlarmChecker {

    nonisolated static let taskIdentifier = "ch.sondinetwork.wyychaellerli.priceAlarm"
    static let lastCheckKey = "priceAlarm.lastCheck"
    static let memoryKey = "priceAlarm.memory"
    /// Mindestabstand beim Öffnen der App.
    static let openInterval: TimeInterval = 6 * 3600
    /// Frühestens so spät nach dem Wechsel in den Hintergrund. iOS entscheidet selbst.
    static let backgroundInterval: TimeInterval = 12 * 3600

    private static let logger = Logger(subsystem: "com.weinkeller.app", category: "PriceAlarm")
    private static let store = CatalogStore(containerIdentifier: PersistenceController.cloudContainerIdentifier)
    private static var isRunning = false

    // MARK: Anlässe

    /// Beim Start und beim Zurückkommen in die App.
    static func checkOnOpen(in context: NSManagedObjectContext, now: Date = .now) async {
        if !isForced, let last = UserDefaults.standard.object(forKey: lastCheckKey) as? Date,
           now.timeIntervalSince(last) < openInterval {
            // Erster Start mit den Angeboten: Die Kellerliste braucht einmal Preise.
            if PriceOfferStore.shared.updatedAt == nil { await refreshOffers(in: context, now: now) }
            return
        }
        await check(in: context, now: now)
    }

    /// Muss vor dem Ende von `didFinishLaunching` laufen, sonst verwirft iOS den Auftrag.
    nonisolated static func register() {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            MainActor.assumeIsolated { handle(task) }
        }
    }

    /// Beim Wechsel in den Hintergrund: den nächsten Weckruf anfragen. Ohne Beobachtung oder
    /// mit ausgeschaltetem Preisalarm wird ein offener Auftrag zurückgezogen.
    static func schedule(in context: NSManagedObjectContext) {
        let hasWatches = ((try? context.count(for: PriceWatch.fetchRequest())) ?? 0) > 0
        guard PriceAlarm.isEnabled, hasWatches else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskIdentifier)
            return
        }
        let request = BGAppRefreshTaskRequest(identifier: taskIdentifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: backgroundInterval)
        Task {
            do {
                try await BGTaskScheduler.shared.submitTaskRequest(request)
            } catch {
                // Im Simulator gibt es keine Hintergrundaufträge; dort bleibt nur die Prüfung beim Öffnen.
                logger.info("Hintergrundprüfung nicht angefragt: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    private static func handle(_ task: BGTask) {
        let context = PersistenceController.shared.viewContext
        schedule(in: context)
        let work = Task {
            await check(in: context)
            task.setTaskCompleted(success: !Task.isCancelled)
        }
        task.expirationHandler = { work.cancel() }
    }

    // MARK: Prüfung

    /// Fragt nach Mitteilungen – beim ersten „Beobachten“, nicht beim Start.
    static func requestPermissionIfNeeded() async {
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
        _ = try? await center.requestAuthorization(options: [.alert, .sound])
    }

    /// Eine Prüfung: Preise holen, Regeln anwenden, melden, Stände merken. Gibt die Zahl der
    /// Mitteilungen zurück.
    @discardableResult
    static func check(in context: NSManagedObjectContext, now: Date = .now) async -> Int {
        guard PriceAlarm.isEnabled, !isRunning else { return 0 }
        let watches = PriceWatch.all(in: context).filter { !$0.excluded && !$0.isExpired(now: now) }
        guard !watches.isEmpty else { return 0 }
        isRunning = true
        defer { isRunning = false }

        let groups = Array(Set(watches.map(\.wineGroup)))
        guard let prices = await fetchPrices(groups: groups, watches: watches) else { return 0 }
        UserDefaults.standard.set(now, forKey: lastCheckKey)

        var memory = loadMemory()
        // Ohne Erlaubnis nur die Stände merken: Was nicht gezeigt werden kann, gilt nicht als gemeldet.
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        let mayNotify = status == .authorized || status == .provisional || status == .ephemeral
        var sent = 0
        if mayNotify {
            var directory: CatalogDirectory?
            let cellar = (try? context.fetch(Wine.fetchRequest())) ?? []
            for watch in watches {
                let own = prices.filter { $0.wineGroup == watch.wineGroup }
                let alerts = PriceAlarmRules.evaluate(watch, prices: own, memory: &memory, now: now)
                // Eine Mitteilung je Wein, mit dem günstigsten Treffer. Mehrere Weine zu einer
                // Sammelmitteilung zusammenfassen kommt mit Schritt 5.
                guard let best = alerts.first else { continue }
                var offerVintage = 0
                if best.price.wineKey != watch.wineKey {
                    if directory == nil { directory = CatalogDirectory(entries: CatalogDirectoryStorage.load()) }
                    offerVintage = directory?.entry(id: best.price.wineKey)?.vintage ?? 0
                }
                let cellarVintage = watch.isInCellar(cellar) ? Int(watch.vintage) : 0
                await post(best, watch: watch, offerVintage: offerVintage, cellarVintage: cellarVintage, now: now)
                sent += 1
                if watch.duration == .untilFirstAlert {
                    PriceWatch.remove(watch, in: context)
                }
            }
        }
        memory.record(prices)
        memory.prune(now: now)
        saveMemory(memory)
        PriceOfferStore.shared.update(prices: prices, memory: memory, now: now)
        logger.info("Preisalarm geprüft: \(watches.count) Weine, \(prices.count) Preise, \(sent) Mitteilungen.")
        return sent
    }

    /// Für den Tab „Preisalarm“ der Statistik: Preise holen und merken, ohne zu melden. `force` beim
    /// Herunterziehen; sonst höchstens alle 15 Minuten.
    static func refreshOffers(in context: NSManagedObjectContext, force: Bool = false, now: Date = .now) async {
        guard PriceAlarm.isEnabled, !isRunning else { return }
        if !force, let last = PriceOfferStore.shared.updatedAt, now.timeIntervalSince(last) < 15 * 60 {
            return
        }
        let watches = PriceWatch.all(in: context).filter { !$0.excluded && !$0.isExpired(now: now) }
        guard !watches.isEmpty else { return }
        isRunning = true
        defer { isRunning = false }
        let groups = Array(Set(watches.map(\.wineGroup)))
        guard let prices = await fetchPrices(groups: groups, watches: watches) else { return }
        var memory = loadMemory()
        memory.record(prices)
        memory.prune(now: now)
        saveMemory(memory)
        PriceOfferStore.shared.update(prices: prices, memory: memory, now: now)
    }

    /// `nil` bei einem Fehler: Dann wird nichts gemerkt und beim nächsten Anlass neu versucht.
    private static func fetchPrices(groups: [String], watches: [PriceWatch]) async -> [CatalogPrice]? {
        #if DEBUG
        if ProcessInfo.processInfo.environment["CATALOG_DEMO_PRICES"] == "1" {
            // Der erste Wein ist bei zwei Händlern in Aktion, der zweite bei einem, die übrigen
            // bei keinem: So zeigt der Tab „Preisalarm“ alle Arten von Zeilen.
            return watches.sorted { $0.name < $1.name }.enumerated().flatMap { index, watch in
                var prices = CatalogPrice.demo(wineKey: watch.wineKey)
                if index == 0 {
                    prices.append(CatalogPrice(id: "\(watch.wineKey)__volg", wineKey: watch.wineKey, retailer: "volg",
                                               price: 13.90, regularPrice: 16.90, isPromo: true, promoLabel: "Weinaktion",
                                               promoUntil: Calendar.current.date(byAdding: .day, value: 20, to: .now),
                                               sizeMl: 750, productURL: "https://www.volg.ch/weinshop/",
                                               fetchedAt: prices.first?.fetchedAt))
                }
                return prices.map { price in
                    var price = price
                    price.wineGroup = watch.wineGroup
                    if index > 1, price.isPromo {
                        price.isPromo = false
                        price.price = price.regularPrice
                    }
                    if price.productURL.isEmpty { price.productURL = "https://www.\(price.retailer).ch/" }
                    return price
                }
            }
        }
        #endif
        do {
            return try await store.prices(groups: groups)
        } catch {
            logger.info("Preise für den Preisalarm nicht geladen: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private static func post(
        _ alert: PriceAlert, watch: PriceWatch, offerVintage: Int, cellarVintage: Int, now: Date
    ) async {
        let content = UNMutableNotificationContent()
        content.title = PriceAlarmText.title(alert, name: watch.name)
        content.body = PriceAlarmText.body(alert, offerVintage: offerVintage, cellarVintage: cellarVintage)
        content.sound = .default
        content.threadIdentifier = "priceAlarm"
        content.userInfo = [NotificationRouter.priceWatchKey: watch.wineGroup]
        var trigger: UNNotificationTrigger?
        if !isForced, let date = PriceAlarmRules.deliveryDate(now: now, notifyFromMinutes: PriceAlarm.notifyFromMinutes) {
            let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
            trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        }
        // Eine Kennung je Wein: Eine neuere Meldung ersetzt eine ältere, noch nicht gezeigte.
        let request = UNNotificationRequest(identifier: "priceAlarm.\(watch.wineGroup)", content: content, trigger: trigger)
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            logger.info("Mitteilung nicht angelegt: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: Gedächtnis

    static func loadMemory() -> PriceAlarmMemory {
        guard let data = UserDefaults.standard.data(forKey: memoryKey),
              let memory = try? JSONDecoder().decode(PriceAlarmMemory.self, from: data) else { return .init() }
        return memory
    }

    private static func saveMemory(_ memory: PriceAlarmMemory) {
        if let data = try? JSONEncoder().encode(memory) {
            UserDefaults.standard.set(data, forKey: memoryKey)
        }
    }

    /// Vorführung im Simulator: `PRICE_ALARM_FORCE=1` prüft bei jedem Öffnen und meldet sofort.
    private static var isForced: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["PRICE_ALARM_FORCE"] == "1"
        #else
        false
        #endif
    }
}
