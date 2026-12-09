import CoreData
import Foundation
import Testing
@testable import Wyychaellerli

/// Preisalarm, Schritt 3 (Beobachten ohne Meldung): Vorgaben, je Wein höchstens eine
/// Beobachtung, Händler, Dauer und die Einteilung in Keller und Katalog.
@MainActor
struct PriceWatchTests {

    private let target = PriceWatchTarget(
        wineKey: "wine_a", wineGroup: CatalogKey.group(producer: "Les Perlines", name: "Humagne Rouge"),
        name: "Humagne Rouge", producer: "Les Perlines", vintage: 2024)

    private func price(_ retailer: String, _ value: Double, key: String = "wine_a") -> CatalogPrice {
        CatalogPrice(id: "\(key)__\(retailer)", wineKey: key, retailer: retailer, price: value)
    }

    @Test func defaultsNeedOnlyOneTap() {
        // Jeder Jahrgang, Aktion, alle Händler, bis ich aufhöre – entschieden 9.12.2026.
        let settings = PriceWatchSettings.defaults(myRetailers: "")
        #expect(settings.anyVintage)
        #expect(settings.condition == .promo)
        #expect(settings.retailers.isEmpty)
        #expect(settings.duration == .open)
        #expect(settings.isComplete)
    }

    @Test func myRetailersBecomeTheDefault() {
        #expect(PriceWatchSettings.defaults(myRetailers: "denner,migros").retailers == ["migros", "denner"])
    }

    @Test func belowNeedsAPrice() {
        var settings = PriceWatchSettings(condition: .below)
        #expect(!settings.isComplete)
        settings.maxPrice = 12.9
        #expect(settings.isComplete)
    }

    @Test func savingTwiceKeepsOneWatchPerWine() {
        let context = TestStack.makeContext()
        PriceWatch.save(.init(), for: target, in: context)
        // Ein anderer Jahrgang desselben Weins ändert die bestehende Beobachtung.
        var other = target
        other.wineKey = "wine_b"
        other.vintage = 2025
        PriceWatch.save(.init(anyVintage: false), for: other, in: context)
        let all = PriceWatch.all(in: context)
        #expect(all.count == 1)
        #expect(all.first?.wineKey == "wine_b")
        #expect(all.first?.anyVintage == false)
        #expect(all.first?.vintageText == "nur 2025")
    }

    @Test func withoutVintageAlwaysAnyVintage() {
        let context = TestStack.makeContext()
        var noVintage = target
        noVintage.vintage = 0
        let watch = PriceWatch.save(.init(anyVintage: false), for: noVintage, in: context)
        #expect(watch.anyVintage)
        #expect(watch.vintageText == "jeder Jahrgang")
    }

    @Test func maxPriceOnlyCountsForBelow() {
        let context = TestStack.makeContext()
        let watch = PriceWatch.save(.init(condition: .promo, maxPrice: 10), for: target, in: context)
        #expect(watch.maxPrice == 0)
        PriceWatch.save(.init(condition: .below, maxPrice: 10), for: target, in: context)
        #expect(watch.maxPrice == 10)
    }

    @Test func threeMonthsSetsAnEnd() throws {
        let context = TestStack.makeContext()
        let start = Date(timeIntervalSince1970: 1_796_731_200) // 9.12.2026
        let watch = PriceWatch.save(.init(duration: .threeMonths), for: target, in: context, now: start)
        let end = try #require(watch.expiresAt)
        #expect(Calendar.current.dateComponents([.month], from: start, to: end).month == 3)
        #expect(!watch.isExpired(now: start))
        #expect(watch.isExpired(now: end))
        // Zurück auf „bis ich aufhöre“: keine Frist mehr.
        PriceWatch.save(.init(duration: .open), for: target, in: context, now: start)
        #expect(watch.expiresAt == nil)
    }

    @Test func removeDeletesIt() {
        let context = TestStack.makeContext()
        let watch = PriceWatch.save(.init(), for: target, in: context)
        PriceWatch.remove(watch, in: context)
        #expect(PriceWatch.all(in: context).isEmpty)
        #expect(PriceWatch.existing(group: target.wineGroup, in: context) == nil)
    }

    @Test func relevantPricesFollowVintageAndRetailers() {
        let context = TestStack.makeContext()
        let prices = [price("migros", 14), price("denner", 12), price("lidl", 9, key: "wine_b")]
        let watch = PriceWatch.save(.init(), for: target, in: context)
        #expect(watch.relevant(prices).count == 3)
        PriceWatch.save(.init(anyVintage: false), for: target, in: context)
        #expect(watch.relevant(prices).map(\.retailer).sorted() == ["denner", "migros"])
        PriceWatch.save(.init(anyVintage: false, retailers: ["denner"]), for: target, in: context)
        #expect(watch.relevant(prices).map(\.retailer) == ["denner"])
    }

    @Test func retailerListStoresAllAsEmpty() {
        #expect(Retailer.encode(Retailer.all) == "")
        #expect(Retailer.encode([]) == "")
        #expect(Retailer.encode(["lidl", "migros"]) == "migros,lidl")
        #expect(Retailer.decode("lidl, unbekannt,migros") == ["migros", "lidl"])
        #expect(Retailer.summary("") == "Alle")
        #expect(Retailer.summary("migros,denner") == "Migros, Denner")
        #expect(Retailer.summary("migros,denner,aldi") == "3 Händler")
    }

    @Test func cellarOrCatalog() {
        let context = TestStack.makeContext()
        let watch = PriceWatch.save(.init(), for: target, in: context)
        #expect(!watch.isInCellar([]))
        // Derselbe Wein im Keller, anderer Jahrgang, auch im Archiv: zählt zum Keller.
        let wine = TestStack.makeWine(in: context, name: "Humagne Rouge", producer: "Les Perlines",
                                      vintage: 2021, isArchived: true)
        #expect(watch.isInCellar([wine]))
        // Über den Strichcode gefunden, mit anderem Namen im Keller: zählt über die Kennung.
        let other = TestStack.makeWine(in: context, name: "Humagne", producer: "Perlines")
        #expect(!watch.isInCellar([other]))
        var fromCellar = target
        fromCellar.wineUUID = other.uuid
        PriceWatch.save(.init(), for: fromCellar, in: context)
        #expect(watch.isInCellar([other]))
    }

    @Test func mainSwitchIsOnByDefault() {
        let defaults = UserDefaults.standard
        let stored = defaults.object(forKey: PriceAlarm.enabledKey)
        defer { defaults.set(stored, forKey: PriceAlarm.enabledKey) }
        defaults.removeObject(forKey: PriceAlarm.enabledKey)
        #expect(PriceAlarm.isEnabled)
        defaults.set(false, forKey: PriceAlarm.enabledKey)
        #expect(!PriceAlarm.isEnabled)
    }

    @Test func priceEntryAcceptsCommaAndPoint() {
        #expect(PriceWatchEditor.price(from: "12.90") == 12.9)
        #expect(PriceWatchEditor.price(from: " 12,5 ") == 12.5)
        #expect(PriceWatchEditor.price(from: "0") == nil)
        #expect(PriceWatchEditor.price(from: "zwölf") == nil)
    }
}
