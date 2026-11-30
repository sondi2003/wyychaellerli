import Testing
@testable import Wyychaellerli

/// Die Detailseite eines Katalogweins: andere Jahrgänge und „In deinem Keller“.
@MainActor
struct CatalogDetailTests {

    private func entry(_ id: String, _ name: String, _ producer: String, _ vintage: Int) -> CatalogWine {
        CatalogWine(id: id, name: name, producer: producer, vintage: vintage, grape: "", region: "",
                    country: "", typeRaw: "red", alcoholPercent: 0, source: "import")
    }

    @Test("Andere Jahrgänge: gleicher Wein, aufsteigend, jeder Jahrgang einmal")
    func vintagesOfSameWine() {
        let current = entry("b", "Aeiou", "Christian Tschida", 2023)
        let all = [
            entry("a", "Aeiou", "Christian Tschida", 2025),
            current,
            entry("c", "AEIOU", "Christian Tschida", 2021),       // Schreibweise egal
            entry("d", "Aeiou", "Christian Tschida", 2025),       // Jahrgang doppelt
            entry("e", "Aeiou Reserve", "Christian Tschida", 2022), // anderer Wein
            entry("f", "Aeiou", "Anderer Produzent", 2020)        // anderer Produzent
        ]
        let years = CatalogOverview.vintages(of: current, in: all).map(\.vintage)
        #expect(years == [2021, 2023, 2025])
    }

    @Test("Ohne andere Jahrgänge steht nur der Wein selbst da")
    func onlyItself() {
        let current = entry("x", "Admiral", "Weingut Pöckl", 2023)
        #expect(CatalogOverview.vintages(of: current, in: []).map(\.id) == ["x"])
    }

    @Test("Im Keller: gleicher Schlüssel, Archiv zählt nicht, anderer Jahrgang auch nicht")
    func cellarMatches() {
        let context = TestStack.makeContext()
        let same = TestStack.makeWine(in: context, name: "Admiral", producer: "Weingut Pöckl", vintage: 2023, quantity: 2)
        TestStack.makeWine(in: context, name: "Admiral", producer: "Weingut Pöckl", vintage: 2021, quantity: 1)
        TestStack.makeWine(in: context, name: "Admiral", producer: "Weingut Pöckl", vintage: 2023, quantity: 4, isArchived: true)
        let wines = (try? context.fetch(Wine.fetchRequest())) ?? []
        let found = CatalogOverview.cellarMatches(of: entry("k", "Admiral", "Weingut Pöckl", 2023), in: wines)
        #expect(found.map(\.objectID) == [same.objectID])
    }
}
