import CoreData
import SwiftUI

/// Zeile „Preisalarm“ in den Einstellungen, unter „Gemeinsamer Katalog“.
struct PriceAlarmSettingsSection: View {

    @AppStorage(PriceAlarm.enabledKey) private var isEnabled = true
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var watches: FetchedResults<PriceWatch>

    var body: some View {
        Section {
            NavigationLink {
                PriceAlarmView()
            } label: {
                LabeledContent {
                    Text(verbatim: status)
                } label: {
                    Label("Preisalarm", systemImage: "bell")
                }
            }
        } footer: {
            Text("Preise der Händler auf den Detailseiten und Weine, deren Preis du beobachtest.")
        }
    }

    private var status: String {
        guard isEnabled else { return tr("Aus") }
        return watches.isEmpty ? tr("Ein") : tr("\(watches.count) Weine")
    }
}

/// Rubrik „Preisalarm“ (Docs/Preisalarm.md 3.3): Hauptschalter, beobachtete Weine aus Keller
/// und Katalog, „Wein hinzufügen“ und „Meine Händler“. Die Knöpfe auf den Detailseiten sind
/// nur Abkürzungen hierher.
struct PriceAlarmView: View {

    @AppStorage(PriceAlarm.enabledKey) private var isEnabled = true
    @AppStorage(PriceAlarm.myRetailersKey) private var myRetailers = ""
    @AppStorage(PriceAlarm.notifyFromKey) private var notifyFrom = PriceAlarm.defaultNotifyFrom

    @Environment(\.managedObjectContext) private var context
    @Environment(CatalogCenter.self) private var catalog
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var watches: FetchedResults<PriceWatch>
    /// Alle Kellerweine, auch im Archiv: Sie entscheiden über „Aus meinem Keller“.
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var wines: FetchedResults<Wine>

    /// Preise je Gruppenschlüssel, über alle Jahrgänge.
    @State private var prices: [String: [CatalogPrice]] = [:]
    @State private var editing: PriceWatch?
    @State private var addsWine = false

