import CoreData
import SwiftUI

/// „Strichcode scannen“: Kamera auf den Code, sofort im Katalog nachsehen.
///
/// Ablauf: Live-Kamera (`BarcodeCameraView`) → Treffer im Katalog mit Jahrgangswahl →
/// entweder **eine Flasche dazu** (der Wein liegt schon im Keller) oder ins Formular.
/// Ohne Treffer fragt die App Open Food Facts (Code → Produkt). Danach geht es zum Etikett-Scan
/// oder zum Formular, der Code kommt jeweils mit – mit einem Treffer auf Wunsch auch dessen Angaben.
/// Ohne Kamera (Simulator, iPad ohne Rückkamera) und bei einem beschädigten Code tippt man
/// die Ziffern ein.
struct BarcodeAddView: View {

    /// Wohin es nach dem Scan geht. Die Ansicht schliesst sich selbst; `ContentView` öffnet
    /// danach das Formular oder die Kamera.
    enum Outcome {
        case catalog(CatalogWine, CatalogStore.Images, barcode: String)
        case scanLabel(barcode: String)
        case manual(barcode: String)
        /// „Mit diesen Angaben erfassen“: Formular mit dem Treffer von Open Food Facts.
        case openFoodFacts(OpenFoodFacts.Product)
    }

