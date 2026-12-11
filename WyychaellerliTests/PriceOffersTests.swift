import CoreData
import Foundation
import Testing
@testable import Wyychaellerli

/// Angebote im Tab „Preisalarm“ (Docs/Preisalarm.md 5): nur beobachtete Weine, nur was gerade günstiger ist,
/// grösste Ersparnis oben. Hält fest, dass schon Gemeldetes trotzdem erscheint.
@MainActor
struct PriceOffersTests {

    /// Sonntag, 13.12.2026, 05:30 – ein Sonntagslauf.
    private let sunday = Date(timeIntervalSince1970: 1_797_136_200)

    private func target(_ group: String, name: String) -> PriceWatchTarget {
        PriceWatchTarget(wineKey: "\(group)_2024", wineGroup: group, name: name, producer: "Les Perlines", vintage: 2024)
    }

    private func price(
        _ group: String, _ retailer: String, _ value: Double, promo: Bool = false, regular: Double = 0,
        until: Date? = nil, fetched: Date? = nil
    ) -> CatalogPrice {
        CatalogPrice(id: "\(group)_2024__\(retailer)", wineKey: "\(group)_2024", wineGroup: group, retailer: retailer,
                     price: value, regularPrice: regular, isPromo: promo, promoUntil: until, sizeMl: 750,
                     fetchedAt: fetched ?? sunday)
    }

    private func watch(
        _ group: String, name: String, _ settings: PriceWatchSettings = .init(), in context: NSManagedObjectContext
    ) -> PriceWatch {
        PriceWatch.save(settings, for: target(group, name: name), in: context, now: sunday)
    }

    @Test func largestSavingFirstAndOnlyCheaperWines() {
        let context = TestStack.makeContext()
        let a = watch("grp_a", name: "Humagne Rouge", in: context)
        let b = watch("grp_b", name: "Dôle", in: context)
        let c = watch("grp_c", name: "Fendant", in: context)
        let prices = [
            price("grp_a", "denner", 12.95, promo: true, regular: 16.95),   // −24 %
            price("grp_b", "migros", 15.30, promo: true, regular: 18.00),   // −15 %
            price("grp_c", "coop", 11.90)                                    // gewöhnlicher Preis
        ]
        let offers = PriceOffers.list(watches: [c, b, a], prices: prices, memory: .init(), now: sunday)
        #expect(offers.map(\.name) == ["Humagne Rouge", "Dôle"])
        #expect(offers.first?.savingText == "−24 %")
        #expect(offers.first?.comparePrice == 16.95)
    }

    @Test func unwatchedWineNeverAppears() {
        let context = TestStack.makeContext()
        let a = watch("grp_a", name: "Humagne Rouge", in: context)
        let prices = [price("grp_x", "denner", 9.95, promo: true, regular: 19.95)]
        #expect(PriceOffers.list(watches: [a], prices: prices, memory: .init(), now: sunday).isEmpty)
    }

    /// Entscheid 11.12.2026: Ist ein Wein bei mehreren Händlern in Aktion, steht jeder Händler
    /// in einer eigenen Zeile, das beste Angebot zuerst.
    @Test func oneOfferPerRetailerBestFirst() {
        let context = TestStack.makeContext()
        let a = watch("grp_a", name: "Humagne Rouge", in: context)
        let prices = [
            price("grp_a", "denner", 14.95, promo: true, regular: 16.95),
            price("grp_a", "migros", 12.50, promo: true, regular: 16.90),
            price("grp_a", "lidl", 16.00)                                    // ohne Aktion
        ]
        let offers = PriceOffers.list(watches: [a], prices: prices, memory: .init(), now: sunday)
        #expect(offers.map(\.price.retailer) == ["migros", "denner"])
        #expect(Set(offers.map(\.id)).count == 2)
        #expect(PriceOffers.wineCount(offers) == 1)
    }

    /// Die Angebote eines Weins bleiben zusammen, auch wenn ein anderer Wein dazwischen passen würde.
    @Test func offersOfOneWineStayTogether() {
        let context = TestStack.makeContext()
        let a = watch("grp_a", name: "Humagne Rouge", in: context)
        let b = watch("grp_b", name: "Dôle", in: context)
        let prices = [
            price("grp_a", "migros", 12.00, promo: true, regular: 16.00),   // −25 %
            price("grp_a", "denner", 15.20, promo: true, regular: 16.00),   // −5 %
            price("grp_b", "volg", 15.30, promo: true, regular: 18.00)      // −15 %
        ]
        let offers = PriceOffers.list(watches: [b, a], prices: prices, memory: .init(), now: sunday)
        #expect(offers.map(\.id) == ["grp_a__migros", "grp_a__denner", "grp_b__volg"])
        #expect(PriceOffers.wineCount(offers) == 2)
    }

