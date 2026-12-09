import CoreData
import Foundation

/// Ein beobachteter Wein (Preisalarm, Docs/Preisalarm.md 3.2 und 3.4).
///
/// Hängt nicht am Keller: Die Liste gehört der Person und liegt im privaten Speicher, auch
/// wenn der Keller geteilt ist. Der Wein steht als Katalogschlüssel drin, damit sich auch
/// Weine beobachten lassen, die man nicht im Keller hat. Name, Produzent und Jahrgang sind
/// eine Kopie für die Anzeige, falls der Katalog gerade fehlt.
@objc(PriceWatchEntity)
final class PriceWatch: NSManagedObject, Identifiable {

    @nonobjc class func fetchRequest() -> NSFetchRequest<PriceWatch> {
        NSFetchRequest<PriceWatch>(entityName: "PriceWatch")
    }

    @NSManaged var uuid: UUID?
    /// Datensatzname des Katalogeintrags (`CatalogWine.id`).
    @NSManaged var wineKey: String
    /// Schlüssel ohne Jahrgang (`CatalogKey.group`), damit „jeder Jahrgang“ alle findet.
    @NSManaged var wineGroup: String
    @NSManaged var name: String
    @NSManaged var producer: String
    @NSManaged var vintage: Int64
    /// Kellerwein, von dessen Seite aus die Beobachtung angelegt wurde.
    @NSManaged var wineUUID: UUID?
    @NSManaged var anyVintage: Bool
    @NSManaged var conditionRaw: String
    /// Nur bei „unter einem Preis“: Franken je Flasche.
    @NSManaged var maxPrice: Double
    /// Händlerkürzel mit Komma; leer = alle.
    @NSManaged var retailers: String
    @NSManaged var durationRaw: String
    @NSManaged var expiresAt: Date?
    /// Vorgesehen für „Ganzen Keller beobachten“ (später): diesen Wein ausnehmen.
    @NSManaged var excluded: Bool
    @NSManaged var createdAt: Date?

    var id: NSManagedObjectID { objectID }

    var condition: PriceWatchCondition {
        get { PriceWatchCondition(rawValue: conditionRaw) ?? .promo }
        set { conditionRaw = newValue.rawValue }
    }

    var duration: PriceWatchDuration {
        get { PriceWatchDuration(rawValue: durationRaw) ?? .open }
        set { durationRaw = newValue.rawValue }
    }

    var target: PriceWatchTarget {
        PriceWatchTarget(wineKey: wineKey, wineGroup: wineGroup, name: name, producer: producer,
                         vintage: Int(vintage), wineUUID: wineUUID)
    }

    /// „Humagne Rouge 2024“ – oder ohne Jahrgang, wenn jeder Jahrgang zählt.
    var title: String {
        guard !anyVintage, vintage > 0 else { return name }
        return "\(name) \(vintage)"
    }

    /// „jeder Jahrgang“ oder „nur 2024“.
    var vintageText: String {
        anyVintage || vintage <= 0 ? tr("jeder Jahrgang") : tr("nur \(String(vintage))")
    }

