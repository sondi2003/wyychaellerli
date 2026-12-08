import SwiftUI

/// „Statistik“: der gemeinsame Katalog in Zahlen (`CatalogCountryGrid`).
///
/// Ein eigenes Blatt, aufgerufen über den Statistik-Knopf links oben im Keller – gegenüber
/// dem Zahnrad. Früher stand die Karte in den Einstellungen; dort suchte sie niemand.
///
/// Der Knopf ist immer da. Ist der Katalog noch klein (`CatalogOverview.minimumForDisplay`),
/// steht statt des Rasters ein ehrlicher Satz: Eine Karte mit zwölf Weinen aus drei Ländern
/// würde den Katalog kleiner machen, als er in Wirklichkeit ist.
struct CatalogStatisticsView: View {

    /// Der Umschalter „Mein Keller / Katalog“ aus `StatisticsView`, oben im Blatt.
    var header: AnyView? = nil

    @Environment(CatalogCenter.self) private var catalog
    @Environment(\.dismiss) private var dismiss
    @AppStorage(AppLanguage.storageKey) private var language: AppLanguage = .system
    @State private var overview: CatalogOverview?
    /// Die Liste, aus der die Zahlen gerechnet sind: Quelle der Weinliste im Blatt.
    @State private var entries: [CatalogWine] = []
    @State private var selection: CatalogSelection?
    /// Höhe und Navigation des Länderblatts, hier statt im Blatt (siehe `CatalogSelectionList`).
    @State private var sheetDetent: PresentationDetent = .medium
    @State private var sheetPath = NavigationPath()
    /// Suche über Name, Produzent, Rebsorte, Region und Land (`CatalogSearch`).
    @State private var query = ""
    @State private var search = CatalogSearch(entries: [])
    @State private var result: CatalogSearch.Result?
    @State private var fieldFilter: CatalogSearch.Field?
    @FocusState private var isSearchFocused: Bool

