import CoreData
import Foundation
import Observation

/// Die Preise der beobachteten Weine aus der letzten Abfrage, für den Tab „Preisalarm“ der Statistik und die
/// Hinweiszeile in der Kellerliste (Docs/Preisalarm.md, 5).
///
/// Die Kellerliste fragt nie selbst ab: Sie rechnet mit dem, was die Prüfung des Preisalarms
/// zuletzt geholt hat. Der Tab holt beim Öffnen frisch.
@MainActor
@Observable
final class PriceOfferStore {

    static let shared = PriceOfferStore()

    static let pricesKey = "priceAlarm.prices"
    static let updatedKey = "priceAlarm.pricesUpdated"

    private(set) var prices: [CatalogPrice] = []
    private(set) var memory = PriceAlarmMemory()
    private(set) var updatedAt: Date?

    private init() {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: Self.pricesKey),
           let saved = try? JSONDecoder().decode([CatalogPrice].self, from: data) {
            prices = saved
        }
        updatedAt = defaults.object(forKey: Self.updatedKey) as? Date
        memory = PriceAlarmChecker.loadMemory()
    }

    /// Nach jeder Abfrage: Preise und Gedächtnis übernehmen und merken.
    func update(prices: [CatalogPrice], memory: PriceAlarmMemory, now: Date) {
        self.prices = prices
        self.memory = memory
        updatedAt = now
        if let data = try? JSONEncoder().encode(prices) {
            UserDefaults.standard.set(data, forKey: Self.pricesKey)
        }
        UserDefaults.standard.set(now, forKey: Self.updatedKey)
    }

    /// Die Angebote zu diesen Beobachtungen, aus den gemerkten Preisen.
    func offers(for watches: [PriceWatch], now: Date = .now) -> [PriceOffer] {
        PriceOffers.list(watches: watches, prices: prices, memory: memory, now: now)
    }
}
