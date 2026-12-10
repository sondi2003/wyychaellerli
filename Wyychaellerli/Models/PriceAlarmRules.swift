import Foundation

// Preisalarm, Schritt 4 (Docs/Preisalarm.md, 4): wann eine Beobachtung meldet. Ohne UI, ohne
// CloudKit und ohne Mitteilungszentrale, damit die Regeln testbar sind.

/// Ein Preis aus dem Wochenlauf, den sich das Gerät merkt.
///
/// Der Server kennt nur den Preis von heute. „Deutlich günstiger“ und „wieder erhältlich“
/// brauchen den Vergleich mit früheren Wochen; deshalb führt jedes Gerät seine eigene Liste
/// (entschieden 9.12.2026, Weg A). Sie gehört nicht in die Synchronisation.
struct PriceSample: Codable, Equatable, Sendable {
    var day: Date
    /// Preis je 75 cl.
    var price: Double
    var available: Bool
}

/// Was das Gerät über frühere Preise und Meldungen weiss.
struct PriceAlarmMemory: Codable, Equatable, Sendable {

    /// Je Preis (`CatalogPrice.id`, also Eintrag und Händler) die Stände der letzten Wochen.
    var history: [String: [PriceSample]] = [:]
    /// Schon gemeldet: Schlüssel aus Preis, Bedingung und Aktionsende → gemeldeter Preis.
    var alerted: [String: AlertRecord] = [:]

    struct AlertRecord: Codable, Equatable, Sendable {
        var price: Double
        var date: Date
    }

    /// So weit reicht der „übliche Preis“ zurück.
    static let weeks = 8

    /// Die Stände vor dem Abruf dieses Preises. Der heutige zählt nie mit.
    func earlier(than price: CatalogPrice, calendar: Calendar = .current) -> [PriceSample] {
        guard let fetched = price.fetchedAt else { return [] }
        let day = calendar.startOfDay(for: fetched)
        return (history[price.id] ?? []).filter { $0.day < day }
    }

    /// Merkt sich die Preise dieses Abrufs. Ein Tag zählt einmal, ein zweiter Abruf am selben
    /// Tag ersetzt den ersten.
    mutating func record(_ prices: [CatalogPrice], calendar: Calendar = .current) {
        for price in prices {
            guard let fetched = price.fetchedAt else { continue }
            let day = calendar.startOfDay(for: fetched)
            var samples = (history[price.id] ?? []).filter { $0.day != day }
            samples.append(PriceSample(day: day, price: price.standardPrice, available: price.available))
            let limit = calendar.date(byAdding: .day, value: -7 * Self.weeks, to: day) ?? day
            history[price.id] = samples.filter { $0.day > limit }.sorted { $0.day < $1.day }
        }
    }

    /// Räumt auf: Meldungen nach einem halben Jahr, Preise, die seit zehn Wochen keiner mehr abfragt.
    mutating func prune(now: Date) {
        alerted = alerted.filter { now.timeIntervalSince($0.value.date) < 183 * 86_400 }
        history = history.filter { _, samples in
            guard let last = samples.last else { return false }
            return now.timeIntervalSince(last.day) < 70 * 86_400
        }
    }
}

/// Ein Treffer: Diese Beobachtung meldet diesen Preis.
struct PriceAlert: Equatable, Sendable {

    enum Kind: Equatable, Sendable {
        /// Aktion laut Händler.
        case promo
        /// Ohne Aktion, aber deutlich unter dem üblichen Preis.
        case cheaper(usual: Double)
        case below(max: Double)
        case available
    }

    var group: String
    var price: CatalogPrice
    var kind: Kind
}

enum PriceAlarmRules {

    /// Ein Wochenlauf plus ein Tag Reserve. Ist ein Händler ausgefallen, melden seine alten
    /// Daten nie.
    static let maxAge: TimeInterval = 8 * 86_400
    /// „Deutlich günstiger“: mindestens so viel unter dem üblichen Preis.
    static let cheaperShare = 0.15

    /// Der übliche Preis: der Median der erhältlichen früheren Stände. Ein einzelner
    /// Ausreisser verschiebt ihn nicht.
    static func usualPrice(_ samples: [PriceSample]) -> Double? {
        let values = samples.filter(\.available).map(\.price).sorted()
        guard !values.isEmpty else { return nil }
        let middle = values.count / 2
        return values.count.isMultiple(of: 2) ? (values[middle - 1] + values[middle]) / 2 : values[middle]
    }

    static func isFresh(_ price: CatalogPrice, now: Date) -> Bool {
        guard let fetched = price.fetchedAt else { return false }
        return now.timeIntervalSince(fetched) <= maxAge
    }

    /// Trifft die Bedingung auf diesen Preis zu? Nicht erhältliche Preise und abgelaufene
    /// Aktionen melden nie.
    static func kind(
        for price: CatalogPrice, condition: PriceWatchCondition, maxPrice: Double,
        earlier: [PriceSample], now: Date
    ) -> PriceAlert.Kind? {
        guard price.available else { return nil }
        if price.isPromo, !price.promoIsRunning(on: now) { return nil }
        switch condition {
        case .promo:
            if price.isPromo { return .promo }
            if let usual = usualPrice(earlier), price.standardPrice <= usual * (1 - cheaperShare) {
                return .cheaper(usual: usual)
            }
            return nil
        case .below:
            return maxPrice > 0 && price.standardPrice <= maxPrice + 0.001 ? .below(max: maxPrice) : nil
        case .available:
            guard let last = earlier.last, !last.available else { return nil }
            return .available
        }
    }