    /// Ab zwei Zeichen ersetzen die Treffer das Länderraster.
    private var isSearching: Bool {
        CatalogDirectory.fold(query).trimmingCharacters(in: .whitespaces).count >= CatalogSearch.minimumQueryLength
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let header { header }
                if !entries.isEmpty { searchField }
                if isSearching {
                    searchResults
                } else if let overview, overview.isWorthShowing {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(spacing: 12) {
                                CatalogCountryGrid(overview: overview, selectedID: selection?.id) { tapped in
                                    // Dieselbe Kachel noch einmal: Wahl aufheben.
                                    selection = (selection == tapped) ? nil : tapped
                                }
                                if selection == nil {
                                    Text("Tippe auf ein Land, um seine Weine zu sehen.")
                                        .font(.footnote)
                                        .foregroundStyle(.secondary)
                                        .padding(.top, 4)
                                }
                            }
                            .padding([.horizontal, .top])
                            // Mit offenem Blatt Platz darunter lassen, damit auch die unterste Reihe nach oben rutschen kann.
                            .padding(.bottom, selection == nil ? 24 : 360)
                        }
                        // Die gewählte Kachel soll nicht unter dem Blatt verschwinden.
                        .onChange(of: selection?.id) { _, id in
                            // Neues Land: Blatt wieder halb hoch und bei der Liste.
                            sheetDetent = .medium
                            sheetPath = NavigationPath()
                            guard let id else { return }
                            withAnimation { proxy.scrollTo(id, anchor: UnitPoint(x: 0.5, y: 0.25)) }
                        }
                    }
                } else if overview != nil {
                    EmptyState(title: "Der Katalog wächst", symbol: "books.vertical",
                               message: "Sobald genug Weine im gemeinsamen Katalog liegen, siehst du hier, aus welchen Ländern sie kommen.",
                               fillsScreen: false)
                    .padding(.top, 40)
                    Spacer(minLength: 0)
                } else {
                    ProgressView().padding(.top, 60)
                    Spacer(minLength: 0)
                }
            }
            .background(Color(.systemGroupedBackground))
            // Die Weine des Landes in einem Blatt: erst halb hoch, das Raster bleibt oben bedienbar;
            // hochziehen für die ganze Liste, nach unten wischen schliesst es.
            .sheet(isPresented: Binding(
                get: { selection != nil },
                set: { if !$0 { selection = nil } }
            )) {
                if let selection {
                    CatalogSelectionList(selection: selection, entries: entries,
                                         path: $sheetPath, detent: $sheetDetent)
                        .presentationDragIndicator(.visible)
                        .presentationBackgroundInteraction(.enabled(upThrough: .medium))
                }
            }
            .navigationDestination(for: CatalogWine.self) { wine in
                CatalogWineDetailView(wine: wine, entries: entries)
            }
            .navigationDestination(for: Wine.self) { wine in
                WineDetailView(wine: wine)
            }
            // Wer sucht, braucht das Länderblatt nicht.
            .onChange(of: isSearching) { _, searching in
                if searching { selection = nil }
                fieldFilter = nil
            }
            // Kurz warten, bis die Eingabe ruht; gerechnet wird abseits der Oberfläche.
            .task(id: query) {
                guard isSearching else { result = nil; return }
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled else { return }
                let index = search, text = query
                let found = await Task.detached(priority: .userInitiated) { index.search(text) }.value
                guard !Task.isCancelled else { return }
                result = found
                if let fieldFilter, !found.counts.contains(where: { $0.field == fieldFilter }) { self.fieldFilter = nil }
            }
            .appTitle(tr("Statistik"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
            // Wer die Karte aufruft, soll den aktuellen Stand sehen: nach 30 Sekunden neu laden.
            .task { await catalog.refreshDirectory(maxAge: 30) }
            // Neu rechnen, wenn die Liste neu geladen wird oder die Sprache wechselt (Ländernamen).
            .task(id: "\(catalog.directoryVersion)-\(language.rawValue)") {
                let current = catalog.directory.entries
                let locale = language.locale
                entries = current
                search = await Task.detached { CatalogSearch(entries: current) }.value
                let fresh = await Task.detached { CatalogOverview(entries: current, locale: locale) }.value
                overview = fresh
                // Die Wahl bleibt beim Land, trägt aber die aktuelle Zahl; ein Land, das es nicht mehr gibt, fällt weg.
                if let chosen = selection {
                    selection = fresh.countries.first { $0.id == chosen.id }.map(CatalogSelection.init(country:))
                }
            }
        }
    }

    // MARK: Suche

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Wein, Produzent, Rebsorte, Region", text: $query)
                .focused($isSearchFocused)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(.search)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Entfernen")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: Brand.Radius.medium, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Brand.Radius.medium, style: .continuous)
                .strokeBorder(Brand.accent, lineWidth: 1.5)
                .opacity(isSearchFocused ? 1 : 0)
        )
        .animation(.snappy, value: isSearchFocused)
        .padding(.horizontal)
        .padding(.bottom, 8)
    }

    /// Höchstens so viele Zeilen; die Zahl darüber nennt trotzdem alle.
    private static let shownLimit = 300

    @ViewBuilder
    private var searchResults: some View {
        if let result {
            if result.hits.isEmpty {
                EmptyState(title: "Nichts gefunden", symbol: "magnifyingglass",
                           message: "Versuch es mit einem Teil des Namens, dem Produzenten, einer Rebsorte oder einer Region.",
                           fillsScreen: false)
                    .padding(.top, 24)
                Spacer(minLength: 0)
            } else {
                let shown = result.hits.filter { fieldFilter == nil || $0.field == fieldFilter }
                List {
                    Section {
                        ForEach(shown.prefix(Self.shownLimit)) { hit in
                            NavigationLink(value: hit.entry) {
                                hitRow(hit)
                            }
                        }
                        if shown.count > Self.shownLimit {
                            Text("Die ersten \(Self.shownLimit) Treffer. Mit einem weiteren Wort wird die Liste kürzer.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    } header: {
                        resultHeader(result)
                    }
                }
                .listStyle(.insetGrouped)
                .scrollContentBackground(.hidden)
                .scrollDismissesKeyboard(.immediately)
            }
        } else {
            ProgressView().padding(.top, 40)
            Spacer(minLength: 0)
        }
    }

    /// Trefferzahl und Chips je Feld („Region 36“, „Name 2“).
    private func resultHeader(_ result: CatalogSearch.Result) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text(verbatim: tr("\(result.hits.count) Weine"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                if result.isFuzzy {
                    Text("· ähnlich geschrieben")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if result.counts.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        PillChip(title: tr("Alle") + " \(result.hits.count)", isSelected: fieldFilter == nil) {
                            fieldFilter = nil
                        }
                        ForEach(result.counts, id: \.field) { item in
                            PillChip(title: item.field.title + " \(item.count)", isSelected: fieldFilter == item.field) {
                                fieldFilter = fieldFilter == item.field ? nil : item.field
                            }
                        }
                    }
                }
            }
        }
        .textCase(nil)
        .padding(.bottom, 4)
    }

    private func hitRow(_ hit: CatalogSearch.Hit) -> some View {
        let wine = hit.entry
        let type = wine.wineType ?? .red
        let detail = [wine.producer, wine.grape].filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 12) {
            Image(systemName: type.symbolName)
                .foregroundStyle(type.color)
                .frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: wine.vintage > 0 ? "\(wine.name) \(String(wine.vintage))" : wine.name)
                HStack(spacing: 4) {
                    if let flag = CountryFlag.emoji(for: wine.country) { Text(verbatim: flag) }
                    if !detail.isEmpty { Text(verbatim: detail).lineLimit(1) }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(verbatim: hitLabel(hit))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .foregroundStyle(Brand.accent)
                    .background(Brand.accent.opacity(0.14), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// Worauf der Treffer passt. Bei Region, Rebsorte und Land samt Wert, weil der sonst
    /// nicht in der Zeile steht oder untergeht.
    private func hitLabel(_ hit: CatalogSearch.Hit) -> String {
        switch hit.field {
        case .name, .producer: return hit.field.title
        case .grape: return hit.field.title + ": " + hit.entry.grape
        case .region: return hit.field.title + ": " + hit.entry.region
        case .country: return hit.field.title + ": " + hit.entry.country
        }
    }
}

#Preview {
    CatalogStatisticsView()
        .environment(CatalogCenter())
}
