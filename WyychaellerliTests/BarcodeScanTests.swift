import Testing
@testable import Wyychaellerli

/// Der Strichcode-Scan („Wein hinzufügen“ → „Strichcode scannen“): welche Katalogeinträge er
/// zeigt, welcher Jahrgang vorgewählt ist und wann „Eine Flasche dazu“ erscheint.
@MainActor
struct BarcodeScanTests {

    private let code = "4006381333931"
    private let otherCode = "96385074"

    private func entry(_ name: String, vintage: Int, gtins: [String], producer: String = "Cicero") -> CatalogWine {
        CatalogWine(
            id: name + String(vintage), name: name, producer: producer, vintage: vintage,
            grape: "", region: "", country: "", typeRaw: "red", alcoholPercent: 0,
            source: "nutzer", gtins: gtins
        )
    }

    // MARK: Katalog

    @Test("Alle Jahrgänge mit dem Code, neueste zuerst, „ohne Jahrgang“ zuletzt")
    func allVintagesSorted() {
        let entries = [
            entry("Pinot Noir", vintage: 0, gtins: [code]),
            entry("Pinot Noir", vintage: 2021, gtins: [code]),
            entry("Pinot Noir", vintage: 2023, gtins: [otherCode, code]),
            entry("Merlot", vintage: 2024, gtins: [otherCode])
        ]
        let hits = CatalogMatcher.entries(withBarcode: code, in: entries)
        #expect(hits.map(\.vintage) == [2023, 2021, 0])
    }

    @Test("Doppelte Einträge (Liste und CloudKit) erscheinen einmal")
    func duplicatesOnce() {
        let one = entry("Pinot Noir", vintage: 2023, gtins: [code])
        #expect(CatalogMatcher.entries(withBarcode: code, in: [one, one]).count == 1)
    }

    @Test("Ohne Code kein Treffer")
    func emptyCode() {
        #expect(CatalogMatcher.entries(withBarcode: "", in: [entry("Pinot Noir", vintage: 2023, gtins: [code])]).isEmpty)
    }

    // MARK: Keller

    @Test("Gleicher Wein und Jahrgang im Keller: Flasche dazu möglich")
    func sameKeyInCellar() {
        let context = TestStack.makeContext()
        let wine = TestStack.makeWine(in: context, name: "Pinot Noir", producer: "Cicero", vintage: 2023)
        let hit = entry("Pinot Noir", vintage: 2023, gtins: [code])
        #expect(BarcodeScan.cellarMatches(barcode: code, entry: hit, in: [wine]) == [wine])
    }

    @Test("Anderer Jahrgang im Keller zählt nicht als derselbe Wein")
    func otherVintageIsNotAMatch() {
        let context = TestStack.makeContext()
        let wine = TestStack.makeWine(in: context, name: "Pinot Noir", producer: "Cicero", vintage: 2021)
        wine.barcode = code
        let hit = entry("Pinot Noir", vintage: 2023, gtins: [code])
        #expect(BarcodeScan.cellarMatches(barcode: code, entry: hit, in: [wine]).isEmpty)
    }

    @Test("Gleicher Code und ein Wein ohne Jahrgang: zählt")
    func codeWithoutVintage() {
        let context = TestStack.makeContext()
        let wine = TestStack.makeWine(in: context, name: "Anders geschrieben", vintage: 0)
        wine.barcode = code
        let hit = entry("Pinot Noir", vintage: 2023, gtins: [code])
        #expect(BarcodeScan.cellarMatches(barcode: code, entry: hit, in: [wine]) == [wine])
    }

    @Test("Archivierte Weine bekommen keine Flasche dazu")
    func archivedIgnored() {
        let context = TestStack.makeContext()
        let wine = TestStack.makeWine(in: context, name: "Pinot Noir", producer: "Cicero", vintage: 2023, isArchived: true)
        let hit = entry("Pinot Noir", vintage: 2023, gtins: [code])
        #expect(BarcodeScan.cellarMatches(barcode: code, entry: hit, in: [wine]).isEmpty)
    }

    @Test("Ohne Katalogtreffer findet der Code den Wein im Keller")
    func cellarOnly() {
        let context = TestStack.makeContext()
        let wine = TestStack.makeWine(in: context, name: "Hauswein")
        wine.barcode = code
        #expect(BarcodeScan.cellarMatches(barcode: code, entry: nil, in: [wine]) == [wine])
        #expect(BarcodeScan.cellarMatches(barcode: otherCode, entry: nil, in: [wine]).isEmpty)
    }

    @Test("Vorgewählt ist der Jahrgang aus dem Keller, sonst der neueste")
    func preferredVintage() {
        let context = TestStack.makeContext()
        let entries = [
            entry("Pinot Noir", vintage: 2023, gtins: [code]),
            entry("Pinot Noir", vintage: 2021, gtins: [code])
        ]
        #expect(BarcodeScan.preferredEntry(entries, barcode: code, cellar: [])?.vintage == 2023)
        let wine = TestStack.makeWine(in: context, name: "Pinot Noir", producer: "Cicero", vintage: 2021)
        #expect(BarcodeScan.preferredEntry(entries, barcode: code, cellar: [wine])?.vintage == 2021)
    }
}
