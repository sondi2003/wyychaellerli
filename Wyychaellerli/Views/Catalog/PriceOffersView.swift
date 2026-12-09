import CoreData
import SwiftUI

/// Seite „Angebote“ (Docs/Preisalarm.md, 5): beobachtete Weine, die gerade günstiger sind,
/// grösste Ersparnis oben. Ein Tipp öffnet die Detailseite mit aufgeklappter Karte „Preise“,
/// wie ein Tipp auf die Mitteilung.
struct PriceOffersView: View {

    @Environment(\.managedObjectContext) private var context
    @Environment(CatalogCenter.self) private var catalog
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var watches: FetchedResults<PriceWatch>
    @FetchRequest(sortDescriptors: [NSSortDescriptor(key: "name", ascending: true)])
    private var wines: FetchedResults<Wine>

    @State private var opened: PriceAlarmTarget?
    @State private var isLoading = true

    var body: some View {
        let store = PriceOfferStore.shared
        let offers = store.offers(for: Array(watches))
        List {
            if offers.isEmpty {
                Group {
                    if isLoading, store.updatedAt == nil {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    } else {
                        EmptyState(title: "Zurzeit kein Angebot", symbol: "tag",
                                   message: "Sobald ein beobachteter Wein in Aktion oder deutlich günstiger ist, steht er hier.",
                                   fillsScreen: false)
                    }
                }
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            } else {
                Section {
                    ForEach(offers) { offer in
                        Button {
                            open(offer)
                        } label: {
                            PriceOfferRow(offer: offer, detail: detail(of: offer), type: type(of: offer))
                        }
                        .foregroundStyle(.primary)
                    }
                } header: {
                    Text("Beobachtete Weine, die gerade günstiger sind.")
                        .textCase(nil)
                } footer: {
                    if let fetched = CatalogPriceList.lastFetched(offers.map(\.price)) {
                        Text(verbatim: tr("Laut Onlineshops, Stand \(CatalogPriceCard.stand(fetched)). Im Laden kann der Preis abweichen."))
                    } else {
                        Text("Laut Onlineshops. Im Laden kann der Preis abweichen.")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .appTitle(tr("Angebote"))
        .task {
            await PriceAlarmChecker.refreshOffers(in: context)
            isLoading = false
        }
        .refreshable { await PriceAlarmChecker.refreshOffers(in: context, force: true) }
        .sheet(item: $opened) { target in
            PriceAlarmWineSheet(target: target)
        }
    }

    private func open(_ offer: PriceOffer) {
        opened = PriceAlarmTarget.resolve(group: offer.group, in: context, directory: catalog.directory)
    }

    /// „2022 · Denner · 1 l · Katalog“: Jahrgang des Angebots, Händler, andere Grösse, und ob der
    /// Wein nur im Katalog beobachtet wird.
    private func detail(of offer: PriceOffer) -> String {
        var parts: [String] = []
        if let vintage = catalog.directory.entry(id: offer.price.wineKey)?.vintage, vintage > 0 {
            parts.append(String(vintage))
        }
        parts.append(Retailer.displayName(for: offer.price.retailer))
        if offer.price.hasOtherSize { parts.append(CatalogPrice.sizeText(offer.price.sizeMl)) }
        let cellar = Array(wines)
        if let watch = watches.first(where: { $0.wineGroup == offer.group }), !watch.isInCellar(cellar) {
            parts.append(tr("Katalog"))
        }
        return parts.joined(separator: " · ")
    }

    private func type(of offer: PriceOffer) -> WineType? {
        if let wine = wines.first(where: { CatalogKey.group(producer: $0.producer, name: $0.name) == offer.group }) {
            return wine.type
        }
        return catalog.directory.entry(id: offer.price.wineKey)?.wineType
    }
}

/// Zeile eines Angebots: Weinart, Name, Jahrgang und Händler, Kennzeichen; rechts der Preis in
/// der Akzentfarbe, darunter der Vergleichspreis durchgestrichen.
private struct PriceOfferRow: View {

    let offer: PriceOffer
    let detail: String
    let type: WineType?

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: type?.symbolName ?? "wineglass")
                .font(.title3)
                .foregroundStyle(type?.color ?? Brand.accent)
                .frame(width: 26)
                .padding(.top, 2)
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
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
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

/// Hinweiszeile oben in der Kellerliste: nur wenn ein beobachteter Wein gerade günstiger ist.
struct PriceOffersHint: View {

    let offers: [PriceOffer]

    var body: some View {
        NavigationLink {
            PriceOffersView()
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "tag")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(Brand.accent)
                    .frame(width: 34, height: 34)
                    .background(Brand.accent.opacity(0.12), in: Circle())
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: tr("\(offers.count) beobachtete Weine sind gerade günstiger"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(verbatim: summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
    }

    /// „Humagne Rouge −24 % · Dôle −15 %“; ohne Vergleichspreis nur der Name.
    private var summary: String {
        offers.prefix(3).map { offer in
            [offer.name, offer.savingText].compactMap { $0 }.joined(separator: " ")
        }.joined(separator: " · ")
    }
}
