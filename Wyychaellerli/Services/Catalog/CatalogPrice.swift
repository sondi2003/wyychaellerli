import CryptoKit
import Foundation

/// Der Preis eines Katalogweins bei einem Händler, so wie der tägliche Abruf ihn in die
/// öffentliche Datenbank schreibt (Datensatz `CatalogPrice`, Docs/Preisalarm.md, 2.4).
///
/// Die App liest nur. Der Datensatzname ist `<wineKey>__<retailer>`; `wineKey` ist der
/// Datensatzname des Katalogeintrags, `wineGroup` fasst alle Jahrgänge eines Weins zusammen.
struct CatalogPrice: Identifiable, Equatable, Codable, Sendable {
    let id: String
    var wineKey: String
    var wineGroup: String = ""
    /// Kürzel des Händlers wie im Feld `source` des Katalogs. Den angezeigten Namen liefert
    /// `Retailer.displayName(for:)`.
    var retailer: String
    /// Preis je Flasche in Franken, Aktion schon eingerechnet.
    var price: Double
    /// Preis ohne Aktion, 0 wenn unbekannt.
    var regularPrice: Double = 0
    /// Preis mit Kundenkarte oder App des Händlers, 0 wenn es keinen gibt.
    var memberPrice: Double = 0
    var isPromo: Bool = false
    /// Text des Händlers zur Aktion, etwa „-25%“ oder „Top Angebot“.
    var promoLabel: String = ""
    var promoFrom: Date?
    var promoUntil: Date?
    /// Flaschengrösse in Millilitern, 0 wenn unbekannt.
    var sizeMl: Int = 0
    /// `false`: Der Händler führt den Wein nicht mehr; der Datensatz bleibt eine Weile stehen.
    var available: Bool = true
    var productURL: String = ""
    var fetchedAt: Date?

    /// Die übliche Flasche. Andere Grössen bekommen einen umgerechneten Preis dazu.
    static let standardSizeMl = 750

    /// Grösse weicht von 75 cl ab und ist bekannt.
    var hasOtherSize: Bool { sizeMl > 0 && sizeMl != Self.standardSizeMl }

    /// Preis auf 75 cl umgerechnet, damit sich 50 cl und 1 l mit der Flasche vergleichen lassen.
    var standardPrice: Double {
        hasOtherSize ? price * Double(Self.standardSizeMl) / Double(sizeMl) : price
    }

    /// Den alten Preis durchgestrichen zeigen? Nur bei einer Aktion, die wirklich günstiger ist.
    var showsRegularPrice: Bool { isPromo && regularPrice > price }

    /// Ein Kundenkartenpreis lohnt die Zeile nur, wenn er unter dem Preis liegt.
    var showsMemberPrice: Bool { memberPrice > 0 && memberPrice < price }

    /// Die Aktion gilt noch (ohne Enddatum: so lange der Händler sie zeigt).
    func promoIsRunning(on day: Date = .now, calendar: Calendar = .current) -> Bool {
        guard isPromo else { return false }
        guard let promoUntil else { return true }
        return calendar.startOfDay(for: day) <= calendar.startOfDay(for: promoUntil)
    }
}

// MARK: - Ordnen

enum CatalogPriceList {

    /// Erhältliche zuerst, günstigste (auf 75 cl gerechnet) oben; nicht mehr erhältliche
    /// darunter nach Händler. Bei gleichem Preis entscheidet der Händler, damit die Reihenfolge
    /// nicht zwischen zwei Aufrufen springt.
    static func sorted(_ prices: [CatalogPrice]) -> [CatalogPrice] {
        prices.sorted { a, b in
            if a.available != b.available { return a.available }
            if a.available, a.standardPrice != b.standardPrice { return a.standardPrice < b.standardPrice }
            return a.retailer < b.retailer
        }
    }