    /// Prüft eine Beobachtung gegen die Preise ihres Weins. Gibt die neuen Treffer zurück,
    /// günstigster zuerst, und führt die Liste der gemeldeten nach.
    ///
    /// Dieselbe Aktion meldet nur einmal; fällt der Preis in derselben Aktion weiter, meldet sie
    /// wieder. Trifft die Bedingung nicht mehr zu, wird der Eintrag gelöscht: Kommt der Wein
    /// später wieder unter den Preis, meldet er sich wieder.
    static func evaluate(
        _ watch: PriceWatch, prices: [CatalogPrice], memory: inout PriceAlarmMemory,
        now: Date, calendar: Calendar = .current
    ) -> [PriceAlert] {
        guard !watch.excluded, !watch.isExpired(now: now) else { return [] }
        var alerts: [PriceAlert] = []
        for price in watch.relevant(prices) where isFresh(price, now: now) {
            let base = "\(price.id)|\(watch.conditionRaw)|"
            guard let kind = kind(for: price, condition: watch.condition, maxPrice: watch.maxPrice,
                                  earlier: memory.earlier(than: price, calendar: calendar), now: now) else {
                memory.alerted = memory.alerted.filter { !$0.key.hasPrefix(base) }
                continue
            }
            let until = price.promoUntil.map { String(Int(calendar.startOfDay(for: $0).timeIntervalSince1970)) } ?? ""
            let key = base + until
            if let record = memory.alerted[key], price.standardPrice >= record.price - 0.005 { continue }
            memory.alerted[key] = .init(price: price.standardPrice, date: now)
            alerts.append(PriceAlert(group: watch.wineGroup, price: price, kind: kind))
        }
        return alerts.sorted { $0.price.standardPrice < $1.price.standardPrice }
    }

    /// Wann die Mitteilung erscheint: vor der eingestellten Zeit auf diese Zeit gelegt, danach
    /// sofort (`nil`). So kommt nachts nichts.
    static func deliveryDate(now: Date, notifyFromMinutes: Int, calendar: Calendar = .current) -> Date? {
        let start = calendar.startOfDay(for: now)
        guard let from = calendar.date(byAdding: .minute, value: notifyFromMinutes, to: start), now < from else {
            return nil
        }
        return from
    }
}

// MARK: - Text der Mitteilung

enum PriceAlarmText {

    static func title(_ alert: PriceAlert, name: String) -> String {
        switch alert.kind {
        case .promo: return tr("\(name) in Aktion")
        case .cheaper: return tr("\(name) deutlich günstiger")
        case .below(let max): return tr("\(name) unter \(CatalogPrice.formatted(max))")
        case .available: return tr("\(name) wieder erhältlich")
        }
    }

    /// Händler, Preis und was dazu gehört. `offerVintage` ist der Jahrgang des Angebots, wenn er
    /// von dem der Beobachtung abweicht; `cellarVintage` der eigene, wenn der Wein im Keller liegt.
    static func body(_ alert: PriceAlert, offerVintage: Int = 0, cellarVintage: Int = 0) -> String {
        let price = alert.price
        let retailer = Retailer.displayName(for: price.retailer)
        let amount = CatalogPrice.formatted(price.standardPrice)
        var parts: [String] = []
        switch alert.kind {
        case .promo:
            if price.regularPrice > price.price {
                parts.append(tr("\(retailer): \(CatalogPrice.formatted(price.price)) statt \(CatalogPrice.formatted(price.regularPrice))."))
            } else {
                parts.append(tr("\(retailer): \(CatalogPrice.formatted(price.price))."))
            }
            if let until = price.promoUntil {
                var day = until.formatted(Date.FormatStyle().weekday(.abbreviated).day().month(.twoDigits)
                    .locale(AppLanguage.current.locale))
                // Deutsch endet auf „15.12.“ – sonst steht nach dem Satzpunkt ein zweiter.
                if day.hasSuffix(".") { day.removeLast() }
                parts.append(tr("Gilt bis \(day)."))
            }
        case .cheaper(let usual):
            parts.append(tr("\(retailer): \(amount) statt sonst etwa \(CatalogPrice.formatted(usual))."))
        case .below(let max):
            parts.append(tr("\(retailer): \(amount). Du wolltest höchstens \(CatalogPrice.formatted(max))."))
        case .available:
            parts.append(tr("\(retailer) führt ihn wieder: \(amount)."))
        }
        let perStandardBottle: Bool
        switch alert.kind {
        case .cheaper, .below: perStandardBottle = true
        case .promo, .available: perStandardBottle = false
        }
        if price.hasOtherSize, perStandardBottle {
            parts.append(tr("Flasche zu \(CatalogPrice.sizeText(price.sizeMl)), auf 75 cl gerechnet."))
        }
        if offerVintage > 0 {
            if cellarVintage > 0, cellarVintage != offerVintage {
                parts.append(tr("Jahrgang \(String(offerVintage)) (dein Keller: \(String(cellarVintage)))."))
            } else {
                parts.append(tr("Jahrgang \(String(offerVintage))."))
            }
        }
        return parts.joined(separator: " ")
    }
}
