import Foundation
import Testing
@testable import Wyychaellerli

/// Die Karte „Preise“: Reihenfolge, Umrechnung auf 75 cl, Ersatz durch andere Jahrgänge,
/// Aktionstext und derselbe Gruppenschlüssel wie auf dem Server.
struct CatalogPriceTests {

    private func price(
        _ retailer: String, _ value: Double, key: String = "wine_a", size: Int = 750,
        available: Bool = true, promo: Bool = false, regular: Double = 0, label: String = "", until: Date? = nil
    ) -> CatalogPrice {
        CatalogPrice(id: "\(key)__\(retailer)", wineKey: key, retailer: retailer, price: value, regularPrice: regular,
                     isPromo: promo, promoLabel: label, promoUntil: until, sizeMl: size, available: available)
    }

    @Test func cheapestFirstMeasuredPer75cl() {
        // Der Liter zu 15.90 ist auf 75 cl gerechnet 11.93 und schlägt die Flasche zu 12.95.
        let sorted = CatalogPriceList.sorted([
            price("migros", 14.50), price("denner", 12.95), price("landi", 15.90, size: 1000)
        ])
        #expect(sorted.map(\.retailer) == ["landi", "denner", "migros"])
        #expect(abs(sorted[0].standardPrice - 11.925) < 0.001)
    }

    @Test func unavailableGoLastEvenIfCheaper() {
        let sorted = CatalogPriceList.sorted([price("lidl", 5, available: false), price("migros", 14.50)])
        #expect(sorted.map(\.retailer) == ["migros", "lidl"])
    }

    @Test func samePriceKeepsAStableOrder() {
        let sorted = CatalogPriceList.sorted([price("migros", 10), price("denner", 10)])
        #expect(sorted.map(\.retailer) == ["denner", "migros"])
    }

    @Test func exactVintageWins() {
        let all = [price("migros", 14, key: "wine_a"), price("denner", 9, key: "wine_b")]
        let selection = CatalogPriceList.selection(for: "wine_a", in: all)
        #expect(selection.prices.map(\.retailer) == ["migros"])
        #expect(!selection.otherVintage)
    }

    @Test func otherVintagesStandInOncePerRetailer() {
        // Kein Preis für diesen Jahrgang: andere Jahrgänge, je Händler nur der günstigste.
        let all = [price("denner", 12, key: "wine_b"), price("denner", 11, key: "wine_c"), price("migros", 14, key: "wine_b")]
        let selection = CatalogPriceList.selection(for: "wine_a", in: all)
        #expect(selection.otherVintage)
        #expect(selection.prices.map(\.retailer) == ["denner", "migros"])
        #expect(selection.prices.first?.price == 11)
    }

    @Test func nothingAtAllMeansNoCard() {
        let selection = CatalogPriceList.selection(for: "wine_a", in: [])
        #expect(selection.prices.isEmpty)
        #expect(!selection.otherVintage)
    }

    @Test func collapsedSummaryUsesTheCheapestBottle() {
        // Der Liter ist auf 75 cl gerechnet günstiger, „ab“ nennt aber den Flaschenpreis.
        let prices = [price("landi", 15.90, size: 1000), price("migros", 14.50),
                      price("denner", 12.95, promo: true), price("lidl", 5, available: false)]
        #expect(CatalogPriceList.lowestBottlePrice(prices) == 12.95)
        #expect(CatalogPriceList.lowestIsPromo(prices))
        // Nur andere Grössen: dann deren tiefster Preis.
        #expect(CatalogPriceList.lowestBottlePrice([price("landi", 15.90, size: 1000)]) == 15.90)
        // Nichts mehr erhältlich: kein „ab“.
        #expect(CatalogPriceList.lowestBottlePrice([price("lidl", 5, available: false)]) == nil)
    }

    @Test func groupKeyMatchesTheServer() {
        // Werte aus Tools/wein_import/preise.py (group_key). Weicht einer ab, findet die App
        // keine Preise mehr.
        #expect(CatalogKey.group(producer: "Domaine des Cèdres", name: "Humagne Rouge")
                == "grp_27f47b0a96b7e462461ac8a3a367dd4c")
        #expect(CatalogKey.group(producer: "Weingut Straße", name: "Rosé de Noir")
                == "grp_3bce046c409351d5ead3555ae8d3aed7")
    }

    @Test func strikePriceOnlyForARealDiscount() {
        #expect(price("denner", 12.95, promo: true, regular: 16.95).showsRegularPrice)
        #expect(!price("denner", 12.95, promo: true, regular: 12.95).showsRegularPrice)
        #expect(!price("aldi", 12.95, regular: 16.95).showsRegularPrice)
    }

    @Test func promoEndsAfterItsLastDay() throws {
        let calendar = Calendar(identifier: .gregorian)
        let until = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 12)))
        let promo = price("denner", 12.95, promo: true, until: until)
        #expect(promo.promoIsRunning(on: until.addingTimeInterval(8 * 3600), calendar: calendar))
        #expect(!promo.promoIsRunning(on: until.addingTimeInterval(24 * 3600), calendar: calendar))
        #expect(price("lidl", 9, promo: true).promoIsRunning())
    }

    @MainActor @Test func promoTextPutsAktionBeforeAPercentage() {
        // Setzt die App-Sprache auf Deutsch; der Simulator behält sie sonst zwischen Läufen.
        _ = TestStack.makeContext()
        #expect(price("denner", 9, promo: true, label: "-25%").promoText == "Aktion −25 %")
        #expect(price("landi", 9, promo: true, label: "Top Angebot").promoText == "Top Angebot")
        #expect(price("migros", 9, promo: true).promoText == "Aktion")
    }

    @Test func swissNumbers() {
        #expect(CatalogPrice.formatted(12.9) == "12.90")
        #expect(CatalogPrice.formatted(15.90 * 750 / 1000) == "11.93")
        #expect(CatalogPrice.sizeText(500) == "50 cl")
        #expect(CatalogPrice.sizeText(1000) == "1 l")
        #expect(CatalogPrice.sizeText(1500) == "1.5 l")
    }

    @Test func unknownRetailerGetsItsCodeCapitalised() {
        #expect(Retailer.displayName(for: "denner") == "Denner")
        #expect(Retailer.displayName(for: "neuer") == "Neuer")
    }
}