    /// Was die Karte zeigt: die Preise genau dieses Eintrags. Gibt es dafür keine, die Preise
    /// anderer Jahrgänge desselben Weins – die Läden führen oft nur den aktuellen. Ein Händler
    /// kommt dabei nur einmal vor, mit dem günstigsten Angebot.
    static func selection(for wineKey: String, in prices: [CatalogPrice]) -> (prices: [CatalogPrice], otherVintage: Bool) {
        let exact = prices.filter { $0.wineKey == wineKey }
        if !exact.isEmpty { return (sorted(exact), false) }
        var best: [String: CatalogPrice] = [:]
        for price in sorted(prices) where best[price.retailer] == nil {
            best[price.retailer] = price
        }
        return (sorted(Array(best.values)), !best.isEmpty)
    }

    /// Der „ab“-Preis der eingeklappten Karte: der tiefste Flaschenpreis unter den
    /// erhältlichen, wenn möglich bei 75 cl – „ab 15.90“ für einen Liter wäre irreführend,
    /// wenn die Flasche 14.50 kostet. `nil`, wenn nichts mehr erhältlich ist.
    static func lowestBottlePrice(_ prices: [CatalogPrice]) -> Double? {
        lowest(prices)?.price
    }

    /// Ist das günstigste Angebot eine laufende Aktion? Dann steht „ab …“ in der Akzentfarbe.
    static func lowestIsPromo(_ prices: [CatalogPrice], on day: Date = .now) -> Bool {
        lowest(prices)?.promoIsRunning(on: day) ?? false
    }

    /// Das Angebot hinter dem „ab“-Preis, für den Knopf zum Onlineshop.
    static func lowest(_ prices: [CatalogPrice]) -> CatalogPrice? {
        let available = prices.filter(\.available)
        let standard = available.filter { !$0.hasOtherSize }
        return (standard.isEmpty ? available : standard).min { $0.price < $1.price }
    }

    /// Wann zuletzt abgerufen: der jüngste Stand der gezeigten Preise.
    static func lastFetched(_ prices: [CatalogPrice]) -> Date? {
        prices.compactMap(\.fetchedAt).max()
    }
}

// MARK: - Gruppenschlüssel

extension CatalogKey {

    /// Derselbe Wein über alle Jahrgänge: wie `make`, aber ohne Jahrgang. Der Server rechnet
    /// denselben Wert (`group_key` in Tools/wein_import/preise.py); wer die Regel ändert,
    /// ändert beide Seiten.
    static func group(producer: String, name: String) -> String {
        let basis = [DuplicateFinder.normalized(producer), DuplicateFinder.normalized(name)].joined(separator: "_")
        let digest = Insecure.MD5.hash(data: Data(basis.utf8))
        return "grp_" + digest.map { String(format: "%02x", $0) }.joined()
    }
}

// MARK: - Händler

/// Kürzel → angezeigter Name. Die einzige Stelle mit den Namen der Händler; überall sonst
/// steht das Kürzel.
enum Retailer {

    private static let names: [String: String] = [
        "migros": "Migros",
        "denner": "Denner",
        "aldi": "Aldi",
        "lidl": "Lidl",
        "landi": "Landi",
        "volg": "Volg",
        "divino": "DiVino",
        "weinmeister": "Weinmeister",
        "schuler": "Schuler"
    ]

    /// Alle Händler, deren Preise abgerufen werden, in der Reihenfolge der Auswahllisten.
    static let all = ["migros", "denner", "aldi", "lidl", "landi", "volg", "divino", "weinmeister", "schuler"]

    static func displayName(for code: String) -> String {
        names[code] ?? code.prefix(1).uppercased() + code.dropFirst()
    }

    /// Gespeichert als Kürzel mit Komma; leer heisst „alle“.
    static func decode(_ raw: String) -> [String] {
        let codes = raw.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return all.filter { codes.contains($0) }
    }

