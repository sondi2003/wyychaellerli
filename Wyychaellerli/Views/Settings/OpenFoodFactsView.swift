import SwiftUI

/// Einstellungen → „Open Food Facts“: Schalter und die Seite mit Quelle und Lizenz.
///
/// Die Daten stehen unter der Open Database License (ODbL). Für die App zählt die Namensnennung:
/// Quelle und Lizenz stehen hier ausführlich und an jedem Treffer kurz („Daten: Open Food Facts
/// (ODbL)“). Weitergabe und Offenhalten betreffen sie nicht – sie fragt einzelne Codes über die
/// API ab und bietet die Datenbank weder an noch zum Herunterladen. Der Volltext ist verlinkt.
struct OpenFoodFactsSection: View {

    @AppStorage(OpenFoodFacts.enabledKey) private var isEnabled = true

    var body: some View {
        Section {
            Toggle("Strichcodes nachschlagen", isOn: $isEnabled)
            NavigationLink {
                OpenFoodFactsView()
            } label: {
                Label("Datenquelle und Lizenz", systemImage: "doc.text")
            }
        } header: {
            Text(verbatim: "Open Food Facts")
        } footer: {
            Text("Kennt der gemeinsame Katalog einen Strichcode nicht, fragt die App die offene Produktdatenbank Open Food Facts. Gesendet wird nur die Nummer des Strichcodes.")
        }
    }
}

/// Die Seite „Datenquelle und Lizenz“.
struct OpenFoodFactsView: View {

    var body: some View {
        Form {
            Section {
                Text("Open Food Facts ist eine freie, gemeinschaftlich gepflegte Datenbank für Lebensmittel und Getränke. Getragen wird sie vom gemeinnützigen Verein Open Food Facts in Frankreich; erfasst werden die Daten von Freiwilligen auf der ganzen Welt.")
                Link(destination: URL(string: "https://world.openfoodfacts.org")!) {
                    Label(String("openfoodfacts.org"), systemImage: "safari")
                }
            } header: {
                Text("Die Quelle")
            }

            Section {
                fact("barcode", "Gefragt wird nur, wenn der gemeinsame Katalog einen gescannten Strichcode nicht kennt.")
                fact("arrow.up.circle", "Gesendet wird nur die Nummer des Strichcodes – kein Konto, kein Name, kein Standort, nichts aus deinem Keller.")
                fact("arrow.down.circle", "Zurück kommen Name, Marke, Weinart, Herkunftsland und Alkoholgehalt, sofern bekannt.")
                fact("hand.raised", "Die Angaben sind ein Vorschlag. Ins Formular kommen sie erst, wenn du sie übernimmst; den Jahrgang setzt die App nie.")
            } header: {
                Text("Was die App davon nutzt")
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: "Open Database License (ODbL) 1.0")
                        .font(.headline)
                    Text("Die Datenbank von Open Food Facts steht unter der Open Database License. Sie erlaubt, die Daten frei zu nutzen, auch kommerziell, wenn die Quelle genannt wird.")
                }
                .padding(.vertical, 2)
                fact("person.text.rectangle", "Namensnennung: Die App nennt Open Food Facts als Quelle und weist auf die Lizenz hin – hier und an jedem Treffer.")
                Link(destination: URL(string: "https://opendatacommons.org/licenses/odbl/1-0/")!) {
                    Label("Volltext der ODbL", systemImage: "doc.text")
                }
            } header: {
                Text("Lizenz der Datenbank")
            }

            Section {
                Text("Die einzelnen Einträge stehen unter der Database Contents License (DbCL) 1.0.")
                Link(destination: URL(string: "https://opendatacommons.org/licenses/dbcl/1-0/")!) {
                    Label("Volltext der DbCL", systemImage: "doc.text")
                }
                Link(destination: URL(string: "https://world.openfoodfacts.org/terms-of-use")!) {
                    Label("Nutzungsbedingungen von Open Food Facts", systemImage: "doc.text")
                }
            } header: {
                Text("Inhalte und Bedingungen")
            }

            Section {
                Text("Die Daten werden von Freiwilligen erfasst und können unvollständig oder falsch sein. Open Food Facts und diese App übernehmen keine Gewähr. Prüfe übernommene Angaben am Etikett.")
            } header: {
                Text("Ohne Gewähr")
            } footer: {
                Text(verbatim: "Daten: Open Food Facts (openfoodfacts.org), ODbL 1.0")
            }
        }
        .navigationTitle(tr("Datenquelle und Lizenz"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func fact(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        Label {
            Text(text)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(Brand.accent)
        }
    }
}
