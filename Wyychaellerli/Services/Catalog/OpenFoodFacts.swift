import Foundation
import os

/// Open Food Facts: die offene Lebensmittel-Datenbank, abgefragt **über den Strichcode**.
///
/// Nur in dieser Richtung, Code → Produkt: Die Abfrage ist exakt, es wird nichts geraten. Der
/// umgekehrte Weg (ähnlicher Name → Code) lieferte im Detailhandel-Import falsche Codes und ist
/// am 7.12.2026 entfernt worden.
///
/// Gefragt wird nur, wenn der eigene Katalog den Code nicht kennt. Das Ergebnis ist ein
/// **Vorschlag** fürs Formular (Name, Marke, Weinart, Herkunft, Alkohol), nie ein Katalogeintrag:
/// Den Jahrgang kennt Open Food Facts praktisch nie, und ein Code gilt oft für viele Jahrgänge.
/// Daten unter der Open Database License (ODbL); in der App steht der Hinweis dazu.
enum OpenFoodFacts {

    /// Ein Wein, wie Open Food Facts ihn zum Code kennt – schon in unseren Feldern.
    struct Product: Sendable, Equatable {
        var code: String
        var name: String
        var brand: String
        /// Rohwert von `WineType` oder leer.
        var typeRaw: String
        /// Herkunftsland in der Sprache der App (wie es die Etikettlesung schreibt), oder leer.
        var country: String
        /// 0 = unbekannt.
        var alcoholPercent: Double
    }

    /// Ein- und ausschalten in den Einstellungen. Standard: an.
    static let enabledKey = "openFoodFacts.enabled"

    static var isEnabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    /// Adresse der Abfrage. Nur die Felder, die wir brauchen – die volle Antwort ist gross.
    static func url(for code: String) -> URL? {
        guard !code.isEmpty, code.allSatisfy(\.isNumber) else { return nil }
        var parts = URLComponents(string: "https://world.openfoodfacts.org/api/v2/product/\(code).json")
        let names = languageOrder.map { "product_name_\($0)" }
        parts?.queryItems = [URLQueryItem(
            name: "fields",
            value: (["code", "product_name"] + names + ["brands", "categories_tags", "origins_tags", "nutriments"])
                .joined(separator: ",")
        )]
        return parts?.url
    }

    /// „Faustino · Rotwein · Spanien · 13,5 % vol“ – nur, was bekannt ist.
    static func summary(_ product: Product, locale: Locale = .current) -> String {
        let alcohol = product.alcoholPercent > 0
            ? product.alcoholPercent.formatted(.number.precision(.fractionLength(0...1)).locale(locale)) + " % vol"
            : ""
        return [product.brand, WineType(rawValue: product.typeRaw)?.displayName ?? "", product.country, alcohol]
            .filter { !$0.isEmpty }
            .joined(separator: " · ")
    }

    // MARK: Lesen

    /// Liest die Antwort. `nil`, wenn es das Produkt nicht gibt, es keinen Namen hat oder
    /// eindeutig kein Wein ist (Bier, Saft, Spirituose).
    static func parse(_ data: Data, code: String, language: String = appLanguage) -> Product? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let product = root["product"] as? [String: Any] else { return nil }
        if let status = root["status"] as? Int, status != 1 { return nil }

        let categories = (product["categories_tags"] as? [String]) ?? []
        guard isWine(categories) else { return nil }

        let order = [language] + languageOrder.filter { $0 != language }
        let name = (order.map { "product_name_\($0)" } + ["product_name"])
            .lazy
            .compactMap { (product[$0] as? String).map(clean) }
            .first { !$0.isEmpty }
            .map(withoutYear) ?? ""
        guard !name.isEmpty else { return nil }

        let brand = ((product["brands"] as? String) ?? "")
            .split(separator: ",").first.map { clean(String($0)) } ?? ""
        let origins = (product["origins_tags"] as? [String]) ?? []

