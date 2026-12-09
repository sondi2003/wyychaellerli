import CoreData
import Foundation
import Testing
@testable import Wyychaellerli

/// Preisalarm, Schritt 4: wann eine Beobachtung meldet (Docs/Preisalarm.md 4.3). Hält fest:
/// alte Daten melden nie, dieselbe Aktion nur einmal, „deutlich günstiger“ erst mit Verlauf,
/// Händlerfilter, Ablauf und die Uhrzeit.
@MainActor
struct PriceAlarmTests {

    private let calendar = Calendar(identifier: .gregorian)
    /// Sonntag, 13.12.2026, 05:30 – ein Sonntagslauf.
    private let sunday = Date(timeIntervalSince1970: 1_797_136_200)
    private let target = PriceWatchTarget(
        wineKey: "wine_a", wineGroup: "grp_a", name: "Humagne Rouge", producer: "Les Perlines", vintage: 2024)

    private func price(
        _ retailer: String, _ value: Double, key: String = "wine_a", promo: Bool = false,
        regular: Double = 0, until: Date? = nil, available: Bool = true, size: Int = 750, fetched: Date? = nil
    ) -> CatalogPrice {
        CatalogPrice(id: "\(key)__\(retailer)", wineKey: key, wineGroup: "grp_a", retailer: retailer, price: value,
                     regularPrice: regular, isPromo: promo, promoUntil: until, sizeMl: size,
                     available: available, fetchedAt: fetched ?? sunday)
    }

    /// Dasselbe beim Händler „denner“.
    private func price(
        _ value: Double, key: String = "wine_a", promo: Bool = false, regular: Double = 0, until: Date? = nil,
        available: Bool = true, size: Int = 750, fetched: Date? = nil
    ) -> CatalogPrice {
        price("denner", value, key: key, promo: promo, regular: regular, until: until, available: available,
              size: size, fetched: fetched)
    }

    private func weeks(_ n: Int) -> Date { sunday.addingTimeInterval(Double(n) * 7 * 86_400) }

    private func watch(_ settings: PriceWatchSettings = .init(), in context: NSManagedObjectContext) -> PriceWatch {
        PriceWatch.save(settings, for: target, in: context, now: sunday)
    }

    @Test func promoAlertsOnceAndAgainOnlyIfCheaper() {
        let context = TestStack.makeContext()
        let watch = watch(in: context)
        var memory = PriceAlarmMemory()
        let until = weeks(1)
        let first = PriceAlarmRules.evaluate(watch, prices: [price(12.95, promo: true, regular: 16.95, until: until)],
                                             memory: &memory, now: sunday)
        #expect(first.map(\.kind) == [.promo])
        // Dieselbe Aktion am nächsten Tag: still.
        let again = PriceAlarmRules.evaluate(watch, prices: [price(12.95, promo: true, regular: 16.95, until: until)],
                                             memory: &memory, now: sunday.addingTimeInterval(86_400))
        #expect(again.isEmpty)
        // Weiterer Preissturz in derselben Aktion: meldet wieder.
        let cheaper = PriceAlarmRules.evaluate(watch, prices: [price(11.50, promo: true, regular: 16.95, until: until)],
                                               memory: &memory, now: sunday.addingTimeInterval(2 * 86_400))
        #expect(cheaper.count == 1)
    }

    @Test func staleDataNeverAlerts() {
        let context = TestStack.makeContext()
        let watch = watch(in: context)
        var memory = PriceAlarmMemory()
        let old = price(9.95, promo: true, fetched: sunday)
        // Acht Tage gehen noch, neun nicht mehr.
        #expect(!PriceAlarmRules.evaluate(watch, prices: [old], memory: &memory, now: sunday.addingTimeInterval(8 * 86_400 - 60)).isEmpty)
        var fresh = PriceAlarmMemory()
        #expect(PriceAlarmRules.evaluate(watch, prices: [old], memory: &fresh, now: sunday.addingTimeInterval(9 * 86_400)).isEmpty)
    }

    @Test func endedPromoNeverAlerts() {
        let context = TestStack.makeContext()
        let watch = watch(in: context)
        var memory = PriceAlarmMemory()
        let ended = price(9.95, promo: true, until: sunday.addingTimeInterval(-86_400))
        #expect(PriceAlarmRules.evaluate(watch, prices: [ended], memory: &memory, now: sunday).isEmpty)
    }

    @Test func cheaperNeedsHistory() {
        let context = TestStack.makeContext()
        let watch = watch(in: context)
        var memory = PriceAlarmMemory()
        // Erste Woche: kein Verlauf, also nichts – obwohl 12.00 günstig wäre.
        #expect(PriceAlarmRules.evaluate(watch, prices: [price(12.00, fetched: sunday)], memory: &memory, now: sunday).isEmpty)
        memory = PriceAlarmMemory()
        memory.record([price(16.00, fetched: weeks(-2))], calendar: calendar)
        memory.record([price(16.00, fetched: weeks(-1))], calendar: calendar)
        // 14 Prozent darunter reicht nicht, 15 Prozent schon.
        #expect(PriceAlarmRules.evaluate(watch, prices: [price(13.76)], memory: &memory, now: sunday, calendar: calendar).isEmpty)
        let hit = PriceAlarmRules.evaluate(watch, prices: [price(13.60)], memory: &memory, now: sunday, calendar: calendar)
        #expect(hit.map(\.kind) == [.cheaper(usual: 16.00)])
    }

    @Test func usualPriceIsTheMedian() {
        let samples = [16.0, 15.0, 30.0].map { PriceSample(day: sunday, price: $0, available: true) }
        #expect(PriceAlarmRules.usualPrice(samples) == 16.0)
        let gone = PriceSample(day: sunday, price: 5, available: false)
        #expect(PriceAlarmRules.usualPrice([gone]) == nil)
    }

