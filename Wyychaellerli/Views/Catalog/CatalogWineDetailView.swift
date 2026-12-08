import CoreData
import SwiftUI

/// Ein Wein aus dem gemeinsamen Katalog, aus der Statistik heraus geöffnet.
///
/// Gleich aufgebaut wie die Detailseite eines eigenen Weins (Bühne, Kopf, Karten), aber nur
/// zum Ansehen: Was im Katalog steht, ändert hier niemand. Der eine Knopf führt ins Formular,
/// vorausgefüllt samt Foto – gespeichert wird erst dort.
///
/// Eine Bewertung der Quelle oder eine Trinkreife zeigt die Seite nicht: Der Katalog speichert
/// beides nicht, und eine Zahl ohne Herkunft wäre schlimmer als keine.
struct CatalogWineDetailView: View {

    /// Der ganze Katalog, für die anderen Jahrgänge desselben Weins.
    let entries: [CatalogWine]

    @State private var wine: CatalogWine
    @State private var imageData: Data?
    /// Die Rückseite, falls der Eintrag eine hat (Händler-Import). Hier nicht gezeigt, aber
    /// beim Hinzufügen mitgegeben.
    @State private var backImageData: Data?
    @State private var isLoadingImage = false
    @State private var isAdding = false
    @State private var priceSelection = CatalogPriceCard.Selection()