    /// Weine ohne Angebot zeigen „ab“ wie die Karte „Preise“: tiefster Flaschenpreis, wenn
    /// möglich bei 75 cl, nur von erhältlichen und frischen Preisen.
    @Test func cheapestPriceForWatchedWineWithoutOffer() {
        let context = TestStack.makeContext()
        let a = watch("grp_a", name: "Humagne Rouge", in: context)
        var gone = price("grp_a", "aldi", 9.90)
        gone.available = false
        var liter = price("grp_a", "landi", 15.90)
        liter.sizeMl = 1000                                               // auf 75 cl günstiger, zählt nicht
        let prices = [gone, liter, price("grp_a", "migros", 16.50), price("grp_x", "lidl", 5.00)]
        #expect(PriceOffers.cheapest(for: a, prices: prices, now: sunday)?.retailer == "migros")
        #expect(PriceOffers.cheapest(for: a, prices: [liter], now: sunday)?.retailer == "landi")
        #expect(PriceOffers.cheapest(for: a, prices: [gone], now: sunday) == nil)
    }

    @Test func alreadyAlertedStillShows() {
        let context = TestStack.makeContext()
        let a = watch("grp_a", name: "Humagne Rouge", in: context)
        let prices = [price("grp_a", "denner", 12.95, promo: true, regular: 16.95)]
        var memory = PriceAlarmMemory()
        _ = PriceAlarmRules.evaluate(a, prices: prices, memory: &memory, now: sunday)
        #expect(!memory.alerted.isEmpty)
        #expect(PriceOffers.list(watches: [a], prices: prices, memory: memory, now: sunday).count == 1)
    }

    @Test func retailerFilterAndExpiryApply() {
        let context = TestStack.makeContext()
        var settings = PriceWatchSettings()
        settings.retailers = ["migros"]
        let a = watch("grp_a", name: "Humagne Rouge", settings, in: context)
        let prices = [price("grp_a", "denner", 12.95, promo: true, regular: 16.95)]
        #expect(PriceOffers.list(watches: [a], prices: prices, memory: .init(), now: sunday).isEmpty)

        let b = watch("grp_b", name: "Dôle", in: context)
        b.expiresAt = sunday.addingTimeInterval(-60)
        let promo = [price("grp_b", "denner", 12.95, promo: true, regular: 16.95)]
        #expect(PriceOffers.list(watches: [b], prices: promo, memory: .init(), now: sunday).isEmpty)
    }

    @Test func belowWatchShowsTargetAndPromoToo() {
        let context = TestStack.makeContext()
        var settings = PriceWatchSettings()
        settings.condition = .below
        settings.maxPrice = 20
        let a = watch("grp_a", name: "Petite Arvine", settings, in: context)
        let under = PriceOffers.list(watches: [a], prices: [price("grp_a", "aldi", 18.90)], memory: .init(), now: sunday)
        #expect(under.first?.kind == .below(max: 20))
        #expect(under.first?.comparePrice == nil)
        // Über dem Zielpreis, aber in Aktion: günstiger ist günstiger.
        let promo = PriceOffers.list(watches: [a], prices: [price("grp_a", "aldi", 22.00, promo: true, regular: 26.00)],
                                     memory: .init(), now: sunday)
        #expect(promo.first?.kind == .promo)
    }

    @Test func cheaperThanUsualComparesWithUsualPrice() {
        let context = TestStack.makeContext()
        let a = watch("grp_a", name: "Dôle", in: context)
        var memory = PriceAlarmMemory()
        for week in 1...4 {
            memory.record([price("grp_a", "coop", 17.10, fetched: sunday.addingTimeInterval(Double(-week) * 7 * 86_400))])
        }
        let offers = PriceOffers.list(watches: [a], prices: [price("grp_a", "coop", 14.50)], memory: memory, now: sunday)
        #expect(offers.first?.kind == .cheaper(usual: 17.10))
        #expect(offers.first?.comparePrice == 17.10)
    }

    @Test func staleOrEndedNeverShows() {
        let context = TestStack.makeContext()
        let a = watch("grp_a", name: "Humagne Rouge", in: context)
        let stale = price("grp_a", "denner", 12.95, promo: true, regular: 16.95,
                          fetched: sunday.addingTimeInterval(-9 * 86_400))
        let ended = price("grp_a", "migros", 12.95, promo: true, regular: 16.95, until: sunday.addingTimeInterval(-86_400))
        #expect(PriceOffers.list(watches: [a], prices: [stale, ended], memory: .init(), now: sunday).isEmpty)
    }
}