    @Test func belowCountsPerStandardBottle() {
        let context = TestStack.makeContext()
        let watch = watch(.init(condition: .below, maxPrice: 12), in: context)
        var memory = PriceAlarmMemory()
        // Der Liter zu 15.90 ist auf 75 cl 11.93: unter 12.
        let alerts = PriceAlarmRules.evaluate(watch, prices: [price("landi", 15.90, size: 1000), price(12.50)],
                                              memory: &memory, now: sunday)
        #expect(alerts.map(\.price.retailer) == ["landi"])
    }

    @Test func belowAlertsAgainAfterGoingAbove() {
        let context = TestStack.makeContext()
        let watch = watch(.init(condition: .below, maxPrice: 10), in: context)
        var memory = PriceAlarmMemory()
        #expect(PriceAlarmRules.evaluate(watch, prices: [price(9.50)], memory: &memory, now: sunday).count == 1)
        #expect(PriceAlarmRules.evaluate(watch, prices: [price(9.50, fetched: weeks(1))], memory: &memory, now: weeks(1)).isEmpty)
        #expect(PriceAlarmRules.evaluate(watch, prices: [price(11.00, fetched: weeks(2))], memory: &memory, now: weeks(2)).isEmpty)
        #expect(PriceAlarmRules.evaluate(watch, prices: [price(9.50, fetched: weeks(3))], memory: &memory, now: weeks(3)).count == 1)
    }

    @Test func availableAgainNeedsAGap() {
        let context = TestStack.makeContext()
        let watch = watch(.init(condition: .available), in: context)
        var memory = PriceAlarmMemory()
        // Ohne früheren Stand weiss niemand, ob er weg war.
        #expect(PriceAlarmRules.evaluate(watch, prices: [price(14.50)], memory: &memory, now: sunday).isEmpty)
        memory.record([price(14.50, available: false, fetched: weeks(-1))], calendar: calendar)
        let hit = PriceAlarmRules.evaluate(watch, prices: [price(14.50)], memory: &memory, now: sunday, calendar: calendar)
        #expect(hit.map(\.kind) == [.available])
    }

    @Test func retailerFilterAndVintage() {
        let context = TestStack.makeContext()
        let watch = watch(.init(anyVintage: false, retailers: ["migros"]), in: context)
        var memory = PriceAlarmMemory()
        let prices = [price("denner", 9, promo: true), price("migros", 9, key: "wine_b", promo: true),
                      price("migros", 10, promo: true)]
        let alerts = PriceAlarmRules.evaluate(watch, prices: prices, memory: &memory, now: sunday)
        #expect(alerts.map(\.price.id) == ["wine_a__migros"])
    }

    @Test func expiredWatchIsSilent() {
        let context = TestStack.makeContext()
        let watch = watch(.init(duration: .threeMonths), in: context)
        var memory = PriceAlarmMemory()
        let later = calendar.date(byAdding: .month, value: 4, to: sunday)!
        #expect(PriceAlarmRules.evaluate(watch, prices: [price(9, promo: true, fetched: later)], memory: &memory, now: later).isEmpty)
    }

    @Test func historyKeepsEightWeeksAndOneSamplePerDay() {
        var memory = PriceAlarmMemory()
        for n in -10...0 { memory.record([price(Double(20 + n), fetched: weeks(n))], calendar: calendar) }
        memory.record([price(5, fetched: sunday.addingTimeInterval(3600))], calendar: calendar)
        let samples = memory.history["wine_a__denner"] ?? []
        #expect(samples.count == 8)
        #expect(samples.last?.price == 5)
        #expect(memory.earlier(than: price(5), calendar: calendar).count == 7)
    }

    @Test func deliveryWaitsForTheMorning() {
        let start = calendar.startOfDay(for: sunday)
        let night = start.addingTimeInterval(5.5 * 3600)
        #expect(PriceAlarmRules.deliveryDate(now: night, notifyFromMinutes: 480, calendar: calendar) == start.addingTimeInterval(8 * 3600))
        #expect(PriceAlarmRules.deliveryDate(now: start.addingTimeInterval(9 * 3600), notifyFromMinutes: 480, calendar: calendar) == nil)
    }

    @Test func notificationText() {
        _ = TestStack.makeContext()
        let until = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14))!
        let promo = PriceAlert(group: "grp_a", price: price(12.95, promo: true, regular: 16.95, until: until), kind: .promo)
        #expect(PriceAlarmText.title(promo, name: "Humagne Rouge") == "Humagne Rouge in Aktion")
        let body = PriceAlarmText.body(promo, offerVintage: 2025, cellarVintage: 2024)
        #expect(body.hasPrefix("Denner: 12.95 statt 16.95. Gilt bis "))
        #expect(!body.contains(".."))
        #expect(body.hasSuffix("Jahrgang 2025 (dein Keller: 2024)."))
        let below = PriceAlert(group: "grp_a", price: price("lidl", 9.5), kind: .below(max: 10))
        #expect(PriceAlarmText.title(below, name: "Fendant") == "Fendant unter 10.00")
        #expect(PriceAlarmText.body(below) == "Lidl: 9.50. Du wolltest höchstens 10.00.")
        let back = PriceAlert(group: "grp_a", price: price("migros", 14.5), kind: .available)
        #expect(PriceAlarmText.body(back) == "Migros führt ihn wieder: 14.50.")
    }

    @Test func routerOpensTheWine() {
        let target = NotificationRouter.destination(for: [NotificationRouter.priceWatchKey: "grp_a"])
        #expect(target == .priceWatch(group: "grp_a"))
        #expect(target?.opensWine == true)
        #expect(NotificationRouter.Destination.mySubmissions.opensWine == false)
    }
}
