import SwiftUI

/// „Wein hinzufügen“: das Blatt hinter dem Knopf rechts in der Leiste (Weinflasche mit Plus).
///
/// Seit 7.12.2026 der einzige Einstieg für neue Weine; vorher öffnete der Knopf direkt die
/// Kamera und die übrigen Wege lagen im Plus-Menü oben rechts im Keller. Der häufigste Weg
/// steht zuoberst und ist als einziger gefüllt.
struct AddWineSheet: View {

    let onChoose: (AddWineOption) -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            Text("Wein hinzufügen")
                .font(.headline)
                .padding(.top, 20)
                .padding(.bottom, 14)
            VStack(spacing: 0) {
                row(.camera, title: "Etikett fotografieren", detail: "Liest alles vom Etikett",
                    symbol: "camera.fill", isPrimary: true)
                Divider().padding(.leading, 62)
                row(.barcode, title: "Strichcode scannen", detail: "Sucht den Wein im Katalog",
                    symbol: "barcode.viewfinder")
                Divider().padding(.leading, 62)
                row(.photos, title: "Aus Fotos", detail: nil, symbol: "photo")
                Divider().padding(.leading, 62)
                row(.manual, title: "Ohne Foto erfassen", detail: nil, symbol: "square.and.pencil")
            }
            .background(Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: Brand.Radius.large, style: .continuous))
            .padding(.horizontal)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity)
        .background(Color(.systemGroupedBackground))
    }

    private func row(_ option: AddWineOption, title: LocalizedStringKey, detail: LocalizedStringKey?,
                     symbol: String, isPrimary: Bool = false) -> some View {
        Button {
            onChoose(option)
            dismiss()
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(isPrimary ? Brand.onAccent : Brand.accent)
                    .frame(width: 34, height: 34)
                    .background(isPrimary ? Brand.accent : Brand.accent.opacity(0.12),
                                in: RoundedRectangle(cornerRadius: Brand.Radius.small, style: .continuous))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .foregroundStyle(.primary)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

#Preview {
    Color.clear.sheet(isPresented: .constant(true)) {
        AddWineSheet { _ in }
            .presentationDetents([.height(360)])
    }
}