    /// Abgelaufen: Nach Ablauf meldet sie nichts mehr, bleibt aber in der Liste stehen.
    func isExpired(now: Date = .now) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now
    }

    /// Nur die Preise, die für diese Beobachtung zählen: Jahrgang und Händler.
    func relevant(_ prices: [CatalogPrice]) -> [CatalogPrice] {
        let codes = Retailer.decode(retailers)
        return prices.filter { price in
            (anyVintage || price.wineKey == wineKey) && (codes.isEmpty || codes.contains(price.retailer))
        }
    }

    // MARK: Lesen

    static func all(in context: NSManagedObjectContext) -> [PriceWatch] {
        let request = fetchRequest()
        request.sortDescriptors = [NSSortDescriptor(key: "name", ascending: true)]
        return (try? context.fetch(request)) ?? []
    }

    /// Die Beobachtung zu einem Wein, gleich welcher Jahrgang beobachtet wird.
    static func existing(group: String, in context: NSManagedObjectContext) -> PriceWatch? {
        guard !group.isEmpty else { return nil }
        let request = fetchRequest()
        request.predicate = NSPredicate(format: "wineGroup == %@", group)
        request.fetchLimit = 1
        return try? context.fetch(request).first
    }

    // MARK: Anlegen und Ändern

    /// Legt die Beobachtung an oder ändert die bestehende desselben Weins. Je Wein gibt es
    /// höchstens eine, sonst zeigte die Detailseite zwei Zustände.
    @discardableResult
    static func save(_ settings: PriceWatchSettings, for target: PriceWatchTarget,
                     in context: NSManagedObjectContext, now: Date = .now) -> PriceWatch {
        let watch: PriceWatch
        if let found = existing(group: target.wineGroup, in: context) {
            watch = found
        } else {
            watch = PriceWatch(context: context)
            // Immer in den privaten Speicher, auch wenn ein geteilter Keller offen ist.
            if let store = PersistenceController.privateStore(of: context) {
                context.assign(watch, to: store)
            }
            watch.uuid = UUID()
            watch.createdAt = now
        }
        watch.wineKey = target.wineKey
        watch.wineGroup = target.wineGroup
        watch.name = target.name
        watch.producer = target.producer
        watch.vintage = Int64(target.vintage)
        if let uuid = target.wineUUID { watch.wineUUID = uuid }
        watch.anyVintage = settings.anyVintage || target.vintage <= 0
        watch.condition = settings.condition
        watch.maxPrice = settings.condition == .below ? max(0, settings.maxPrice) : 0
        watch.retailers = Retailer.encode(settings.retailers)
        // Die Frist läuft ab dem Speichern neu, wenn die Dauer gewechselt hat.
        if watch.duration != settings.duration || watch.isInserted {
            watch.expiresAt = settings.duration.expiry(from: now)
        }
        watch.duration = settings.duration
        context.saveChanges()
        return watch
    }

    static func remove(_ watch: PriceWatch, in context: NSManagedObjectContext) {
        context.delete(watch)
        context.saveChanges()
    }

    // MARK: Keller oder Katalog

    /// Steht der Wein im Keller (mit Flaschen oder im Archiv)? Entscheidet, unter welcher
    /// Überschrift er in der Rubrik steht. Zählt der Kellerwein, von dem aus beobachtet wurde,
    /// oder ein Kellerwein mit demselben Gruppenschlüssel.
    func isInCellar(_ wines: [Wine]) -> Bool {
        if let wineUUID, wines.contains(where: { $0.uuid == wineUUID }) { return true }
        return wines.contains { CatalogKey.group(producer: $0.producer, name: $0.name) == wineGroup }
    }
}

// MARK: - Bausteine

/// Wann eine Beobachtung meldet (Docs/Preisalarm.md 4.3).
enum PriceWatchCondition: String, CaseIterable, Identifiable, Sendable {
    /// Aktion laut Händler oder deutlich günstiger als üblich.
    case promo
    /// Unter einem gewählten Preis.
    case below
    /// Wieder erhältlich, nachdem er weg war.
    case available

    var id: String { rawValue }

    var title: String {
        switch self {
        case .promo: return tr("Aktion oder deutlich günstiger")
        case .below: return tr("Unter einem Preis")
        case .available: return tr("Wieder erhältlich")
        }
    }
}

/// Wie lange eine Beobachtung gilt.
enum PriceWatchDuration: String, CaseIterable, Identifiable, Sendable {
    case open
    case threeMonths
    /// Endet mit der ersten Meldung (Schritt 4).
    case untilFirstAlert

    var id: String { rawValue }

    var title: String {
        switch self {
        case .open: return tr("Bis ich aufhöre")
        case .threeMonths: return tr("3 Monate")
        case .untilFirstAlert: return tr("Bis zur ersten Meldung")
        }
    }

