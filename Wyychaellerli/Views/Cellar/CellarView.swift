import SwiftUI
import CoreData
import TipKit

/// Tab 1: Liste aller Weine mit Bestand, Schnell-Abbuchung und Hinzufügen.
struct CellarView: View {

    private let consumeTip = ConsumeTip()
    private let scanOptionsTip = ScanOptionsTip()
    /// Nur ein Tipp aufs Mal: Der zweite kommt erst, wenn der erste erledigt oder weg ist.
    @State private var showsConsumeTip = true

    @Environment(\.managedObjectContext) private var context
    @Environment(\.openSettings) private var openSettings
    @Environment(CatalogCenter.self) private var catalog
    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(key: "createdAt", ascending: false)],
        animation: .default
    ) private var fetchedWines: FetchedResults<Wine>
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var priceWatches: FetchedResults<PriceWatch>
    @AppStorage(PriceAlarm.enabledKey) private var isPriceAlarmEnabled = true
    @State private var viewModel = CellarViewModel()
    @State private var isShowingFilters = false
    /// Offene Statistik und ihr erster Tab: der Hinweis auf Angebote öffnet „Preisalarm“.
    @State private var statisticsScope: StatisticsView.Scope?
    /// Wein, der gerade bewertet wird – nach dem Austrinken der letzten Flasche.
    @State private var wineToRate: Wine?
    /// Wein, dessen Löschen noch bestätigt werden muss. Löschen ist endgültig und geht
    /// über iCloud auf alle Geräte – deshalb nie mit einem einzigen Wisch.
    @State private var wineToDelete: Wine?

    /// FetchedResults als Array, damit Filter und Zusammenfassung damit rechnen können.
    private var wines: [Wine] { Array(fetchedWines) }

    var body: some View {
        NavigationStack {
            // Getrennt, weil die lange Modifier-Kette den Typprüfer sonst überfordert.
            rootContent
                .confirmationDialog(
                    "Wein löschen?",
                    isPresented: Binding(
                        get: { wineToDelete != nil },
                        set: { if !$0 { wineToDelete = nil } }
                    ),
                    titleVisibility: .visible,
                    presenting: wineToDelete
                ) { wine in
                    Button("Endgültig löschen", role: .destructive) {
                        viewModel.delete(wine, in: context)
                        wineToDelete = nil
                    }
                    Button("Abbrechen", role: .cancel) { wineToDelete = nil }
                } message: { wine in
                    Text("„\(wine.nameWithVintage)“ wird mit Etikett, Bewertungen und Regalplatz entfernt – auch auf den anderen Geräten. Zum Aufbewahren lieber archivieren.")
                }
        }
    }

    private var rootContent: some View {
            Group {
                if wines.isEmpty {
                    emptyCellar
                } else {
                    wineList
                }
            }
            .appTitle(tr("Wyychällerli"))
            .toolbar { toolbarContent }
            .sheet(item: $statisticsScope) { scope in
                StatisticsView(scope: scope) {
                    viewModel.showArchived = false
                    viewModel.showOnlyDrinkSoon = true
                }
            }
            .sheet(isPresented: $isShowingFilters) {
                CellarFilterSheet(viewModel: viewModel, countries: viewModel.countryOptions(in: wines),
                                  pairings: viewModel.pairingOptions(in: wines))
            }
            // Der Tipp zu den Wegen hinter dem Knopf der Leiste kommt erst mit dem ersten Wein.
            .task(id: wines.isEmpty) { ScanOptionsTip.hasWines = !wines.isEmpty }
            .task {
                for await shouldDisplay in consumeTip.shouldDisplayUpdates {
                    showsConsumeTip = shouldDisplay
                }
            }
            // Katalogliste für den Filter „Passt zu“: Weine ohne eigene Empfehlung nehmen die des Katalogs.
            .onChange(of: catalog.directoryVersion, initial: true) { viewModel.catalogDirectory = catalog.directory }
            // Fest unter dem Titel, wo man sie im Keller sucht – sonst setzt iOS die Suche
            // in die Tableiste.
            .searchable(
                text: $viewModel.searchText,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: "Name, Rebsorte, Region, Jahrgang"
            )
            .sheet(item: $viewModel.addMode) { mode in
                WineFormView(mode: .add, startWithScanner: mode == .scan)
            }
            .sheet(item: $viewModel.wineToEdit) { wine in
                WineFormView(mode: .edit(wine))
            }
            .confirmationDialog(
                "Letzte Flasche getrunken",
                isPresented: Binding(
                    get: { viewModel.justEmptiedWine != nil },
                    set: { if !$0 { viewModel.justEmptiedWine = nil } }
                ),
                titleVisibility: .visible,
                presenting: viewModel.justEmptiedWine
            ) { wine in
                // Der natürliche Moment zum Bewerten: Die Flasche ist gerade ausgetrunken.
                Button("Bewerten") { wineToRate = wine }
                Button("Archivieren") { viewModel.archive(wine) }
                Button("Löschen", role: .destructive) { wineToDelete = wine }
                Button("Im Keller behalten", role: .cancel) { }
            } message: { wine in
                Text("„\(wine.nameWithVintage)“ ist jetzt leer. Was soll damit passieren?")
            }
            .sheet(item: $wineToRate) { wine in
                RatingSheet(wine: wine)
            }
            .sheet(item: $viewModel.wineToTakeFromRack) { wine in
                WineRackSheet(wine: wine, mode: .take)
            }
            .sensoryFeedback(.decrease, trigger: viewModel.consumeCount)
    }

    // MARK: Liste

    private var wineList: some View {
        let visible = viewModel.filtered(wines)
        let groups = viewModel.grouped(visible)

        return List {
            Section {
                summaryHeader
                    // Ohne seitlichen Rand, damit die Filterknöpfe bis an den
                    // Bildschirmrand laufen – dann sieht man, dass sie scrollen.
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                // Erst wenn es etwas abzubuchen gibt; im leeren Keller wäre er nur Rauschen.
                // Kompakt und einer aufs Mal: Zwei grosse Karten liessen beim Start nur
                // einen einzigen Wein auf dem Bildschirm übrig.
                if !groups.isEmpty {
                    Group {
                        if showsConsumeTip {
                            TipView(consumeTip)
                        } else {
                            // Der zweite Tipp: die Wege hinter dem Knopf der Leiste.
                            TipView(scanOptionsTip)
                        }
                    }
                    .tipViewStyle(CompactTipStyle())
                    .listRowInsets(EdgeInsets(top: 0, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }
            }

            // Preisalarm: nur wenn ein beobachteter Wein gerade günstiger ist, nicht beim Suchen
            // und nicht im Archiv. Die Zahlen stammen aus der letzten Prüfung, die Liste fragt
            // nie selbst ab.
            if isPriceAlarmEnabled, viewModel.searchText.isEmpty, !viewModel.showArchived, !priceWatches.isEmpty {
                let offers = PriceOfferStore.shared.offers(for: Array(priceWatches))
                if !offers.isEmpty {
                    Section {
                        PriceOffersHint(offers: offers) {
                            statisticsScope = .priceAlarm
                        }
                    }
                }
            }

            if groups.isEmpty {
                Group {
                    if !viewModel.searchText.isEmpty {
                        ContentUnavailableView.search(text: viewModel.searchText)
                    } else if viewModel.showArchived {
                        EmptyState(title: "Archiv ist leer", symbol: "archivebox",
                                   message: "Archivierte Weine erscheinen hier.", fillsScreen: false)
                    } else {
                        EmptyState(title: "Nichts in dieser Ansicht", symbol: "wineglass",
                                   message: "Ändere den Filter oder lege einen neuen Wein an.", fillsScreen: false)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }

            ForEach(groups, id: \.type) { group in
                Section {
                    ForEach(group.wines) { wine in
                        NavigationLink(value: wine) {
                            WineRowView(wine: wine)
                        }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                wineToDelete = wine
                            } label: {
                                Label("Löschen", systemImage: "trash")
                            }
                            if wine.isArchived {
                                Button {
                                    viewModel.unarchive(wine)
                                } label: {
                                    Label("Zurück in den Keller", systemImage: "tray.and.arrow.up")
                                }
                                .tint(Brand.success)
                            } else {
                                Button {
                                    viewModel.archive(wine)
                                } label: {
                                    Label("Archivieren", systemImage: "archivebox")
                                }
                                .tint(Brand.warning)
                            }
                            Button {
                                viewModel.wineToEdit = wine
                            } label: {
                                Label("Bearbeiten", systemImage: "pencil")
                            }
                            .tint(Brand.burgundy)
                        }
                        // Nach rechts wischen bucht eine Flasche ab – der häufigste Handgriff,
                        // deshalb der ganze Wisch und das Grün der Hauptaktion.
                        .swipeActions(edge: .leading, allowsFullSwipe: true) {
                            if !wine.isArchived && !wine.isOutOfStock {
                                Button {
                                    consumeTip.invalidate(reason: .actionPerformed)
                                    viewModel.consume(wine)
                                } label: {
                                    Label("Trinken", systemImage: "wineglass")
                                }
                                .tint(Brand.action)
                                .accessibilityLabel("Eine Flasche \(wine.name) trinken")
                            }
                        }
                    }
                } header: {
                    // Fette Überschrift in Textfarbe, nur das Symbol trägt die Weinart;
                    // rechts, was in der Gruppe liegt.
                    HStack(alignment: .firstTextBaseline) {
                        Label {
                            Text(group.type.displayName)
                                .foregroundStyle(.primary)
                        } icon: {
                            Image(systemName: group.type.symbolName)
                                .foregroundStyle(group.type.color)
                        }
                        .font(.title3.weight(.bold))
                        Spacer(minLength: 8)
                        if !viewModel.showArchived {
                            Text(viewModel.summary(for: group.wines))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                    .textCase(nil)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationDestination(for: Wine.self) { wine in
            WineDetailView(wine: wine)
        }
    }

    private var summaryHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(viewModel.showArchived ? tr("Archiv") : viewModel.summary(for: wines))
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            typeFilterChips
        }
    }

    /// Eine Reihe: vorne der Filter-Chip und was davon eingeschaltet ist, dahinter die
    /// Weinarten. Der Filter steht vorne, nicht hinten – hinten läge er bei sechs Weinarten
    /// ausserhalb des Bildschirms. Aktive Filter stehen als eigene Chips da, damit man
    /// jederzeit sieht, warum die Liste kürzer ist.
    private var typeFilterChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                FilterButtonChip(count: viewModel.activeFilterCount) {
                    isShowingFilters = true
                }
                if viewModel.showOnlyDrinkSoon {
                    RemovableChip(title: tr("Bald trinken")) { viewModel.showOnlyDrinkSoon = false }
                }
                if let strength = viewModel.strengthFilter {
                    RemovableChip(title: strength.title) { viewModel.strengthFilter = nil }
                }
                if let key = viewModel.countryFilter {
                    RemovableChip(title: viewModel.countryOptions(in: wines).first { $0.key == key }?.label ?? key) {
                        viewModel.countryFilter = nil
                    }
                }
                if let pairing = viewModel.pairingFilter {
                    RemovableChip(title: tr("Passt zu") + ": " + pairing.title) { viewModel.pairingFilter = nil }
                }
                if viewModel.showArchived {
                    RemovableChip(title: tr("Archiv")) { viewModel.showArchived = false }
                }
                PillChip(title: tr("Alle"), isSelected: viewModel.typeFilter == nil) {
                    viewModel.typeFilter = nil
                }
                ForEach(WineType.allCases) { type in
                    PillChip(
                        title: type.displayName,
                        symbol: type.symbolName,
                        symbolColor: type.color,
                        isSelected: viewModel.typeFilter == type
                    ) {
                        viewModel.typeFilter = (viewModel.typeFilter == type) ? nil : type
                    }
                }
            }
        }
        // Der Rand gehört in die Scroll-Fläche: Der erste Knopf steht bündig, der
        // letzte schiebt sich sichtbar unter den Bildschirmrand, statt abgeschnitten
        // dort zu kleben.
        .contentMargins(.horizontal, 16, for: .scrollContent)
    }

    // MARK: Leerer Keller

    private var emptyCellar: some View {
        EmptyState(title: "Der Keller ist leer", symbol: "wineglass",
                   message: "Lege deine erste Flasche an, damit der Wein-Berater etwas empfehlen kann.") {
            Button {
                viewModel.addMode = .scan
            } label: {
                Label("Etikett scannen", systemImage: "text.viewfinder")
            }
            .buttonStyle(.brandFilled)

            Button {
                viewModel.addMode = .manual
            } label: {
                Label("Manuell eingeben", systemImage: "plus")
            }
            .buttonStyle(.brandOutline)
        }
    }

    // MARK: Toolbar

    /// Statistik links, Zahnrad rechts. Filter liegen in der Chip-Reihe, Neuzugänge kommen über den
    /// Knopf „Wein hinzufügen“ der Leiste, Regal und Bewertungen sind Reiter, die Party liegt im Berater.
    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        // Links, dem Zahnrad gegenüber: der eigene Keller und der Katalog in Zahlen.
        ToolbarItem(placement: .topBarLeading) {
            Button {
                statisticsScope = .cellar
            } label: {
                Image(systemName: "chart.bar.xaxis")
            }
            .accessibilityLabel("Statistik")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                openSettings()
            } label: {
                Image(systemName: "gearshape")
            }
            .accessibilityLabel("Einstellungen")
        }
    }
}

#Preview("Mit Weinen") {
    CellarView()
        .environment(\.managedObjectContext, PreviewData.context)
        .environment(PartySession())
}

#Preview("Leer") {
    CellarView()
        .environment(\.managedObjectContext, PreviewData.emptyContext)
        .environment(PartySession())
}
