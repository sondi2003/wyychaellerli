import Foundation
import Testing
@testable import Wyychaellerli

/// Open Food Facts, Code → Wein: was aus einer Antwort wird und was nicht.
struct OpenFoodFactsTests {

    private func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    private func answer(_ product: [String: Any], status: Int = 1) -> Data {
        json(["status": status, "code": "8410441412065", "product": product])
    }

    @Test("Ein vollständiger Wein wird gelesen")
    func fullProduct() throws {
        let data = answer([
            "product_name": "Faustino V Reserva",
            "product_name_de": "Faustino V Reserva Rioja",
            "brands": "Faustino, Grupo Faustino",
            "categories_tags": ["en:beverages", "en:wines", "en:red-wines"],
            "origins_tags": ["en:spain"],
            "nutriments": ["alcohol": 13.5]
        ])
        let product = try #require(OpenFoodFacts.parse(data, code: "8410441412065", language: "de"))
        #expect(product.name == "Faustino V Reserva Rioja")
        #expect(product.brand == "Faustino")
        #expect(product.typeRaw == "red")
        #expect(product.country == "Spanien")
        #expect(product.alcoholPercent == 13.5)
    }

    @Test("Der Name folgt der Sprache der App, sonst der festen Reihenfolge")
    func nameLanguage() throws {
        let data = answer(["product_name": "Allgemein", "product_name_fr": "Nom français", "product_name_it": "Nome"])
        #expect(OpenFoodFacts.parse(data, code: "1", language: "it")?.name == "Nome")
        #expect(OpenFoodFacts.parse(data, code: "1", language: "de")?.name == "Nom français")
        #expect(OpenFoodFacts.parse(data, code: "1", language: "sr-Latn")?.name == "Nom français")
    }

    @Test("Herkunft in der Sprache der App, Verkaufsländer zählen nicht")
    func countryLanguage() throws {
        let data = answer(["product_name": "Chianti", "origins_tags": ["en:italy"], "countries_tags": ["en:switzerland"]])
        #expect(OpenFoodFacts.parse(data, code: "1", language: "fr")?.country == "Italie")
        let soldOnly = answer(["product_name": "Chianti", "countries_tags": ["en:switzerland"]])
        #expect(OpenFoodFacts.parse(soldOnly, code: "1", language: "de")?.country == "")
        #expect(OpenFoodFacts.countryName("en:united-states") == "Vereinigte Staaten")
        #expect(OpenFoodFacts.countryName("en:atlantis") == nil)
    }

    @Test("Kein Wein: Bier, Saft und Spirituosen fallen weg")
    func notWine() {
        let beer = answer(["product_name": "Lager", "categories_tags": ["en:beverages", "en:beers"]])
        #expect(OpenFoodFacts.parse(beer, code: "1") == nil)
        let unknown = answer(["product_name": "Etwas ohne Kategorie"])
        #expect(OpenFoodFacts.parse(unknown, code: "1") != nil)
    }

    @Test("Ohne Produkt oder ohne Namen kein Treffer")
    func missing() {
        #expect(OpenFoodFacts.parse(json(["status": 0, "status_verbose": "product not found"]), code: "1") == nil)
        #expect(OpenFoodFacts.parse(answer(["brands": "Nur Marke", "product_name": "  "]), code: "1") == nil)
        #expect(OpenFoodFacts.parse(Data("kein json".utf8), code: "1") == nil)
    }

    @Test("Ein Jahrgang im Namen fällt weg, er ist der einer fremden Flasche")
    func yearRemoved() {
        let data = answer(["product_name": "Faustino V Wein 2012"])
        #expect(OpenFoodFacts.parse(data, code: "1")?.name == "Faustino V Wein")
        #expect(OpenFoodFacts.withoutYear("Cuvée 1900 Réserve") == "Cuvée Réserve")
        #expect(OpenFoodFacts.withoutYear("Nr. 7 Rosso") == "Nr. 7 Rosso")
    }

    @Test("Weinart: die genaueste Kategorie gewinnt")
    func wineTypes() {
        #expect(OpenFoodFacts.wineType(["en:wines", "en:red-wines", "en:mulled-wines"]) == "mulled")
        #expect(OpenFoodFacts.wineType(["en:wines", "en:white-wines", "en:sparkling-wines"]) == "sparkling")
        #expect(OpenFoodFacts.wineType(["en:wines", "en:champagnes"]) == "sparkling")
        #expect(OpenFoodFacts.wineType(["en:wines", "en:rose-wines"]) == "rose")
        #expect(OpenFoodFacts.wineType(["en:wines"]) == "")
    }