    /// Alle oder keiner gewählt ergibt „alle“ (leer): Eine Beobachtung ohne Händler meldete nie.
    static func encode(_ codes: [String]) -> String {
        let chosen = all.filter { codes.contains($0) }
        return chosen.isEmpty || chosen.count == all.count ? "" : chosen.joined(separator: ",")
    }

    /// „Alle“, „Migros, Denner“ oder ab drei „3 Händler“.
    static func summary(_ raw: String) -> String {
        let codes = decode(raw)
        if codes.isEmpty { return tr("Alle") }
        if codes.count <= 2 { return codes.map(displayName(for:)).joined(separator: ", ") }
        return tr("\(codes.count) Händler")
    }
}

#if DEBUG
extension CatalogPrice {
    /// Erfundene Preise für Vorschau und Simulator (`CATALOG_DEMO_PRICES=1`): eine Aktion,
    /// ein gewöhnlicher Preis, ein Liter mit umgerechnetem Preis, einer nicht mehr erhältlich.
    static func demo(wineKey: String) -> [CatalogPrice] {
        let today = Calendar.current.startOfDay(for: .now)
        let fetched = Calendar.current.date(bySettingHour: 5, minute: 30, second: 0, of: .now)
        return [
            CatalogPrice(id: "\(wineKey)__migros", wineKey: wineKey, retailer: "migros", price: 14.50,
                         sizeMl: 750, fetchedAt: fetched),
            CatalogPrice(id: "\(wineKey)__denner", wineKey: wineKey, retailer: "denner", price: 12.95,
                         regularPrice: 16.95, isPromo: true, promoLabel: "-25%",
                         promoUntil: Calendar.current.date(byAdding: .day, value: 6, to: today),
                         sizeMl: 750, fetchedAt: fetched),
            CatalogPrice(id: "\(wineKey)__landi", wineKey: wineKey, retailer: "landi", price: 15.90,
                         sizeMl: 1000, fetchedAt: fetched),
            CatalogPrice(id: "\(wineKey)__lidl", wineKey: wineKey, retailer: "lidl", price: 9.95,
                         memberPrice: 8.95, sizeMl: 750, available: false, fetchedAt: fetched)
        ]
    }
}
#endif

// MARK: - Anzeige

extension CatalogPrice {

    /// Franken mit zwei Stellen nach Schweizer Art („12.95“, „1’290.00“), in jeder App-Sprache
    /// gleich: Es sind Schweizer Preise.
    static func formatted(_ value: Double) -> String {
        // Kaufmännisch runden: 11.925 wird 11.93, nicht 11.92 (Vorgabe wäre „auf gerade“).
        value.formatted(.number.precision(.fractionLength(2)).rounded(rule: .toNearestOrAwayFromZero)
            .locale(Locale(identifier: "de_CH")))
    }

    /// Ein Prozent-Text des Händlers bekommt „Aktion“ davor („Aktion −25 %“), ein eigener Name
    /// („Top Angebot“) steht für sich. Mit Enddatum: „… bis Mo., 14.12.“
    var promoText: String {
        let label = promoLabel.trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: "-", with: "−")
            .replacingOccurrences(of: " %", with: "%")
            .replacingOccurrences(of: "%", with: " %")
        let name: String
        if label.isEmpty {
            name = tr("Aktion")
        } else if let first = label.first, first == "−" || first.isNumber {
            name = tr("Aktion \(label)")
        } else {
            name = label
        }
        guard let promoUntil else { return name }
        let day = promoUntil.formatted(Date.FormatStyle().weekday(.abbreviated).day().month(.twoDigits)
            .locale(AppLanguage.current.locale))
        return tr("\(name) bis \(day)")
    }

    /// „50 cl“, „1 l“, „1.5 l“.
    static func sizeText(_ ml: Int) -> String {
        guard ml >= 1000 else { return "\(ml / 10) cl" }
        let litres = Double(ml) / 1000
        return litres.formatted(.number.precision(.fractionLength(0...2)).locale(Locale(identifier: "de_CH"))) + " l"
    }
}