    var body: some View {
        Form {
            Section {
                Toggle("Preisalarm", isOn: $isEnabled)
            } footer: {
                if isEnabled {
                    Text("Zeigt auf den Detailseiten die Preise der Händler und merkt sich, welche Weine du beobachtest.")
                } else {
                    Text("Aus: keine Preise auf den Detailseiten, keine Abfragen, keine Mitteilungen. Die beobachteten Weine bleiben gespeichert.")
                }
            }

            if isEnabled {
                Section {
                    NavigationLink {
                        PriceOffersView()
                    } label: {
                        LabeledContent {
                            let count = PriceOfferStore.shared.offers(for: Array(watches)).count
                            if count > 0 { Text(verbatim: String(count)) }
                        } label: {
                            Label("Angebote", systemImage: "tag")
                        }
                    }
                }

                Section {
                    DatePicker("Mitteilungen ab", selection: notifyFromTime, displayedComponents: .hourAndMinute)
                } footer: {
                    Text("Geprüft wird auch nachts, gemeldet erst ab dieser Zeit.")
                }

                let cellarWines = Array(wines)
                let fromCellar = watches.filter { $0.isInCellar(cellarWines) }
                let fromCatalog = watches.filter { !$0.isInCellar(cellarWines) }

                if !fromCellar.isEmpty {
                    Section("Aus meinem Keller") { rows(fromCellar) }
                }
                if !fromCatalog.isEmpty {
                    Section("Aus dem Katalog") { rows(fromCatalog) }
                }

                Section {
                    Button {
                        addsWine = true
                    } label: {
                        Label("Wein hinzufügen", systemImage: "plus")
                    }
                } footer: {
                    if watches.isEmpty {
                        Text("Noch kein Wein beobachtet. Auf jeder Detailseite mit Preisen steht unter „Preise“ der Knopf „Preis beobachten“.")
                    }
                }

                Section {
                    NavigationLink {
                        RetailerSelectionView(title: tr("Meine Händler"), selection: myRetailerSelection)
                    } label: {
                        LabeledContent("Meine Händler") {
                            Text(verbatim: Retailer.summary(myRetailers))
                        }
                    }
                } footer: {
                    Text("Wo du einkaufst. Gilt als Vorgabe für neue Beobachtungen.")
                }
            }
        }
        .navigationTitle("Preisalarm")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: watchedGroups) { await loadPrices() }
        .sheet(item: $editing) { watch in
            PriceWatchSheet(target: watch.target)
        }
        .sheet(isPresented: $addsWine) {
            PriceWatchAddSheet()
        }
    }

    private func rows(_ list: [PriceWatch]) -> some View {
        ForEach(list) { watch in
            Button {
                editing = watch
            } label: {
                PriceWatchRow(watch: watch, prices: watch.relevant(prices[watch.wineGroup] ?? []),
                              isLoaded: prices[watch.wineGroup] != nil)
            }
            .foregroundStyle(.primary)
            .swipeActions {
                Button("Entfernen", role: .destructive) {
                    PriceWatch.remove(watch, in: context)
                }
            }
        }
    }

    /// „Mitteilungen ab“ als Uhrzeit; gespeichert in Minuten nach Mitternacht.
    private var notifyFromTime: Binding<Date> {
        Binding(
            get: {
                Calendar.current.date(byAdding: .minute, value: notifyFrom, to: Calendar.current.startOfDay(for: .now)) ?? .now
            },
            set: { date in
                let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                notifyFrom = (parts.hour ?? 8) * 60 + (parts.minute ?? 0)
            }
        )
    }

    private var myRetailerSelection: Binding<[String]> {
        Binding(
            get: { Retailer.decode(myRetailers) },
            set: { myRetailers = Retailer.encode($0) }
        )
    }

    private var watchedGroups: String {
        watches.map(\.wineGroup).joined(separator: ",") + "|\(isEnabled)"
    }

    /// Je Wein eine Abfrage; es sind wenige.
    private func loadPrices() async {
        guard isEnabled else { return }
        var loaded: [String: [CatalogPrice]] = [:]
        for watch in watches where loaded[watch.wineGroup] == nil {
            loaded[watch.wineGroup] = await catalog.prices(for: watch.target.catalogEntry)
            guard !Task.isCancelled else { return }
        }
        prices = loaded
    }
}

/// Zeile eines beobachteten Weins: Name, Jahrgang und Händler links, günstigster Preis rechts.
private struct PriceWatchRow: View {

