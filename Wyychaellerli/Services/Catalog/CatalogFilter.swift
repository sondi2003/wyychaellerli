import Foundation

/// Suche und Filter im Admin-Bereich „Katalog verwalten“.
///
/// Gesucht wird auf dem Gerät über den ganzen geladenen Katalog: So trifft „cice“ den
/// „Cicero“, und fehlende Akzente stören nicht. Eine Suche in CloudKit kennt nur ganze
/// Wörter. Ohne UI, damit die Regel testbar ist.
struct CatalogFilter: Equatable {
    var text = ""
    var type: WineType?
    var country: String?
    var source: String?
    /// Jahrgang; 0 = Einträge ohne Jahrgang.
    var vintage: Int?
    /// Nur Einträge, bei denen etwas fehlt (Produzent, Jahrgang, Rebsorte, Region, Land).
    var onlyIncomplete = false

    var isActive: Bool {
        !text.trimmingCharacters(in: .whitespaces).isEmpty || type != nil || country != nil
            || vintage != nil || source != nil || onlyIncomplete
    }

    func apply(to entries: [CatalogWine]) -> [CatalogWine] {
        let words = Self.fold(text)
            .split(separator: " ")
            .map(String.init)
        return entries
            .filter { entry in
                if let type, entry.typeRaw != type.rawValue { return false }
                if let country, entry.country != country { return false }
                if let vintage, entry.vintage != vintage { return false }
                if let source, !CatalogOrigin(entry.source).matches(source) { return false }
                if onlyIncomplete, !Self.isIncomplete(entry) { return false }
                guard !words.isEmpty else { return true }
                // Jedes Wort muss irgendwo vorkommen – „pinot 2023“ grenzt doppelt ein.
                let haystack = Self.fold([
                    entry.name, entry.producer, entry.grape, entry.region, entry.country,
                    entry.vintage > 0 ? String(entry.vintage) : ""
                ].joined(separator: " ") + " " + entry.gtins.joined(separator: " "))
                return words.allSatisfy(haystack.contains)
            }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                return order == .orderedSame ? $0.vintage > $1.vintage : order == .orderedAscending
            }
    }

    static func isIncomplete(_ entry: CatalogWine) -> Bool {
        entry.producer.isEmpty || entry.vintage == 0 || entry.grape.isEmpty
            || entry.region.isEmpty || entry.country.isEmpty
    }

    /// Länder, wie sie im Katalog stehen – für das Auswahlmenü.
    static func countries(in entries: [CatalogWine]) -> [String] {
        Array(Set(entries.map(\.country).filter { !$0.isEmpty }))
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Länder mit der Zahl ihrer Weine, alphabetisch – für das Auswahlmenü.
    static func countryCounts(in entries: [CatalogWine]) -> [(country: String, count: Int)] {
        let counts = Dictionary(grouping: entries.map(\.country).filter { !$0.isEmpty }, by: { $0 }).mapValues(\.count)
        return counts
            .map { (country: $0.key, count: $0.value) }
            .sorted { $0.country.localizedCaseInsensitiveCompare($1.country) == .orderedAscending }
    }

    /// Jahrgänge mit der Zahl ihrer Weine, neueste zuerst; 0 (ohne Jahrgang) steht zuletzt.
    static func vintageCounts(in entries: [CatalogWine]) -> [(vintage: Int, count: Int)] {
        let counts = Dictionary(grouping: entries.map(\.vintage), by: { $0 }).mapValues(\.count)
        return counts
            .map { (vintage: $0.key, count: $0.value) }
            .sorted { ($0.vintage > 0 ? $0.vintage : -1) > ($1.vintage > 0 ? $1.vintage : -1) }
    }

    /// Herkünfte für das Auswahlmenü: Filterschlüssel, Titel und Zahl der Weine. Vorschläge
    /// und eigene Anpassungen stehen immer da, Händler und Import nur, wenn es sie gibt.
    static func originCounts(in entries: [CatalogWine]) -> [(key: String, title: String, count: Int)] {
        let origins = entries.map { CatalogOrigin($0.source) }
        var keys = [CatalogOrigin.suggestionKey, CatalogOrigin.adminKey]
        keys += Retailer.all.filter { code in origins.contains { $0.matches(code) } }
        if origins.contains(where: { $0.matches(CatalogOrigin.importKey) }) { keys.append(CatalogOrigin.importKey) }
        return keys.map { key in
            (key: key, title: CatalogOrigin.title(forKey: key), count: origins.filter { $0.matches(key) }.count)
        }
    }

    private static func fold(_ value: String) -> String {
        value.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "de"))
    }
}

/// Woher ein Katalogeintrag stammt, gelesen aus `CatalogWine.source`.
///
/// Gespeichert sind: `nutzer` (aufgenommener Vorschlag), `admin` (vom Admin bearbeitet),
/// Händlerkürzel mit Komma (`migros,denner`, Detailhandel-Import), `haendler` (einmaliger
/// Händlerabruf vom 6.12.2026) und `import` samt älteren Werten früherer Importe. Der
/// gespeicherte Wert wird **nie** roh angezeigt: Ältere Importe tragen dort einen Namen,
/// der nicht in der App erscheinen soll – alles Unbekannte heisst neutral „Import“.
enum CatalogOrigin: Equatable {
    case suggestion
    case admin
    case retailers([String])
    case `import`
    case unknown

    static let suggestionKey = "nutzer"
    static let adminKey = "admin"
    static let importKey = "import"

    init(_ raw: String) {
        let value = raw.trimmingCharacters(in: .whitespaces).lowercased()
        switch value {
        case "": self = .unknown
        case Self.suggestionKey: self = .suggestion
        case Self.adminKey: self = .admin
        case "haendler": self = .retailers([])
        default:
            let codes = Retailer.decode(value)
            self = codes.isEmpty ? .import : .retailers(codes)
        }
    }

    var title: String {
        switch self {
        case .suggestion: return tr("Aus Vorschlägen")
        case .admin: return tr("Von dir angepasst")
        case .retailers(let codes):
            return codes.isEmpty ? tr("Händler") : codes.map(Retailer.displayName(for:)).joined(separator: ", ")
        case .import: return tr("Import")
        case .unknown: return tr("Unbekannt")
        }
    }

    /// Filterschlüssel: `nutzer`, `admin`, ein Händlerkürzel oder `import`.
    func matches(_ key: String) -> Bool {
        switch self {
        case .suggestion: return key == Self.suggestionKey
        case .admin: return key == Self.adminKey
        case .retailers(let codes): return codes.contains(key)
        case .import, .unknown: return key == Self.importKey
        }
    }

    static func title(forKey key: String) -> String {
        switch key {
        case suggestionKey: return tr("Aus Vorschlägen")
        case adminKey: return tr("Von dir angepasst")
        case importKey: return tr("Import")
        default: return Retailer.displayName(for: key)
        }
    }
}
