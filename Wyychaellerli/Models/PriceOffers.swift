import Foundation

// Seite „Angebote“ (Docs/Preisalarm.md, 5): beobachtete Weine, die gerade günstiger sind.
// Dieselben Regeln wie die Mitteilungen, aber ohne Gedächtnis „schon gemeldet“: Die Seite
// zeigt, was jetzt gilt, auch wenn es längst gemeldet wurde.

/// Ein beobachteter Wein mit seinem besten Angebot.
struct PriceOffer: Identifiable, Equatable, Sendable {

    var group: String
    var name: String
    var producer: String
    var price: CatalogPrice
    var kind: PriceAlert.Kind

    var id: String { group }

    /// Der Preis in der Zeile: bei einer Aktion der Flaschenpreis wie beim Händler, sonst auf
    /// 75 cl gerechnet, weil damit verglichen wurde.
    var shownPrice: Double {
        if case .promo = kind { return price.price }
        return price.standardPrice
    }

    /// Zum Durchstreichen: der alte Preis der Aktion oder der übliche Preis.
    var comparePrice: Double? {
        switch kind {
        case .promo: return price.showsRegularPrice ? price.regularPrice : nil
        case .cheaper(let usual): return usual
        case .below, .available: return nil
        }
    }

    /// Ersparnis als Anteil (0.24 = 24 %), für die Reihenfolge. Ohne Vergleichspreis 0.
    var saving: Double {
        switch kind {
        case .promo:
            return price.showsRegularPrice ? 1 - price.price / price.regularPrice : 0
        case .cheaper(let usual):
            return usual > 0 ? 1 - price.standardPrice / usual : 0
        case .below(let limit):
            return limit > 0 ? Swift.max(0, 1 - price.standardPrice / limit) : 0
        case .available:
            return 0
        }
    }

    /// „−24 %“ für die Hinweiszeile, `nil` ohne Vergleichspreis.
    var savingText: String? {
        let percent = Int((saving * 100).rounded())
        return percent > 0 ? "−\(percent) %" : nil
    }
}

enum PriceOffers {

    /// Je beobachteten Wein das beste Angebot, grösste Ersparnis oben.
    ///
    /// Es zählt die Bedingung der Beobachtung. Eine Aktion oder ein deutlich tieferer Preis
    /// zählt auch bei „unter einem Preis“ und „wieder erhältlich“: Günstiger ist günstiger.
    /// „Wieder erhältlich“ allein ist kein Angebot.
    static func list(
        watches: [PriceWatch], prices: [CatalogPrice], memory: PriceAlarmMemory,
        now: Date, calendar: Calendar = .current
    ) -> [PriceOffer] {
        var offers: [PriceOffer] = []
        for watch in watches where !watch.excluded && !watch.isExpired(now: now) {
            let own = watch.relevant(prices.filter { $0.wineGroup == watch.wineGroup })
            var best: PriceOffer?
            for price in own where PriceAlarmRules.isFresh(price, now: now) {
                let earlier = memory.earlier(than: price, calendar: calendar)
                var kind = PriceAlarmRules.kind(for: price, condition: watch.condition, maxPrice: watch.maxPrice,
                                                earlier: earlier, now: now)
                if kind == .available { kind = nil }
                if kind == nil, watch.condition != .promo {
                    kind = PriceAlarmRules.kind(for: price, condition: .promo, maxPrice: 0, earlier: earlier, now: now)
                }
                guard let kind else { continue }
                let offer = PriceOffer(group: watch.wineGroup, name: watch.name, producer: watch.producer,
                                       price: price, kind: kind)
                if let current = best, !isBetter(offer, than: current) { continue }
                best = offer
            }
            if let best { offers.append(best) }
        }
        return offers.sorted { a, b in
            if abs(a.saving - b.saving) > 0.0001 { return a.saving > b.saving }
            return a.name.localizedStandardCompare(b.name) == .orderedAscending
        }
    }

    private static func isBetter(_ offer: PriceOffer, than other: PriceOffer) -> Bool {
        if abs(offer.saving - other.saving) > 0.0001 { return offer.saving > other.saving }
        if offer.price.standardPrice != other.price.standardPrice {
            return offer.price.standardPrice < other.price.standardPrice
        }
        return offer.price.retailer < other.price.retailer
    }
}