    @Test("Alkohol nur in einem Bereich, den Wein haben kann")
    func alcohol() {
        #expect(OpenFoodFacts.alcohol(["alcohol_100g": "12.5"]) == 12.5)
        #expect(OpenFoodFacts.alcohol(["alcohol": 40.0]) == 0)
        #expect(OpenFoodFacts.alcohol(nil) == 0)
    }

    @Test("Die Adresse fragt nur Ziffern und nur die nötigen Felder")
    func address() throws {
        #expect(OpenFoodFacts.url(for: "12a") == nil)
        let url = try #require(OpenFoodFacts.url(for: "7610742595073")).absoluteString
        #expect(url.hasPrefix("https://world.openfoodfacts.org/api/v2/product/7610742595073.json?fields="))
        #expect(url.contains("origins_tags"))
    }

    @Test("Die Zusammenfassung nennt nur, was bekannt ist")
    func summary() {
        let full = OpenFoodFacts.Product(code: "1", name: "Faustino V", brand: "Faustino", typeRaw: "",
                                         country: "Spanien", alcoholPercent: 13.5)
        #expect(OpenFoodFacts.summary(full, locale: Locale(identifier: "de_CH")).hasSuffix("Spanien · 13.5 % vol"))
        #expect(OpenFoodFacts.summary(full, locale: Locale(identifier: "de_DE")).hasPrefix("Faustino · "))
        let bare = OpenFoodFacts.Product(code: "1", name: "X", brand: "", typeRaw: "", country: "", alcoholPercent: 0)
        #expect(OpenFoodFacts.summary(bare) == "")
    }
}

/// Das Formular und ein Treffer von Open Food Facts.
@MainActor
@Suite("Open Food Facts im Formular")
struct OpenFoodFactsFormTests {

    private let faustino = OpenFoodFacts.Product(
        code: "8410441412065", name: "Faustino V Reserva", brand: "Faustino",
        typeRaw: "white", country: "Spanien", alcoholPercent: 13.5)

    @Test("Übernehmen: Name und Produzent ersetzt, Leeres gefüllt, Jahrgang nie")
    func adopt() {
        let model = WineFormViewModel(mode: .add)
        model.name = "Faustino V"
        model.vintage = 2018
        model.country = "Rioja-Land"
        model.offerOpenFoodFacts(faustino)
        #expect(model.openFoodFactsCandidate == faustino)
        model.confirmOpenFoodFacts()
        #expect(model.name == "Faustino V Reserva")
        #expect(model.producer == "Faustino")
        #expect(model.vintage == 2018)
        #expect(model.country == "Rioja-Land")
        #expect(model.alcoholPercent == 13.5)
        #expect(model.type == .white)
        #expect(model.openFoodFactsCandidate == nil)
        #expect(model.openFoodFactsAdopted == faustino)
        // Schon übernommen: wird nicht noch einmal angeboten.
        model.offerOpenFoodFacts(faustino)
        #expect(model.openFoodFactsCandidate == nil)
    }

    @Test("Nicht übernehmen: derselbe Code kommt nicht wieder, das Formular bleibt")
    func decline() {
        let model = WineFormViewModel(mode: .add)
        model.name = "Etikett"
        model.offerOpenFoodFacts(faustino)
        model.declineOpenFoodFacts()
        model.offerOpenFoodFacts(faustino)
        #expect(model.openFoodFactsCandidate == nil)
        #expect(model.name == "Etikett")
    }

    @Test("Der eigene Katalog geht vor")
    func catalogFirst() {
        let model = WineFormViewModel(mode: .add)
        model.offerOpenFoodFacts(faustino)
        let entry = CatalogWine(
            id: "wine_x", name: "Faustino V", producer: "Bodegas Faustino", vintage: 2016, grape: "",
            region: "Rioja", country: "Spanien", typeRaw: "red", alcoholPercent: 0, source: "import")
        model.offerCatalogEntry(entry)
        #expect(model.openFoodFactsCandidate == nil)
        #expect(model.catalogCandidate?.id == "wine_x")
        model.offerOpenFoodFacts(faustino)
        #expect(model.openFoodFactsCandidate == nil)
    }
}