    @ObservedObject var watch: PriceWatch
    let prices: [CatalogPrice]
    let isLoaded: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: watch.title)
                    .lineLimit(2)
                Text(verbatim: details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            trailing
        }
        .accessibilityElement(children: .combine)
    }

    /// „Les Perlines · jeder Jahrgang · Migros, Denner“
    private var details: String {
        var parts: [String] = []
        if !watch.producer.isEmpty { parts.append(watch.producer) }
        parts.append(watch.vintageText)
        if !watch.retailers.isEmpty { parts.append(Retailer.summary(watch.retailers)) }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var trailing: some View {
        if watch.isExpired() {
            Text("abgelaufen")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else if !isLoaded {
            EmptyView()
        } else if prices.isEmpty {
            Text("kein Preis")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        } else {
            let promo = CatalogPriceList.lowestIsPromo(prices)
            HStack(spacing: 6) {
                if promo {
                    Text("Aktion")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(Brand.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Brand.accent.opacity(0.12),
                                    in: RoundedRectangle(cornerRadius: Brand.Radius.small, style: .continuous))
                }
                Text(verbatim: CatalogPriceCard.summary(prices))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(promo ? Brand.accent : .secondary)
            }
        }
    }
}

/// „Wein hinzufügen“: aus dem eigenen Keller oder aus dem ganzen Katalog. Die Wahl führt
/// ins Blatt „Preis beobachten“; „Beobachten“ schliesst die ganze Auswahl.
struct PriceWatchAddSheet: View {

    enum Source: Hashable { case cellar, catalog }

    @Environment(\.dismiss) private var dismiss
    @Environment(CatalogCenter.self) private var catalog
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var wines: FetchedResults<Wine>
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var watches: FetchedResults<PriceWatch>

    @State private var source: Source = .cellar
    @State private var query = ""
    @State private var search = CatalogSearch(entries: [])

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Quelle", selection: $source) {
                        Text("Mein Keller").tag(Source.cellar)
                        Text("Katalog").tag(Source.catalog)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                switch source {
                case .cellar: cellarRows
                case .catalog: catalogRows
                }
            }
            .navigationTitle("Wein hinzufügen")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
            }
            .navigationDestination(for: PriceWatchTarget.self) { target in
                PriceWatchEditor(target: target) { dismiss() }
            }
            .task {
                await catalog.refreshDirectory()
                search = CatalogSearch(entries: catalog.directory.entries)
            }
        }
        .presentationDragIndicator(.visible)
    }

    // MARK: Keller

    @ViewBuilder
    private var cellarRows: some View {
        if wines.isEmpty {
            Text("Im Keller liegt noch kein Wein.")
                .foregroundStyle(.secondary)
        } else {
            Section {
                ForEach(wines) { wine in
                    if let entry = entry(for: wine) {
                        let target = PriceWatchTarget(entry: entry, wine: wine)
                        NavigationLink(value: target) {
                            row(title: wine.name, detail: cellarDetail(wine), watched: isWatched(target))
                        }
                    } else {
                        row(title: wine.name, detail: tr("nicht im Katalog, daher keine Preise"), watched: false)
                            .foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Text("Preise gibt es nur für Weine im gemeinsamen Katalog.")
            }
        }
    }

    /// Wie die Detailseite: zuerst über den Strichcode, sonst über Produzent, Name und Jahrgang.
    /// Hier nur aus der Liste auf dem Gerät, damit die Auswahl sofort steht.
    private func entry(for wine: Wine) -> CatalogWine? {
        let entries = catalog.directory.entries
        if !wine.barcode.isEmpty, let hit = CatalogMatcher.entries(withBarcode: wine.barcode, in: entries).first {
            return hit
        }
        return catalog.directory.entry(producer: wine.producer, name: wine.name, vintage: Int(wine.vintage))
    }

    private func cellarDetail(_ wine: Wine) -> String {
        var parts: [String] = []
        if wine.vintage > 0 { parts.append(String(wine.vintage)) }
        if !wine.producer.isEmpty { parts.append(wine.producer) }
        if wine.isArchived { parts.append(tr("Archiv")) }
        return parts.joined(separator: " · ")
    }

    // MARK: Katalog

    @ViewBuilder
    private var catalogRows: some View {
        Section {
            TextField("Name, Produzent, Rebsorte, Region", text: $query)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
        }
        let hits = search.search(query).hits.prefix(60)
        if !hits.isEmpty {
            Section {
                ForEach(hits) { hit in
                    let target = PriceWatchTarget(entry: hit.entry)
                    NavigationLink(value: target) {
                        row(title: hit.entry.name, detail: catalogDetail(hit.entry), watched: isWatched(target))
                    }
                }
            }
        } else if CatalogDirectory.fold(query).trimmingCharacters(in: .whitespaces).count >= CatalogSearch.minimumQueryLength {
            Text("Kein Wein im Katalog gefunden.")
                .foregroundStyle(.secondary)
        }
    }

    private func catalogDetail(_ entry: CatalogWine) -> String {
        var parts: [String] = []
        if entry.vintage > 0 { parts.append(String(entry.vintage)) }
        if !entry.producer.isEmpty { parts.append(entry.producer) }
        if !entry.region.isEmpty { parts.append(entry.region) }
        return parts.joined(separator: " · ")
    }

    // MARK: Zeile

    private func isWatched(_ target: PriceWatchTarget) -> Bool {
        watches.contains { $0.wineGroup == target.wineGroup }
    }

    private func row(title: String, detail: String, watched: Bool) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: title)
                if !detail.isEmpty {
                    Text(verbatim: detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 8)
            if watched {
                Image(systemName: "bell.badge.fill")
                    .foregroundStyle(Brand.accent)
                    .accessibilityLabel(Text("Wird beobachtet"))
            }
        }
    }
}
