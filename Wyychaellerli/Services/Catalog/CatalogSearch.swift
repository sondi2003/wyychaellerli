import Foundation

/// Die Suche auf der Katalog-Seite der Statistik: über Name, Produzent, Rebsorte, Region und
/// Land – „senza parole“, „primitivo“, „Schlossgut Liebieg“, „Mosel“.
///
/// Jedes Wort der Eingabe muss in einem der Felder vorkommen, nach denselben Regeln wie die
/// Namensvorschläge im Formular (`CatalogDirectory.match`): genau, Wortanfang, im Wort oder mit
/// einem Tippfehler. Treffer ohne Tippfehler verdrängen die unscharfen. Ohne UI und ohne
/// CloudKit, damit die Regeln testbar sind.
struct CatalogSearch: Sendable {

    /// Worauf ein Treffer passt. Die Reihenfolge entscheidet bei Gleichstand: Ein Wein, der
    /// „Mosel“ im Namen trägt, gilt als Namenstreffer, nicht als Regionstreffer.
    enum Field: Int, CaseIterable, Sendable, Comparable {
        case name, producer, grape, region, country

        var title: String {
            switch self {
            case .name: return tr("Name")
            case .producer: return tr("Produzent")
            case .grape: return tr("Rebsorte")
            case .region: return tr("Region")
            case .country: return tr("Land")
            }
        }

        static func < (lhs: Field, rhs: Field) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    struct Hit: Identifiable, Sendable {
        let entry: CatalogWine
        /// Das Feld, auf das die Eingabe am besten passt.
        let field: Field
        /// Mit Tippfehler gefunden.
        let isFuzzy: Bool
        let score: Double
        var id: String { entry.id }
    }

    struct Result: Sendable {
        let hits: [Hit]
        /// Alle Treffer waren unscharf („ähnlich geschrieben“).
        var isFuzzy: Bool { !hits.isEmpty && hits.allSatisfy(\.isFuzzy) }
        /// Treffer je Feld, für die Chips über der Liste; Felder ohne Treffer fehlen.
        var counts: [(field: Field, count: Int)] {
            Field.allCases.compactMap { field in
                let n = hits.filter { $0.field == field }.count
                return n > 0 ? (field, n) : nil
            }
        }
    }

    /// Mindestlänge der Eingabe, wie bei den Vorschlägen im Formular.
    static let minimumQueryLength = CatalogDirectory.minimumQueryLength

    private struct Row: Sendable {
        let entry: CatalogWine
        let words: [Field: [String]]
        let name: String
        let vintageText: String
    }

    private let rows: [Row]

    init(entries: [CatalogWine]) {
        rows = entries.map { entry in
            Row(
                entry: entry,
                words: [
                    .name: CatalogDirectory.words(of: entry.name),
                    .producer: CatalogDirectory.words(of: entry.producer),
                    .grape: CatalogDirectory.words(of: entry.grape),
                    .region: CatalogDirectory.words(of: entry.region),
                    .country: CatalogDirectory.words(of: entry.country)
                ],
                name: CatalogDirectory.fold(entry.name),
                vintageText: entry.vintage > 0 ? String(entry.vintage) : ""
            )
        }
    }

    func search(_ query: String) -> Result {
        let queryWords = CatalogDirectory.words(of: query)
        let folded = CatalogDirectory.fold(query).trimmingCharacters(in: .whitespaces)
        guard !queryWords.isEmpty, folded.count >= Self.minimumQueryLength else { return Result(hits: []) }

        var hits: [Hit] = []
        for row in rows {
            var total = 0.0
            var fuzzy = false
            var perField: [Field: Double] = [:]
            var matchesAll = true
            for word in queryWords {
                // Das beste Feld für dieses Wort; bei Gleichstand das frühere.
                var best: (field: Field, score: Double, fuzzy: Bool)?
                for field in Field.allCases {
                    guard let words = row.words[field], let hit = CatalogDirectory.match(word, inWords: words) else { continue }
                    if best == nil || hit.score > best!.score { best = (field, hit.score, hit.fuzzy) }
                }
                // Eine Zahl kann der Jahrgang sein: „Senza Parole 2019“. Zählt zum Namen.
                if best == nil, word.count >= 2, word.allSatisfy(\.isNumber), row.vintageText.hasPrefix(word) {
                    best = (.name, 2, false)
                }
                guard let best else { matchesAll = false; break }
                total += best.score
                perField[best.field, default: 0] += best.score
                if best.fuzzy { fuzzy = true }
            }
            guard matchesAll else { continue }
            // Der Name beginnt mit der Eingabe: genau das, was gemeint ist.
            if row.name.hasPrefix(folded) { total += 2 }
            let field = perField.max { $0.value == $1.value ? $0.key > $1.key : $0.value < $1.value }?.key ?? .name
            hits.append(Hit(entry: row.entry, field: field, isFuzzy: fuzzy, score: total))
        }
        if hits.contains(where: { !$0.isFuzzy }) { hits.removeAll(where: \.isFuzzy) }
        hits.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            let order = $0.entry.name.localizedCaseInsensitiveCompare($1.entry.name)
            return order == .orderedSame ? $0.entry.vintage > $1.entry.vintage : order == .orderedAscending
        }
        return Result(hits: hits)
    }
}
