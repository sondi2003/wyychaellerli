import Foundation

/// Regeln des Strichcode-Scans („Wein hinzufügen“ → „Strichcode scannen“).
///
/// Der Code allein bestimmt den Wein, aber nicht den Jahrgang: Viele Weingüter drucken
/// denselben Code auf jeden Jahrgang. Deshalb zeigt der Scan alle Katalogeinträge mit dem
/// Code und lässt den Jahrgang wählen.
enum BarcodeScan {

    /// Die Flaschen im eigenen Keller, die der gewählte Wein sind (nicht archiviert).
    ///
    /// - Mit Katalogeintrag: gleicher Schlüssel aus Produzent, Name und Jahrgang, oder
    ///   derselbe Code mit passendem Jahrgang. „Passend“ heisst gleich, oder einer der beiden
    ///   kennt keinen.
    /// - Ohne Katalogeintrag: jeder Wein mit diesem Code.
    @MainActor
    static func cellarMatches(barcode: String, entry: CatalogWine?, in wines: [Wine]) -> [Wine] {
        let key = entry.map { CatalogKey.make(producer: $0.producer, name: $0.name, vintage: $0.vintage) }
        return wines.filter { wine in
            guard !wine.isArchived else { return false }
            if let key, CatalogKey.make(producer: wine.producer, name: wine.name, vintage: Int(wine.vintage)) == key {
                return true
            }
            guard !barcode.isEmpty, Barcode.normalized(wine.barcode) == barcode else { return false }
            guard let entry else { return true }
            return wine.vintage == 0 || entry.vintage == 0 || Int(wine.vintage) == entry.vintage
        }
    }

    /// Der Eintrag, der beim Öffnen gewählt ist: der, den man schon im Keller hat, sonst der
    /// neueste Jahrgang.
    @MainActor
    static func preferredEntry(_ entries: [CatalogWine], barcode: String, cellar: [Wine]) -> CatalogWine? {
        entries.first { !cellarMatches(barcode: barcode, entry: $0, in: cellar).isEmpty } ?? entries.first
    }
}