    let onFinish: (Outcome) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(CatalogCenter.self) private var catalog
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: false)],
                  predicate: NSPredicate(format: "isArchived == NO"))
    private var cellar: FetchedResults<Wine>

    private enum Phase: Equatable {
        case scanning
        case typing
        case lookingUp(String)
        case result(String)
        case added
    }

    @State private var phase: Phase = BarcodeCameraView.isAvailable ? .scanning : .typing
    @State private var typed = ""
    @State private var entries: [CatalogWine] = []
    @State private var selected: CatalogWine?
    @State private var thumbnail: Data?
    @State private var isLoadingImages = false
    @State private var addedWine: Wine?
    @State private var foundTrigger = 0
    /// Ohne Katalogtreffer: läuft die Frage an Open Food Facts noch, und was kam zurück?
    @State private var isAskingOpenFoodFacts = false
    @State private var openFoodFactsProduct: OpenFoodFacts.Product?
    @FocusState private var isTypingFocused: Bool

    var body: some View {
        Group {
            if phase == .scanning {
                cameraScreen
            } else {
                NavigationStack {
                    content
                        .navigationTitle(tr("Strichcode"))
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button(phase == .added ? "Fertig" : "Abbrechen") { dismiss() }
                            }
                        }
                        .background(Color(.systemGroupedBackground))
                }
            }
        }
        .sensoryFeedback(.success, trigger: foundTrigger)
    }

    // MARK: Kamera

    private var cameraScreen: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            BarcodeCameraView { code in
                foundTrigger += 1
                lookUp(code)
            }
            .ignoresSafeArea()
            RoundedRectangle(cornerRadius: Brand.Radius.large, style: .continuous)
                .strokeBorder(.white.opacity(0.9), lineWidth: 2)
                .frame(width: 280, height: 150)
                .accessibilityHidden(true)
            VStack {
                HStack {
                    Button("Abbrechen") { dismiss() }
                        .buttonStyle(.glass)
                    Spacer()
                }
                .padding()
                Spacer()
                Text("Strichcode in den Rahmen halten")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.white)
                    .padding(.bottom, 12)
                Button {
                    phase = .typing
                } label: {
                    Label("Ziffern eintippen", systemImage: "keyboard")
                }
                .buttonStyle(.glass)
                .padding(.bottom, 24)
            }
        }
    }

    // MARK: Inhalt

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .scanning:
            EmptyView()
        case .typing:
            typingForm
        case .lookingUp:
            ProgressView("Suche im Katalog …")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .result(let code):
            ScrollView {
                if entries.isEmpty, cellarMatches(code: code).isEmpty {
                    notFound(code)
                } else {
                    found(code)
                }
            }
        case .added:
            addedConfirmation
        }
    }

    private var typingForm: some View {
        Form {
            Section {
                TextField("Ziffern unter dem Strichcode", text: $typed)
                    .keyboardType(.numberPad)
                    .focused($isTypingFocused)
                    .onSubmit(searchTyped)
            } footer: {
                if Barcode.hasInvalidEntry(in: typed), typed.filter(\.isNumber).count >= 8 {
                    Text("Kein gültiger Strichcode: 13 oder 8 Ziffern, und die letzte muss stimmen.")
                } else {
                    Text("Die 13 oder 8 Ziffern stehen unter den Strichen.")
                }
            }
            Section {
                Button("Im Katalog suchen", action: searchTyped)
                    .disabled(Barcode.normalized(typed).isEmpty)
            }
        }
        .onAppear { isTypingFocused = true }
    }

    private func searchTyped() {
        let code = Barcode.normalized(typed)
        guard !code.isEmpty else { return }
        lookUp(code)
    }

    // MARK: Treffer

    private func found(_ code: String) -> some View {
        let entry = selected
        let matches = cellarMatches(code: code)
        return VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: (entries.isEmpty ? tr("Schon im Keller") : tr("Im Katalog gefunden")) + " · " + code)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)

            wineCard(entry: entry, fallback: matches.first)

            if entries.count > 1 {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Welcher Jahrgang?")
                        .font(.subheadline.weight(.semibold))
                    FlowLayout(spacing: 8) {
                        ForEach(entries) { option in
                            PillChip(title: vintageTitle(option), isSelected: option.id == entry?.id) {
                                select(option)
                            }
                        }
                    }
                }
            }

            if let wine = matches.first {
                Label {
                    Text(verbatim: tr("Schon im Keller: \(Int(wine.quantity)) Flaschen"))
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                }
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Brand.success)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Brand.success.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: Brand.Radius.medium, style: .continuous))
            }

            VStack(spacing: 10) {
                if let wine = matches.first {
                    Button {
                        wine.addBottle()
                        addedWine = wine
                        phase = .added
                    } label: {
                        Label("Eine Flasche dazu", systemImage: "plus")
                    }
                    .buttonStyle(.brand(.filled, large: true))
                    if let entry {
                        Button("Trotzdem neu erfassen") { adopt(entry, code: code) }
                            .buttonStyle(.brandOutline)
                    }
                } else if let entry {
                    Button {
                        adopt(entry, code: code)
                    } label: {
                        if isLoadingImages {
                            ProgressView()
                        } else {
                            Label("In den Keller legen", systemImage: "arrow.down.to.line")
                        }
                    }
                    .buttonStyle(.brand(.filled, large: true))
                }
                Button("Anderen Strichcode scannen", action: restart)
                    .font(.subheadline)
                    .padding(.top, 4)
            }
            .disabled(isLoadingImages)
            .padding(.top, 4)
        }
        .padding()
    }

    private func wineCard(entry: CatalogWine?, fallback: Wine?) -> some View {
        let vintage = entry?.vintage ?? fallback.map { Int($0.vintage) } ?? 0
        let name = (entry.map(\.name) ?? fallback?.name ?? "") + (vintage > 0 ? " \(vintage)" : "")
        let producer = entry.map(\.producer) ?? fallback?.producer ?? ""
        let place = [entry?.region ?? fallback?.region ?? "", entry?.country ?? fallback?.country ?? ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
        let image = thumbnail ?? fallback?.labelImageData
        return HStack(alignment: .top, spacing: 14) {
            Group {
                if let image, let uiImage = UIImage(data: image) {
                    Image(uiImage: uiImage).resizable().scaledToFill()
                } else {
                    Image(systemName: "wineglass")
                        .font(.title2)
                        .foregroundStyle(Brand.accent)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Brand.accent.opacity(0.12))
                }
            }
            .frame(width: 64, height: 88)
            .clipShape(RoundedRectangle(cornerRadius: Brand.Radius.small, style: .continuous))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: name).font(.headline)
                if !producer.isEmpty {
                    Text(verbatim: producer).font(.subheadline).foregroundStyle(.secondary)
                }
                if !place.isEmpty {
                    HStack(spacing: 4) {
                        if let flag = CountryFlag.emoji(for: entry?.country ?? fallback?.country ?? "") {
                            Text(verbatim: flag)
                        }
                        Text(verbatim: place)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: Brand.Radius.large, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    private func vintageTitle(_ entry: CatalogWine) -> String {
        entry.vintage > 0 ? String(entry.vintage) : tr("Ohne Jahrgang")
    }

    // MARK: Kein Treffer

    @ViewBuilder
    private func notFound(_ code: String) -> some View {
        if isAskingOpenFoodFacts {
            ProgressView("Suche bei Open Food Facts …")
                .frame(maxWidth: .infinity)
                .padding(.top, 80)
        } else if let product = openFoodFactsProduct {
            openFoodFactsFound(product, code: code)
        } else {
            notFoundAnywhere(code)
        }
    }

    /// Nicht im Katalog, aber bei Open Food Facts: zeigen, was dort steht. Das Etikett bleibt
    /// der Hauptweg, weil nur es den Jahrgang kennt.
    private func openFoodFactsFound(_ product: OpenFoodFacts.Product, code: String) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: tr("Bei Open Food Facts gefunden") + " · " + code)
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                Text(verbatim: product.name).font(.headline)
                if !product.brand.isEmpty {
                    Text(verbatim: product.brand).font(.subheadline).foregroundStyle(.secondary)
                }
                let facts = [WineType(rawValue: product.typeRaw)?.displayName ?? "", product.country,
                             product.alcoholPercent > 0
                                ? product.alcoholPercent.formatted(.number.precision(.fractionLength(0...1))) + " % vol" : ""]
                    .filter { !$0.isEmpty }
                if !facts.isEmpty {
                    FlowLayout(spacing: 6) {
                        ForEach(facts, id: \.self) { fact in
                            Text(verbatim: fact)
                                .font(.caption.weight(.medium))
                                .padding(.horizontal, 9)
                                .padding(.vertical, 4)
                                .background(Color(.tertiarySystemFill), in: Capsule())
                        }
                    }
                }
                Text("Daten: Open Food Facts (ODbL)")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .padding(.top, 2)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: Brand.Radius.large, style: .continuous))
            .accessibilityElement(children: .combine)

            Text("Nicht im gemeinsamen Katalog. Den Jahrgang kennt Open Food Facts nicht – den liest das Etikett.")
                .font(.footnote)
                .foregroundStyle(.secondary)

            VStack(spacing: 10) {
                Button {
                    finish(.scanLabel(barcode: code))
                } label: {
                    Label("Etikett fotografieren", systemImage: "camera")
                }
                .buttonStyle(.brand(.filled, large: true))
                Button("Mit diesen Angaben erfassen") { finish(.openFoodFacts(product)) }
                    .buttonStyle(.brandOutline)
                Button("Anderen Strichcode scannen", action: restart)
                    .font(.subheadline)
                    .padding(.top, 4)
            }
            .padding(.top, 4)
        }
        .padding()
    }

    private func notFoundAnywhere(_ code: String) -> some View {
        EmptyState(title: "Noch nicht im Katalog", symbol: "barcode",
                   message: "Erfasse den Wein mit einem Foto vom Etikett. Der Strichcode wird mitgespeichert, damit ihn der Nächste findet.",
                   fillsScreen: false) {
            Button {
                finish(.scanLabel(barcode: code))
            } label: {
                Label("Etikett fotografieren", systemImage: "camera")
            }
            .buttonStyle(.brandFilled)
            Button {
                finish(.manual(barcode: code))
            } label: {
                Label("Ohne Foto erfassen", systemImage: "square.and.pencil")
            }
            .buttonStyle(.brandOutline)
            Button("Anderen Strichcode scannen", action: restart)
                .font(.subheadline)
                .padding(.top, 6)
        }
        .padding(.top, 24)
    }

    // MARK: Hinzugebucht

    private var addedConfirmation: some View {
        EmptyState(title: "Eine Flasche dazugebucht", symbol: "checkmark",
                   message: LocalizedStringKey(addedMessage), fillsScreen: false) {
            Button("Fertig") { dismiss() }
                .buttonStyle(.brandFilled)
            Button("Anderen Strichcode scannen", action: restart)
                .font(.subheadline)
                .padding(.top, 6)
        }
        .padding(.top, 40)
        .frame(maxHeight: .infinity, alignment: .top)
    }

    private var addedMessage: String {
        guard let wine = addedWine else { return "" }
        return tr("\(wine.name): jetzt \(Int(wine.quantity)) Flaschen im Keller.")
    }

    // MARK: Ablauf

    private func cellarMatches(code: String) -> [Wine] {
        BarcodeScan.cellarMatches(barcode: code, entry: selected, in: Array(cellar))
    }

    private func lookUp(_ code: String) {
        isTypingFocused = false
        phase = .lookingUp(code)
        Task {
            let found = await catalog.entries(forBarcode: code)
            entries = found
            select(BarcodeScan.preferredEntry(found, barcode: code, cellar: Array(cellar)))
            let asksOpenFoodFacts = found.isEmpty && cellarMatches(code: code).isEmpty && OpenFoodFacts.isEnabled
            isAskingOpenFoodFacts = asksOpenFoodFacts
            phase = .result(code)
            guard asksOpenFoodFacts else { return }
            let product = await OpenFoodFactsClient.shared.product(for: code)
            guard phase == .result(code) else { return }
            openFoodFactsProduct = product
            isAskingOpenFoodFacts = false
        }
    }

    private func select(_ entry: CatalogWine?) {
        selected = entry
        thumbnail = nil
        guard let entry else { return }
        Task {
            let image = await catalog.catalogImage(entry.id)
            if selected?.id == entry.id { thumbnail = image }
        }
    }

    private func adopt(_ entry: CatalogWine, code: String) {
        isLoadingImages = true
        Task {
            let images = await catalog.catalogImages(entry.id)
            isLoadingImages = false
            finish(.catalog(entry, images, barcode: code))
        }
    }

    private func restart() {
        entries = []
        selected = nil
        thumbnail = nil
        addedWine = nil
        openFoodFactsProduct = nil
        isAskingOpenFoodFacts = false
        typed = ""
        phase = BarcodeCameraView.isAvailable ? .scanning : .typing
    }

    private func finish(_ outcome: Outcome) {
        onFinish(outcome)
        dismiss()
    }
}