        return Product(
            code: code,
            name: name,
            brand: brand,
            typeRaw: wineType(categories),
            country: origins.lazy.compactMap { countryName($0, language: language) }.first ?? "",
            alcoholPercent: alcohol(product["nutriments"] as? [String: Any])
        )
    }

    /// Sprachen, in denen ein Name gesucht wird, nach der Sprache der App.
    static let languageOrder = ["de", "fr", "it", "en"]

    /// Die eingestellte Sprache der App („de“, „fr“, „sr-Latn“ …).
    static var appLanguage: String {
        let stored = UserDefaults.standard.string(forKey: AppLanguage.storageKey) ?? ""
        return (AppLanguage(rawValue: stored) ?? .system).resolvedIdentifier
    }

    /// Ohne Kategorien wissen wir es nicht und nehmen den Treffer. Mit Kategorien muss eine
    /// davon nach Wein klingen.
    static func isWine(_ categories: [String]) -> Bool {
        guard !categories.isEmpty else { return true }
        let words = ["wine", "champagne", "prosecco", "cava", "cremant", "sekt", "spumante"]
        return categories.contains { tag in words.contains { tag.contains($0) } }
    }

    /// Weinart aus den Kategorien; die genaueste zuerst (Glühwein vor Rotwein, Schaumwein vor Weisswein).
    static func wineType(_ categories: [String]) -> String {
        let set = Set(categories)
        let rules: [(tags: [String], type: WineType)] = [
            (["en:mulled-wines"], .mulled),
            (["en:sparkling-wines", "en:champagnes", "en:proseccos", "en:cavas", "en:cremants"], .sparkling),
            (["en:rose-wines"], .rose),
            (["en:red-wines"], .red),
            (["en:white-wines"], .white)
        ]
        return rules.first { !set.isDisjoint(with: $0.tags) }?.type.rawValue ?? ""
    }

    /// `en:france` → „Frankreich“ (bei Deutsch). Unbekanntes bleibt leer, nie ein halbes Wort.
    static func countryName(_ tag: String, language: String = "de") -> String? {
        let key = tag.hasPrefix("en:") ? String(tag.dropFirst(3)) : tag
        guard let region = regionByEnglishTag[key] else { return nil }
        return Locale(identifier: language).localizedString(forRegionCode: region)
    }

    /// Englischer Name in der Schreibweise von Open Food Facts → Ländercode.
    private static let regionByEnglishTag: [String: String] = {
        let english = Locale(identifier: "en")
        var map: [String: String] = [:]
        for region in Locale.Region.isoRegions where region.identifier.count == 2 {
            guard let name = english.localizedString(forRegionCode: region.identifier) else { continue }
            let tag = name.folding(options: .diacriticInsensitive, locale: english).lowercased()
                .replacingOccurrences(of: " & ", with: "-and-")
                .replacingOccurrences(of: " ", with: "-")
                .replacingOccurrences(of: ".", with: "")
            map[tag] = region.identifier
        }
        map["united-states"] = "US"
        map["united-kingdom"] = "GB"
        return map
    }()

    /// Alkohol in % vol. Werte ausserhalb dessen, was ein Wein haben kann, gelten als unbekannt.
    static func alcohol(_ nutriments: [String: Any]?) -> Double {
        guard let nutriments else { return 0 }
        for key in ["alcohol", "alcohol_100g", "alcohol_value"] {
            let value = (nutriments[key] as? Double) ?? (nutriments[key] as? String).flatMap(Double.init)
            if let value, value > 0, value <= 25 { return value }
        }
        return 0
    }

    /// „Faustino V Wein 2012“ → „Faustino V Wein“. Der Jahrgang in Open Food Facts ist der einer
    /// beliebigen Flasche, die jemand einmal erfasst hat – nicht der eigenen. Den nimmt das Etikett.
    static func withoutYear(_ name: String) -> String {
        clean(name.replacing(/\b(19|20)\d{2}\b/, with: ""))
    }

    private static func clean(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
}

/// Fragt Open Food Facts nach einem Code. Merkt sich die Antwort für die Dauer der App, damit
/// Scan-Ansicht und Formular nicht zweimal fragen. Ohne Netz, bei einem Fehler oder ausgeschaltet:
/// `nil`, still – der Rest des Ablaufs geht weiter wie ohne Treffer.
actor OpenFoodFactsClient {

    static let shared = OpenFoodFactsClient()

    private static let logger = Logger(subsystem: "com.weinkeller.app", category: "OpenFoodFacts")

    private var cache: [String: OpenFoodFacts.Product?] = [:]
    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 8
            self.session = URLSession(configuration: configuration)
        }
    }

    func product(for code: String) async -> OpenFoodFacts.Product? {
        guard OpenFoodFacts.isEnabled, let url = OpenFoodFacts.url(for: code) else { return nil }
        if let cached = cache[code] { return cached }
        var request = URLRequest(url: url)
        // Open Food Facts bittet um einen Absender, der die App nennt.
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        request.setValue("Wyychaellerli/\(version) (iOS)", forHTTPHeaderField: "User-Agent")
        do {
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // 404 heisst „kennen wir nicht“ – auch eine Antwort, die man sich merken darf.
            guard status == 200 || status == 404 else {
                Self.logger.info("Antwort \(status, privacy: .public)")
                return nil
            }
            let product = status == 200 ? OpenFoodFacts.parse(data, code: code) : nil
            cache[code] = product
            return product
        } catch {
            Self.logger.info("Abfrage fehlgeschlagen: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }
}