    func expiry(from date: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .threeMonths: return calendar.date(byAdding: .month, value: 3, to: date)
        case .open, .untilFirstAlert: return nil
        }
    }
}

/// Der Wein, um den es geht – aus dem Katalog, einem Kellerwein oder einer Beobachtung.
struct PriceWatchTarget: Hashable, Sendable {
    var wineKey: String
    var wineGroup: String
    var name: String
    var producer: String
    var vintage: Int
    var wineUUID: UUID?

    init(wineKey: String, wineGroup: String, name: String, producer: String, vintage: Int, wineUUID: UUID? = nil) {
        self.wineKey = wineKey
        self.wineGroup = wineGroup
        self.name = name
        self.producer = producer
        self.vintage = vintage
        self.wineUUID = wineUUID
    }

    init(entry: CatalogWine, wine: Wine? = nil) {
        self.init(wineKey: entry.id,
                  wineGroup: CatalogKey.group(producer: entry.producer, name: entry.name),
                  name: entry.name, producer: entry.producer, vintage: entry.vintage,
                  wineUUID: wine?.uuid)
    }

    /// Für die Preisabfrage, wenn der Katalogeintrag gerade nicht greifbar ist.
    var catalogEntry: CatalogWine {
        CatalogWine(id: wineKey, name: name, producer: producer, vintage: vintage, grape: "", region: "",
                    country: "", typeRaw: "", alcoholPercent: 0, source: "")
    }
}

/// Was im Blatt „Preis beobachten“ eingestellt ist, bevor es gespeichert wird.
struct PriceWatchSettings: Equatable, Sendable {
    var anyVintage = true
    var condition: PriceWatchCondition = .promo
    var maxPrice: Double = 0
    /// Leer = alle.
    var retailers: [String] = []
    var duration: PriceWatchDuration = .open

    /// Vorgaben für eine neue Beobachtung: jeder Jahrgang, Aktion, „Meine Händler“, offen.
    static func defaults(myRetailers: String = PriceAlarm.myRetailers) -> PriceWatchSettings {
        PriceWatchSettings(retailers: Retailer.decode(myRetailers))
    }

    init(anyVintage: Bool = true, condition: PriceWatchCondition = .promo, maxPrice: Double = 0,
         retailers: [String] = [], duration: PriceWatchDuration = .open) {
        self.anyVintage = anyVintage
        self.condition = condition
        self.maxPrice = maxPrice
        self.retailers = retailers
        self.duration = duration
    }

    init(_ watch: PriceWatch) {
        self.init(anyVintage: watch.anyVintage, condition: watch.condition, maxPrice: watch.maxPrice,
                  retailers: Retailer.decode(watch.retailers), duration: watch.duration)
    }

    /// „Unter einem Preis“ braucht einen Preis.
    var isComplete: Bool { condition != .below || maxPrice > 0 }
}

/// Einstellungen der Rubrik „Preisalarm“, je Gerät (`UserDefaults`).
enum PriceAlarm {
    /// Hauptschalter (Richard, 8.12.2026): aus = keine Preise, keine Abfragen, keine Mitteilungen.
    static let enabledKey = "priceAlarm.enabled"
    /// Wo man einkauft; Vorgabe für neue Beobachtungen. Leer = alle.
    static let myRetailersKey = "priceAlarm.myRetailers"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    static var myRetailers: String {
        UserDefaults.standard.string(forKey: myRetailersKey) ?? ""
    }

    /// Mitteilungen frühestens ab (Minuten nach Mitternacht). Geprüft wird auch nachts.
    static let notifyFromKey = "priceAlarm.notifyFrom"
    static let defaultNotifyFrom = 8 * 60

    static var notifyFromMinutes: Int {
        UserDefaults.standard.object(forKey: notifyFromKey) as? Int ?? defaultNotifyFrom
    }
}
