import Testing
@testable import Wyychaellerli

/// Die Suche der Statistik über alle Felder – mit den Beispielen, für die sie gebaut ist.
struct CatalogSearchTests {

    private func wine(_ id: String, _ name: String, producer: String = "", grape: String = "",
                      region: String = "", country: String = "", vintage: Int = 2020) -> CatalogWine {
        CatalogWine(id: id, name: name, producer: producer, vintage: vintage, grape: grape, region: region,
                    country: country, typeRaw: "red", alcoholPercent: 0, source: "import")
    }

    private var catalog: CatalogSearch {
        CatalogSearch(entries: [
            wine("senza", "Senza Parole", producer: "Tenute Rubino", grape: "Primitivo", region: "Salento", country: "Italien"),
            wine("prim", "Sessantanni", producer: "San Marzano", grape: "Primitivo", region: "Manduria", country: "Italien"),
            wine("lieb1", "Spätburgunder", producer: "Schlossgut Liebieg", region: "Pfalz", country: "Deutschland"),
            wine("lieb2", "Riesling Trocken", producer: "Schlossgut Liebieg", grape: "Riesling", region: "Pfalz", country: "Deutschland"),
            wine("mos1", "Wehlener Sonnenuhr", producer: "J.J. Prüm", grape: "Riesling", region: "Mosel", country: "Deutschland"),
            wine("mos2", "Mosel Riesling", producer: "Markus Molitor", grape: "Riesling", region: "Pfalz", country: "Deutschland"),
            wine("rhh", "Morstein", producer: "Wittmann", grape: "Riesling", region: "Rheinhessen", country: "Deutschland")
        ])
    }

    @Test("„senza parole“ findet über den Namen")
    func byName() {
        let result = catalog.search("senza parole")
        #expect(result.hits.map(\.id) == ["senza"])
        #expect(result.hits.first?.field == .name)
    }

    @Test("Mit Jahrgang: „senza parole 2020“ trifft, „senza parole 2019“ nicht")
    func withVintage() {
        #expect(catalog.search("senza parole 2020").hits.map(\.id) == ["senza"])
        #expect(catalog.search("senza parole 2019").hits.isEmpty)
    }

    @Test("„primitivo“ findet über die Rebsorte")
    func byGrape() {
        let result = catalog.search("primitivo")
        #expect(Set(result.hits.map(\.id)) == ["senza", "prim"])
        #expect(result.hits.allSatisfy { $0.field == .grape })
    }

    @Test("„schlossut liebieg“ findet den Produzenten trotz Tippfehler")
    func producerWithTypo() {
        let result = catalog.search("schlossut liebieg")
        #expect(Set(result.hits.map(\.id)) == ["lieb1", "lieb2"])
        #expect(result.isFuzzy)
        #expect(result.hits.allSatisfy { $0.field == .producer })
    }

    @Test("„mosel“: Region und Name, der Name zählt als Namenstreffer")
    func regionAndName() {
        let result = catalog.search("Mosel")
        #expect(Set(result.hits.map(\.id)) == ["mos1", "mos2"])
        #expect(result.hits.first { $0.id == "mos1" }?.field == .region)
        #expect(result.hits.first { $0.id == "mos2" }?.field == .name)
        #expect(result.counts.map(\.field) == [.name, .region])
    }

    @Test("„rheinhessen“ findet über die Region, Akzente und Grossschreibung egal")
    func regionFolded() {
        #expect(catalog.search("RHEINHESSEN").hits.map(\.id) == ["rhh"])
        #expect(catalog.search("spatburgunder").hits.map(\.id) == ["lieb1"])
    }

    @Test("Genaue Treffer verdrängen unscharfe")
    func exactBeatsFuzzy() {
        // „Riesling“ steht genau in mehreren Weinen; ein unscharfer Treffer darf nicht dazukommen.
        let result = catalog.search("riesling")
        #expect(!result.isFuzzy)
        #expect(result.hits.allSatisfy { !$0.isFuzzy })
    }

    @Test("Zu kurze Eingabe und Unbekanntes liefern nichts")
    func nothing() {
        #expect(catalog.search("m").hits.isEmpty)
        #expect(catalog.search("xyzabc").hits.isEmpty)
    }
}
