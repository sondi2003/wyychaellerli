import CoreData
import SwiftUI

/// Tab „Preisalarm“ der Statistik (Docs/Preisalarm.md, 5): alle beobachteten Weine.
///
/// Oben „Jetzt günstiger“ mit einer Zeile je Händler in Aktion (entschieden 11.12.2026), darunter
/// die übrigen beobachteten Weine mit ihrem günstigsten Preis. Ersetzt seit 11.12.2026 die
/// frühere Seite „Angebote“. Ein Tipp auf die Zeile öffnet die Detailseite mit aufgeklappter
/// Karte „Preise“, der Knopf rechts den Wein im Onlineshop des Händlers.
struct PriceAlarmStatisticsView: View {

    /// Der Umschalter aus `StatisticsView`, oben im Blatt.
    var header: AnyView? = nil

    @AppStorage(PriceAlarm.enabledKey) private var isEnabled = true
    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(CatalogCenter.self) private var catalog
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var watches: FetchedResults<PriceWatch>
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var wines: FetchedResults<Wine>

    @State private var opened: PriceAlarmTarget?
    @State private var isLoading = true

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if let header { header }
                content
            }
            .background(Color(.systemGroupedBackground))
            .appTitle(tr("Statistik"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .task {
            await PriceAlarmChecker.refreshOffers(in: context)
            isLoading = false
        }
        .sheet(item: $opened) { target in
            PriceAlarmWineSheet(target: target)
        }
    }

    @ViewBuilder
    private var content: some View {
        if !isEnabled {
            EmptyState(title: "Preisalarm ist aus", symbol: "bell.slash",
                       message: "Einschalten unter Einstellungen, Preisalarm. Dann stehen hier die Weine, deren Preis du beobachtest.")
        } else if watches.isEmpty {
            EmptyState(title: "Noch kein Wein beobachtet", symbol: "bell",
                       message: "Auf jeder Detailseite mit Preisen steht unter „Preise“ der Knopf „Preis beobachten“.")
        } else {
            let store = PriceOfferStore.shared
            let now = Date.now
            let offers = store.offers(for: Array(watches), now: now)
            let offered = Set(offers.map(\.group))
            let others = watches.filter { !offered.contains($0.wineGroup) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    keyFigures(offers: offers)
                    if !offers.isEmpty {
                        card(title: "Jetzt günstiger") {
                            ForEach(Array(offers.enumerated()), id: \.element.id) { index, offer in
                                if index > 0 { Divider().padding(.leading, 46) }
                                PriceOfferRow(offer: offer, detail: detail(of: offer), type: type(group: offer.group, key: offer.price.wineKey)) {
                                    open(offer.group)
                                }
                            }
                        }
                    } else if isLoading, store.updatedAt == nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 24)
                    }
                    if !others.isEmpty {
                        card(title: offers.isEmpty ? "Beobachtete Weine" : "Übrige beobachtete Weine") {
                            ForEach(Array(others.enumerated()), id: \.element.objectID) { index, watch in
                                if index > 0 { Divider().padding(.leading, 46) }
                                let price = PriceOffers.cheapest(for: watch, prices: store.prices, now: now)
                                WatchedWineRow(watch: watch, price: price, detail: detail(of: watch, price: price),
                                               type: type(group: watch.wineGroup, key: watch.wineKey)) {
                                    open(watch.wineGroup)
                                }
                            }
                        }
                    }
                    footer(offers: offers)
                }
                .padding([.horizontal, .bottom])
                .padding(.top, 4)
            }
            .refreshable { await PriceAlarmChecker.refreshOffers(in: context, force: true) }
        }
    }

    // MARK: Kennzahlen

    private func keyFigures(offers: [PriceOffer]) -> some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 10), count: 3)
        return LazyVGrid(columns: columns, spacing: 10) {
            figure(String(watches.count), "beobachtet")
            figure(String(PriceOffers.wineCount(offers)), "günstiger")
            figure(String(offers.count), "Angebote")
        }
    }

    private func figure(_ value: String, _ label: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: value)
                .font(.system(.title, design: .rounded).weight(.bold).monospacedDigit())
            Text(label)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: Brand.Radius.medium, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Karten

    private func card<Content: View>(title: LocalizedStringKey, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            VStack(alignment: .leading, spacing: 10) { content() }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground),
                    in: RoundedRectangle(cornerRadius: Brand.Radius.large, style: .continuous))
    }

    @ViewBuilder
    private func footer(offers: [PriceOffer]) -> some View {
        let shown = offers.map(\.price) + watches.compactMap {
            PriceOffers.cheapest(for: $0, prices: PriceOfferStore.shared.prices, now: .now)
        }
        Group {
            if let fetched = CatalogPriceList.lastFetched(shown) {
                Text(verbatim: tr("Laut Onlineshops, Stand \(CatalogPriceCard.stand(fetched)). Im Laden kann der Preis abweichen."))
            } else {
                Text("Laut Onlineshops. Im Laden kann der Preis abweichen.")
            }
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 4)
    }

    // MARK: Hilfen

    private func open(_ group: String) {
        opened = PriceAlarmTarget.resolve(group: group, in: context, directory: catalog.directory)
    }

    /// „2022 · Denner · 1 l · Katalog“: Jahrgang, Händler, andere Grösse, und ob der Wein nur
    /// im Katalog beobachtet wird.
    private func detail(of offer: PriceOffer) -> String {
        var parts: [String] = []
        if let vintage = catalog.directory.entry(id: offer.price.wineKey)?.vintage, vintage > 0 {
            parts.append(String(vintage))
        }
        parts.append(Retailer.displayName(for: offer.price.retailer))
        if offer.price.hasOtherSize { parts.append(CatalogPrice.sizeText(offer.price.sizeMl)) }
        if let watch = watches.first(where: { $0.wineGroup == offer.group }), !watch.isInCellar(Array(wines)) {
            parts.append(tr("Katalog"))
        }
        return parts.joined(separator: " · ")
    }

    /// „2022 · Denner“ oder „2025 · zurzeit kein Händler“.
    private func detail(of watch: PriceWatch, price: CatalogPrice?) -> String {
        var parts: [String] = []
        if !watch.anyVintage, watch.vintage > 0 { parts.append(String(watch.vintage)) }
        if let price {
            parts.append(Retailer.displayName(for: price.retailer))
            if price.hasOtherSize { parts.append(CatalogPrice.sizeText(price.sizeMl)) }
        } else {
            parts.append(tr("zurzeit kein Händler"))
        }
        if !watch.isInCellar(Array(wines)) { parts.append(tr("Katalog")) }
        return parts.joined(separator: " · ")
    }

    private func type(group: String, key: String) -> WineType? {
        if let wine = wines.first(where: { CatalogKey.group(producer: $0.producer, name: $0.name) == group }) {
            return wine.type
        }
        return catalog.directory.entry(id: key)?.wineType
    }
}

