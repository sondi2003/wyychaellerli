import SwiftUI

/// Karte „Preise“ auf den Detailseiten: je Händler eine Zeile, die günstigste oben.
///
/// Erscheint nur mit Preisen. Ohne Netz, ohne Katalogeintrag oder ohne Preis bleibt sie weg –
/// ein leerer Abschnitt hilft niemandem. Die Preise kommen aus dem täglichen Abruf
/// (Docs/Preisalarm.md); die App liest nur.
///
/// Geladen wird über `.loadsCatalogPrices(_:into:)` an der Seite, nicht in der Karte: Ein
/// unsichtbarer Platzhalter für die `.task` bekäme im `VStack` der Seite seinen Abstand und
/// hinterliesse eine doppelte Lücke.
struct CatalogPriceCard: View {

    /// Woher der Katalogeintrag kommt: direkt (Katalogseite) oder über den Abgleich eines
    /// Kellerweins.
    enum Source {
        case entry(CatalogWine)
        case cellar(Wine)

        var taskID: String {
            switch self {
            case .entry(let entry): return entry.id
            case .cellar(let wine): return wine.objectID.uriRepresentation().absoluteString
            }
        }
    }

    /// Was die Karte zeigt; leer, solange nichts geladen ist.
    struct Selection: Equatable {
        var prices: [CatalogPrice] = []
        var otherVintage = false
    }

    let selection: Selection

    private var prices: [CatalogPrice] { selection.prices }
    private var otherVintage: Bool { selection.otherVintage }

    /// Eingeklappt ist Standard (Richard, 8.12.2026): nur „Preise“ und „ab …“. Jede Seite
    /// öffnet eingeklappt, gemerkt wird nichts.
    @State private var isExpanded = false

    var body: some View { card }

    // MARK: Karte

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if isExpanded {
                expanded
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    /// Die ganze Kopfzeile klappt auf und zu.
    private var header: some View {
        Button {
            withAnimation(.snappy) { isExpanded.toggle() }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Label("Preise", systemImage: "tag")
                    .font(.headline)
                    .foregroundStyle(.primary)
                Spacer()
                Text(verbatim: Self.summary(prices))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(CatalogPriceList.lowestIsPromo(prices) ? Brand.accent : .primary)
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isExpanded ? Text("Blendet die Händler aus.") : Text("Zeigt alle Händler."))
    }

    private var expanded: some View {
        VStack(alignment: .leading, spacing: 10) {
            if otherVintage {
                Text("Für diesen Jahrgang gibt es keinen Preis. Gezeigt sind andere Jahrgänge desselben Weins.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            VStack(spacing: 0) {
                ForEach(prices) { price in
                    Divider()
                    PriceRow(price: price)
                }
            }
            Group {
                if let fetched = CatalogPriceList.lastFetched(prices) {
                    Text(verbatim: tr("Laut Onlineshops, Stand \(Self.stand(fetched)). Im Laden kann der Preis abweichen."))
                } else {
                    Text("Laut Onlineshops. Im Laden kann der Preis abweichen.")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    /// „ab 12.95“; ist nichts mehr erhältlich, „nicht mehr erhältlich“.
    static func summary(_ prices: [CatalogPrice]) -> String {
        guard let lowest = CatalogPriceList.lowestBottlePrice(prices) else { return tr("nicht mehr erhältlich") }
        return tr("ab \(CatalogPrice.formatted(lowest))")
    }

    /// „heute 05:30“, „gestern 05:30“, sonst das Datum.
    static func stand(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(AppLanguage.current.locale))
        if calendar.isDate(date, inSameDayAs: now) { return tr("heute \(time)") }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return tr("gestern \(time)")
        }
        return date.appShortDate
    }
}

// MARK: - Laden

private struct CatalogPriceLoader: ViewModifier {

    let source: CatalogPriceCard.Source
    @Binding var selection: CatalogPriceCard.Selection

    @Environment(CatalogCenter.self) private var catalog

    func body(content: Content) -> some View {
        content.task(id: source.taskID) { await load() }
    }

    private func load() async {
        let entry: CatalogWine?
        switch source {
        case .entry(let known): entry = known
        case .cellar(let wine): entry = await catalog.lookup(wine)
        }
        guard let entry else {
            selection = .init()
            return
        }
        let all = await catalog.prices(for: entry)
        guard !Task.isCancelled else { return }
        let found = CatalogPriceList.selection(for: entry.id, in: all)
        withAnimation(.easeInOut(duration: 0.2)) {
            selection = .init(prices: found.prices, otherVintage: found.otherVintage)
        }
    }
}

extension View {
    /// Lädt die Preise zum Katalogeintrag und legt sie in `selection`. Ein neuer Jahrgang oder
    /// ein anderer Wein lädt neu.
    func loadsCatalogPrices(_ source: CatalogPriceCard.Source, into selection: Binding<CatalogPriceCard.Selection>) -> some View {
        modifier(CatalogPriceLoader(source: source, selection: selection))
    }
}

// MARK: - Zeile

private struct PriceRow: View {

    let price: CatalogPrice

    @Environment(\.openURL) private var openURL

    var body: some View {
        if let url = URL(string: price.productURL), url.scheme?.hasPrefix("http") == true {
            Button {
                openURL(url)
            } label: {
                content(linked: true)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Öffnet den Onlineshop.")
        } else {
            content(linked: false)
        }
    }

    private func content(linked: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(verbatim: Retailer.displayName(for: price.retailer))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(price.available ? .primary : .secondary)
                    if linked {
                        Image(systemName: "arrow.up.right")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
                if price.available {
                    if price.hasOtherSize {
                        Text(verbatim: tr("\(CatalogPrice.sizeText(price.sizeMl)) · \(CatalogPrice.formatted(price.standardPrice)) je 75 cl"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if price.showsMemberPrice {
                        Text(verbatim: tr("Mit Kundenkarte \(CatalogPrice.formatted(price.memberPrice))"))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if price.promoIsRunning() {
                        Text(verbatim: price.promoText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(Brand.accent)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Brand.accent.opacity(0.12),
                                        in: RoundedRectangle(cornerRadius: Brand.Radius.small, style: .continuous))
                    }
                }
            }
            Spacer(minLength: 8)
            if price.available {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(verbatim: CatalogPrice.formatted(price.price))
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(price.promoIsRunning() ? Brand.accent : .primary)
                    if price.showsRegularPrice {
                        Text(verbatim: CatalogPrice.formatted(price.regularPrice))
                            .font(.caption)
                            .strikethrough()
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .accessibilityLabel(tr("statt \(CatalogPrice.formatted(price.regularPrice))"))
                    }
                }
            } else {
                Text("nicht mehr erhältlich")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

#if DEBUG
#Preview {
    ScrollView {
        CatalogPriceCard(selection: .init(prices: CatalogPriceList.sorted(CatalogPrice.demo(wineKey: "demo"))))
            .padding()
    }
    .background(Color(.systemGroupedBackground))
}
#endif