    @Environment(CatalogCenter.self) private var catalog
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: false)])
    private var cellar: FetchedResults<Wine>

    init(wine: CatalogWine, entries: [CatalogWine]) {
        _wine = State(initialValue: wine)
        self.entries = entries
    }

    private var type: WineType { wine.wineType ?? .red }
    private var matches: [Wine] { CatalogOverview.cellarMatches(of: wine, in: Array(cellar)) }
    private var vintages: [CatalogWine] { CatalogOverview.vintages(of: wine, in: entries) }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                stage
                header
                factTiles
                if !matches.isEmpty { cellarCard }
                if !priceSelection.prices.isEmpty { CatalogPriceCard(selection: priceSelection) }
                if !wine.foodPairings.isEmpty { pairingCard }
                if vintages.count > 1 { vintagesCard }
                factsCard
                addButton
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        // Neuer Jahrgang gewählt: dessen Foto holen.
        .task(id: wine.id) { await loadImage() }
        .loadsCatalogPrices(.entry(wine), into: $priceSelection)
        .sheet(isPresented: $isAdding) {
            WineFormView(mode: .add, catalogEntry: wine,
                         catalogImages: CatalogStore.Images(front: imageData, back: backImageData))
        }
    }

    // MARK: Bühne

    /// Das Flaschenfoto des Katalogs auf zartem Grund, antippbar fürs Vollbild.
    private var stage: some View {
        Group {
            if let imageData, let image = UIImage(data: imageData) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .bottleSignature(for: image)
                    .frame(maxHeight: 300)
                    .labelLens(imageData, title: wine.name)
                    .accessibilityLabel("Flaschenfoto")
            } else if isLoadingImage {
                ProgressView()
                    .frame(height: 160)
            } else {
                WineTypeIcon(type: type, size: 84)
                    .padding(.vertical, 24)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .background(Brand.blush, in: RoundedRectangle(cornerRadius: Brand.Radius.large, style: .continuous))
        .animation(.easeInOut(duration: 0.2), value: imageData)
    }

    // MARK: Kopf

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            if !wine.producer.isEmpty {
                Text(verbatim: wine.producer)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }
            Text(verbatim: wine.vintage > 0 ? "\(wine.name) \(String(wine.vintage))" : wine.name)
                .font(.title2.weight(.bold))
                .contentTransition(.opacity)
            let place = [wine.region, wine.country].filter { !$0.isEmpty }.joined(separator: ", ")
            if !place.isEmpty {
                HStack(spacing: 6) {
                    if let flag = CountryFlag.emoji(for: wine.country) { Text(verbatim: flag) }
                    Text(verbatim: place)
                        .foregroundStyle(.secondary)
                }
                .font(.subheadline)
                .accessibilityElement(children: .combine)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Weinart, Rebsorte, Alkohol als Kacheln – jede nur, wenn sie bekannt ist.
    private var factTiles: some View {
        HStack(spacing: 8) {
            if let known = wine.wineType {
                tile("Weinart", known.displayName, color: known.color)
            }
            if !wine.grape.isEmpty {
                tile("Rebsorte", wine.grape)
            }
            if wine.alcoholPercent > 0 {
                tile("Alkohol", wine.alcoholPercent.formatted(.number.precision(.fractionLength(0...1))) + " %")
            }
        }
    }

    private func tile(_ label: LocalizedStringKey, _ value: String, color: Color = .primary) -> some View {
        VStack(spacing: 3) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(verbatim: value)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(color)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: Brand.Radius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Karten

    /// Liegt dieser Wein schon im Keller? Dann mit Sprung zur eigenen Detailseite.
    private var cellarCard: some View {
        let bottles = matches.reduce(0) { $0 + Int($1.quantity) }
        return NavigationLink(value: matches[0]) {
            HStack(spacing: 12) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(Brand.success)
                VStack(alignment: .leading, spacing: 1) {
                    Text("In deinem Keller")
                        .font(.subheadline.weight(.semibold))
                    Text(verbatim: tr("\(bottles) Flaschen"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Text("Öffnen")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Brand.accent)
            }
            .padding(14)
            .background(Brand.success.opacity(0.12),
                        in: RoundedRectangle(cornerRadius: Brand.Radius.large, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var pairingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Passt zu", systemImage: "fork.knife")
                .font(.headline)
            FlowLayout(spacing: 8) {
                ForEach(wine.foodPairings, id: \.self) { pairing in
                    Text(verbatim: pairing)
                        .font(.subheadline)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(type.color.opacity(0.12), in: Capsule())
                        .foregroundStyle(type.color)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    /// Dieselbe Cuvée in anderen Jahren. Ein Tipp zeigt den anderen Jahrgang hier an.
    private var vintagesCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Andere Jahrgänge im Katalog")
                .font(.headline)
            FlowLayout(spacing: 8) {
                ForEach(vintages) { other in
                    PillChip(
                        title: other.vintage > 0 ? String(other.vintage) : tr("Ohne Jahrgang"),
                        isSelected: other.id == wine.id
                    ) {
                        guard other.id != wine.id else { return }
                        withAnimation(.snappy) {
                            imageData = nil
                            backImageData = nil
                            wine = other
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var factsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Angaben")
                .font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 7) {
                ForEach(facts, id: \.label) { fact in
                    GridRow {
                        Text(verbatim: fact.label)
                            .foregroundStyle(.secondary)
                        Text(verbatim: fact.value)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .font(.subheadline)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var facts: [(label: String, value: String)] {
        var result: [(String, String)] = []
        if !wine.producer.isEmpty { result.append((tr("Produzent"), wine.producer)) }
        if wine.vintage > 0 { result.append((tr("Jahrgang"), String(wine.vintage))) }
        if let known = wine.wineType { result.append((tr("Weinart"), known.displayName)) }
        if !wine.grape.isEmpty { result.append((tr("Rebsorte"), wine.grape)) }
        if !wine.region.isEmpty { result.append((tr("Region"), wine.region)) }
        if !wine.country.isEmpty {
            let flag = CountryFlag.emoji(for: wine.country).map { "\($0) " } ?? ""
            result.append((tr("Land"), flag + wine.country))
        }
        if wine.alcoholPercent > 0 {
            result.append((tr("Alkohol"), wine.alcoholPercent.formatted(.number.precision(.fractionLength(0...1))) + " %"))
        }
        if !wine.gtins.isEmpty { result.append((tr("Strichcode"), wine.gtins.joined(separator: ", "))) }
        return result
    }

    // MARK: Aufnehmen

    private var addButton: some View {
        VStack(spacing: 8) {
            Button {
                isAdding = true
            } label: {
                Label("In meinen Keller aufnehmen", systemImage: "plus")
            }
            .buttonStyle(.brand(.filled, large: true))
            Text("Öffnet das Formular, alles vorausgefüllt samt Foto.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 4)
    }

    // MARK: Foto

    /// Wie im Formular: Das Katalogfoto trägt unten ein Wasserzeichen der Quelle, ein Verlauf
    /// blendet die Flasche dort aus (`CatalogPhotoFade`).
    private func loadImage() async {
        let id = wine.id
        isLoadingImage = true
        defer { if wine.id == id { isLoadingImage = false } }
        let images = await catalog.catalogImages(id)
        guard !Task.isCancelled, wine.id == id else { return }
        imageData = images.front
        backImageData = images.back
    }
}

#Preview {
    NavigationStack {
        CatalogWineDetailView(
            wine: CatalogWine(id: "demo", name: "1000-Eimerberg Riesling Federspiel", producer: "Gritsch Mauritiushof",
                              vintage: 2024, grape: "Riesling", region: "Wachau", country: "Österreich",
                              typeRaw: "white", alcoholPercent: 12.5, source: "import",
                              foodPairings: ["Fisch", "Meeresfrüchte", "Apéro"]),
            entries: []
        )
    }
    .environment(\.managedObjectContext, PreviewData.context)
    .environment(CatalogCenter())
}