// MARK: - Zeilen

/// Knopf rechts in einer Zeile: öffnet den Wein im Onlineshop des Händlers. Fehlt die Adresse,
/// bleibt der Platz leer, damit die Preise untereinander stehen.
private struct ShopButton: View {

    let price: CatalogPrice?

    @Environment(\.openURL) private var openURL

    var body: some View {
        if let price, let url = URL(string: price.productURL), url.scheme?.hasPrefix("http") == true {
            Button {
                openURL(url)
            } label: {
                Image(systemName: "arrow.up.right.square")
                    .font(.title3)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .tint(Brand.accent)
            .accessibilityLabel(tr("Bei \(Retailer.displayName(for: price.retailer)) öffnen"))
        } else {
            Color.clear.frame(width: 30, height: 30)
        }
    }
}

/// Zeile eines Angebots: Weinart, Name, Jahrgang und Händler, Kennzeichen; rechts der Preis in
/// der Akzentfarbe, darunter der Vergleichspreis durchgestrichen, ganz rechts der Shop-Knopf.
private struct PriceOfferRow: View {

    let offer: PriceOffer
    let detail: String
    let type: WineType?
    let onOpen: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 12) {
                    OfferTypeIcon(type: type)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: offer.name)
                            .lineLimit(2)
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        Text(verbatim: badge)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Brand.accent)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Brand.accent.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: Brand.Radius.small, style: .continuous))
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(verbatim: CatalogPrice.formatted(offer.shownPrice))
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                            .foregroundStyle(Brand.accent)
                        if let compare = offer.comparePrice {
                            Text(verbatim: CatalogPrice.formatted(compare))
                                .font(.caption)
                                .monospacedDigit()
                                .strikethrough()
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            ShopButton(price: offer.price)
        }
    }

    /// „Aktion −25 % bis Di., 15.12.“, „15 % unter üblich“ oder „Unter 20.00“.
    private var badge: String {
        switch offer.kind {
        case .promo:
            return offer.price.promoText
        case .cheaper:
            return tr("\(offer.savingText?.replacingOccurrences(of: "−", with: "") ?? "15 %") unter üblich")
        case .below(let limit):
            return tr("Unter \(CatalogPrice.formatted(limit))")
        case .available:
            return tr("Wieder erhältlich")
        }
    }
}

/// Zeile eines beobachteten Weins ohne Angebot: rechts „ab“ und der günstigste Preis.
private struct WatchedWineRow: View {

    @ObservedObject var watch: PriceWatch
    let price: CatalogPrice?
    let detail: String
    let type: WineType?
    let onOpen: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Button(action: onOpen) {
                HStack(alignment: .top, spacing: 12) {
                    OfferTypeIcon(type: type)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: watch.name)
                            .lineLimit(2)
                        Text(verbatim: detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    if let price {
                        Text(verbatim: tr("ab \(CatalogPrice.formatted(price.price))"))
                            .font(.body.weight(.semibold))
                            .monospacedDigit()
                    } else {
                        Text(verbatim: "–").foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            ShopButton(price: price)
        }
    }
}

/// Weinart wie in der Kellerliste (`WineTypeIcon`); ohne bekannte Weinart ein neutrales Glas.
private struct OfferTypeIcon: View {

    let type: WineType?

    var body: some View {
        if let type {
            WineTypeIcon(type: type, size: 34)
        } else {
            Image(systemName: "wineglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Brand.accent)
                .frame(width: 34, height: 34)
                .background(Brand.accent.opacity(0.15), in: Circle())
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Hinweis in der Kellerliste

/// Hinweiszeile oben in der Kellerliste: nur wenn ein beobachteter Wein gerade günstiger ist.
/// Ein Tipp öffnet die Statistik im Tab „Preisalarm“.
struct PriceOffersHint: View {

    let offers: [PriceOffer]
    let onOpen: () -> Void

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                Image(systemName: "tag")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Brand.accent)
                    .frame(width: 34, height: 34)
                    .background(Brand.accent.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tr("\(PriceOffers.wineCount(offers)) beobachtete Weine sind gerade günstiger"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(verbatim: summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// „Humagne Rouge −24 % · Dôle −15 %“: je Wein das beste Angebot, ohne Vergleichspreis nur
    /// der Name.
    private var summary: String {
        var seen = Set<String>()
        return offers.filter { seen.insert($0.group).inserted }.prefix(3).map { offer in
            [offer.name, offer.savingText].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: " · ")
    }
}
