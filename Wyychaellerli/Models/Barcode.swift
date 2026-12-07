import Foundation

/// Strichcodes auf Weinflaschen: EAN-13 und EAN-8, dazu die Artikelnummer aus 2D-Codes nach GS1
/// (QR mit Digital Link, DataMatrix).
///
/// Ein Strichcode ist hier ein **Suchmerkmal, kein Schlüssel**. Viele Weingüter behalten
/// denselben Code über alle Jahrgänge; der Jahrgang entscheidet deshalb weiter, welcher
/// Katalogeintrag gemeint ist (siehe `CatalogMatcher.match(barcode:…)`).
///
/// Gespeichert wird nur, was die Prüfziffer besteht. Eine falsch gelesene Ziffer – im
/// Foto verrutscht, beim Tippen vertauscht – ergäbe sonst einen Code, der nie trifft oder
/// schlimmer: den falschen Wein.
enum Barcode {

    /// Die Ziffern eines gültigen Strichcodes, sonst leer.
    ///
    /// UPC-A (12 Ziffern, in Amerika üblich) wird mit einer vorangestellten Null zum
    /// EAN-13 – genau so liefert ihn auch die Kamera.
    static func normalized(_ raw: String) -> String {
        var digits = raw.filter { $0.isASCII && $0.isNumber }
        if digits.count == 12 { digits = "0" + digits }
        guard digits.count == 13 || digits.count == 8, hasValidCheckDigit(digits) else { return "" }
        return digits
    }

    /// Die Prüfziffer nach GS1: von rechts abwechselnd mit 3 und 1 gewichtet.
    static func hasValidCheckDigit(_ digits: String) -> Bool {
        let values = digits.compactMap(\.wholeNumberValue)
        guard values.count == digits.count, values.count >= 2 else { return false }
        let body = values.dropLast().reversed()
        let sum = body.enumerated().reduce(0) { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 3 : 1) }
        return (10 - sum % 10) % 10 == values.last
    }

    // MARK: 2D-Codes (QR, DataMatrix)

    /// Die Artikelnummer aus einem 2D-Code nach GS1, als EAN-13 oder EAN-8; sonst leer.
    ///
    /// Zwei Formen tragen sie:
    /// - **GS1 Digital Link** (meist QR): eine Adresse mit `/01/<GTIN>` im Pfad, z. B.
    ///   `https://id.gs1.org/01/07610000000000/10/ABC`.
    /// - **GS1-Elementfolge** (meist DataMatrix): beginnt mit dem Datenbezeichner `01` und
    ///   14 Ziffern, davor allenfalls `]d2`/`]Q3` oder das Trennzeichen FNC1; auch in der
    ///   lesbaren Form `(01)07610000000000`.
    ///
    /// Alles andere fällt weg, vor allem die vielen QR-Codes zum E-Label, die nur eine Adresse
    /// des Anbieters sind. **Nie die Ziffern eines beliebigen Textes zusammenlesen**: In einer
    /// Adresse stecken oft Zahlen, die zufällig 13 Stellen und eine passende Prüfziffer haben.
    static func fromTwoDimensional(_ payload: String) -> String {
        let text = payload.trimmingCharacters(in: .whitespacesAndNewlines)
        if let gtin = digitalLinkGTIN(text) ?? elementStringGTIN(text) {
            return retailCode(fromGTIN: gtin)
        }
        return ""
    }

    /// `…/01/<8–14 Ziffern>…` im Pfad einer http(s)-Adresse.
    private static func digitalLinkGTIN(_ text: String) -> String? {
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard let index = parts.firstIndex(where: { $0 == "01" || $0.lowercased() == "gtin" }),
              index + 1 < parts.count else { return nil }
        let value = parts[index + 1]
        guard (8...14).contains(value.count), value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return String(repeating: "0", count: 14 - value.count) + value
    }

    /// `01` und 14 Ziffern am Anfang einer GS1-Elementfolge.
    private static func elementStringGTIN(_ text: String) -> String? {
        var rest = Substring(text)
        for prefix in ["]d2", "]Q3", "]C1", "]e0"] where rest.hasPrefix(prefix) {
            rest = rest.dropFirst(prefix.count)
        }
        rest = rest.drop { $0 == "\u{1D}" }
        if rest.hasPrefix("(01)") {
            rest = "01" + rest.dropFirst(4)
        }
        guard rest.hasPrefix("01") else { return nil }
        let value = rest.dropFirst(2).prefix(14)
        guard value.count == 14, value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
        return String(value)
    }

    /// GTIN-14 → der Code, den Kasse und Katalog kennen. Eine führende Ziffer ausser 0 heisst
    /// Karton oder Gebinde, nicht Flasche – das fällt weg. Die Prüfziffer bleibt dieselbe.
    static func retailCode(fromGTIN gtin: String) -> String {
        guard gtin.count == 14, hasValidCheckDigit(gtin), gtin.hasPrefix("0") else { return "" }
        if gtin.hasPrefix("000000") { return normalized(String(gtin.suffix(8))) }
        return normalized(String(gtin.dropFirst()))
    }

    /// Der Code aus einem Kameratreffer. Strichcodes werden wie getippte geprüft, 2D-Codes
    /// nur über `fromTwoDimensional`.
    static func fromScan(_ payload: String, isTwoDimensional: Bool) -> String {
        isTwoDimensional ? fromTwoDimensional(payload) : normalized(payload)
    }

    /// Mehrere Codes aus einer Eingabe, getrennt durch Komma, Leerzeichen oder Strichpunkt.
    /// Ungültige fallen weg, Doppelte auch, die Reihenfolge bleibt.
    static func list(from text: String) -> [String] {
        var seen = Set<String>()
        return text
            .components(separatedBy: CharacterSet(charactersIn: ",; \n\t"))
            .map(normalized)
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// Ist in der Eingabe etwas, das nach einem Code aussieht, aber nicht besteht?
    /// Für den Hinweis im Formular, damit Tippfehler nicht still verschwinden.
    static func hasInvalidEntry(in text: String) -> Bool {
        text.components(separatedBy: CharacterSet(charactersIn: ",; \n\t"))
            .filter { !$0.isEmpty }
            .contains { normalized($0).isEmpty }
    }
}
