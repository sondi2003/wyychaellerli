import SwiftUI

/// Das gewählte Land der Statistik: die Kachel eines Landes.
struct CatalogSelection: Hashable {
    let country: CatalogOverview.Country
    var id: String { country.id }
}

/// Die Weine des gewählten Landes, im Blatt der Statistik.
///
/// Eine eigene Liste, die für sich scrollt: Das Raster dahinter bleibt stehen. Nur Anzeige und nur
/// Text, aus der Liste, die ohnehin auf dem Gerät liegt. Wer die Weine geliefert hat, steht wie
/// in der Statistik nirgends.
struct CatalogSelectionList: View {

    let selection: CatalogSelection
    let entries: [CatalogWine]

    /// Höhe des Blatts und geöffneter Wein gehören dem Aufrufer (`CatalogStatisticsView`): Beim
    /// Hochziehen auf volle Höhe baut iOS den Inhalt des Blatts neu auf, eigener `@State` fiele
    /// dabei auf „halb hoch“ zurück, und das Blatt spränge sofort wieder herunter.
    @Binding var path: NavigationPath
    /// Halb hoch für die Liste; ein geöffneter Wein bekommt die volle Höhe.
    @Binding var detent: PresentationDetent

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    ForEach(CatalogOverview.wines(inCountry: selection.country.id, from: entries)) { wine in
                        NavigationLink(value: wine) {
                            row(wine)
                        }
                    }
                } header: {
                    HStack(spacing: 6) {
                        if let flag = selection.country.flag { Text(verbatim: flag) }
                        Text(verbatim: selection.country.name)
                        Spacer()
                        Text("\(selection.country.count) Weine")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .scrollContentBackground(.hidden)
            // Die Liste braucht keine Leiste; die Detailseite blendet sie für den Rückweg ein.
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: CatalogWine.self) { wine in
                CatalogWineDetailView(wine: wine, entries: entries)
            }
            .navigationDestination(for: Wine.self) { wine in
                WineDetailView(wine: wine)
            }
        }
        .presentationDetents([.medium, .large], selection: $detent)
        .onChange(of: path.count) { _, count in
            if count > 0 { withAnimation { detent = .large } }
        }
        // Neue Wahl, neue Liste: oben beginnen statt dort, wo die vorige stand.
        .id(selection)
    }

    private func row(_ wine: CatalogWine) -> some View {
        let type = wine.wineType ?? .red
        return HStack(spacing: 12) {
            Image(systemName: type.symbolName)
                .foregroundStyle(type.color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: wine.vintage > 0 ? "\(wine.name) \(String(wine.vintage))" : wine.name)
                let detail = [wine.producer, wine.grape, wine.region].filter { !$0.isEmpty }.joined(separator: " · ")
                if !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}
