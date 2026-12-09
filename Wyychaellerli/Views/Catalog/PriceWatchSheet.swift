import CoreData
import SwiftUI

/// Blatt „Preis beobachten“ (Docs/Preisalarm.md 3.2): von der Karte „Preise“ aus.
struct PriceWatchSheet: View {

    let target: PriceWatchTarget

    var body: some View {
        NavigationStack {
            PriceWatchEditor(target: target)
        }
        .presentationDragIndicator(.visible)
    }
}

/// Einstellungen eines beobachteten Weins. Die Vorgaben passen schon, sodass ein Tipp auf
/// „Beobachten“ genügt: jeder Jahrgang, Aktion oder deutlich günstiger, „Meine Händler“, offen.
///
/// Steht im Blatt der Detailseite und, hineingeschoben, in „Wein hinzufügen“ der Rubrik.
/// `onFinish` schliesst dort die ganze Auswahl; ohne schliesst sich nur das Blatt.
struct PriceWatchEditor: View {

    let target: PriceWatchTarget
    var onFinish: (() -> Void)?

    @Environment(\.managedObjectContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var settings = PriceWatchSettings.defaults()
    @State private var existing: PriceWatch?
    @State private var priceText = ""
    @State private var didLoad = false

    var body: some View {
        Form {
            Section {
                VStack(spacing: 4) {
                    Text(verbatim: target.name)
                        .font(.title3.weight(.semibold))
                        .multilineTextAlignment(.center)
                    if !subtitle.isEmpty {
                        Text(verbatim: subtitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }

            if target.vintage > 0 {
                Section {
                    Picker("Jahrgang", selection: $settings.anyVintage) {
                        Text("Jeder").tag(true)
                        Text(verbatim: tr("Nur \(String(target.vintage))")).tag(false)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                } header: {
                    Text("Jahrgang")
                } footer: {
                    if settings.anyVintage {
                        Text("Die Läden führen oft nur den aktuellen Jahrgang. Die Meldung nennt dann, welcher es ist.")
                    }
                }
            }

            Section {
                Picker("Melden bei", selection: $settings.condition) {
                    ForEach(PriceWatchCondition.allCases) { condition in
                        Text(verbatim: condition.title).tag(condition)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                if settings.condition == .below {
                    HStack {
                        Text("Höchstens")
                        Spacer()
                        TextField("12.90" as String, text: $priceText)
                            .keyboardType(.decimalPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .frame(maxWidth: 110)
                        Text(verbatim: "Fr.")
                            .foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Melden bei")
            } footer: {
                switch settings.condition {
                case .promo: Text("Aktion laut Händler oder mindestens 15 Prozent unter dem üblichen Preis der letzten acht Wochen.")
                case .below: Text("Preis je Flasche zu 75 cl.")
                case .available: Text("Wenn ein Händler den Wein wieder führt, nachdem er weg war.")
                }
            }

            Section {
                NavigationLink {
                    RetailerSelectionView(title: tr("Händler"), selection: $settings.retailers)
                } label: {
                    LabeledContent("Händler") {
                        Text(verbatim: Retailer.summary(Retailer.encode(settings.retailers)))
                    }
                }
                Picker("Dauer", selection: $settings.duration) {
                    ForEach(PriceWatchDuration.allCases) { duration in
                        Text(verbatim: duration.title).tag(duration)
                    }
                }
            }
        }
        .navigationTitle(existing == nil ? "Preis beobachten" : "Beobachtung")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if onFinish == nil {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Abbrechen") { dismiss() }
                }
            }
        }
        .safeAreaInset(edge: .bottom) { buttons }
        .onChange(of: priceText) { _, text in
            settings.maxPrice = Self.price(from: text) ?? 0
        }
        .onAppear(perform: load)
    }

    /// „Les Perlines · dein Keller: 2024“
    private var subtitle: String {
        var parts: [String] = []
        if !target.producer.isEmpty { parts.append(target.producer) }
        if target.vintage > 0 {
            parts.append(target.wineUUID == nil ? String(target.vintage) : tr("dein Keller: \(String(target.vintage))"))
        }
        return parts.joined(separator: " · ")
    }

    private var buttons: some View {
        VStack(spacing: 10) {
            Button(existing == nil ? "Beobachten" : "Fertig") { save() }
                .buttonStyle(.brand(.filled, large: true))
                .disabled(!settings.isComplete)
            if let existing {
                Button("Nicht mehr beobachten") {
                    PriceWatch.remove(existing, in: context)
                    finish()
                }
                .buttonStyle(.brand(.destructive))
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
    }

    // MARK: Ablauf

    private func load() {
        guard !didLoad else { return }
        didLoad = true
        if let found = PriceWatch.existing(group: target.wineGroup, in: context) {
            existing = found
            settings = PriceWatchSettings(found)
            if found.maxPrice > 0 { priceText = CatalogPrice.formatted(found.maxPrice) }
        }
    }

    private func save() {
        let isNew = existing == nil
        PriceWatch.save(settings, for: target, in: context)
        // Die Erlaubnis für Mitteilungen beim ersten „Beobachten“, nicht beim Start.
        if isNew { Task { await PriceAlarmChecker.requestPermissionIfNeeded() } }
        finish()
    }

    private func finish() {
        if let onFinish { onFinish() } else { dismiss() }
    }

    /// „12.90“, „12,90“ oder „12“ → 12.9; alles andere ergibt nichts.
    static func price(from text: String) -> Double? {
        let cleaned = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let value = Double(cleaned), value > 0, value.isFinite else { return nil }
        return value
    }
}

/// Auswahl der Händler; keiner gewählt heisst „alle“.
struct RetailerSelectionView: View {

    let title: String
    @Binding var selection: [String]

    var body: some View {
        Form {
            Section {
                row(title: tr("Alle Händler"), isOn: selection.isEmpty) { selection = [] }
                ForEach(Retailer.all, id: \.self) { code in
                    row(title: Retailer.displayName(for: code), isOn: selection.contains(code)) {
                        toggle(code)
                    }
                }
            } footer: {
                Text("Ohne Auswahl zählen alle Händler.")
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(title: String, isOn: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(verbatim: title)
                    .foregroundStyle(.primary)
                Spacer()
                if isOn {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(Brand.accent)
                }
            }
            .contentShape(Rectangle())
        }
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private func toggle(_ code: String) {
        var codes = selection
        if let index = codes.firstIndex(of: code) { codes.remove(at: index) } else { codes.append(code) }
        // Alle einzeln gewählt ist dasselbe wie „alle“.
        selection = Retailer.decode(Retailer.encode(codes))
    }
}
