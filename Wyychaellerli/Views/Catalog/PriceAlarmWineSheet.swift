import CoreData
import SwiftUI

/// Wohin ein Tipp auf eine Preisalarm-Mitteilung führt (Docs/Preisalarm.md 4.5): zum Kellerwein,
/// wenn er im Keller liegt, sonst zur Katalogseite.
struct PriceAlarmTarget: Identifiable {

    enum Kind {
        case cellar(Wine)
        case catalog(CatalogWine)
    }

    let id = UUID()
    let kind: Kind

    /// Sucht den Wein zur Gruppe. Die Beobachtung kann schon weg sein („bis zur ersten
    /// Meldung“); dann hilft der Gruppenschlüssel allein.
    @MainActor
    static func resolve(group: String, in context: NSManagedObjectContext, directory: CatalogDirectory) -> PriceAlarmTarget? {
        let watch = PriceWatch.existing(group: group, in: context)
        let wines = ((try? context.fetch(Wine.fetchRequest())) ?? []).filter { !$0.isDeleted }
        if let uuid = watch?.wineUUID, let wine = wines.first(where: { $0.uuid == uuid }) {
            return PriceAlarmTarget(kind: .cellar(wine))
        }
        let sameWine = wines.filter { CatalogKey.group(producer: $0.producer, name: $0.name) == group }
        // Flaschen im Bestand vor dem Archiv, sonst der jüngste Jahrgang.
        if let wine = sameWine.sorted(by: { ($0.isArchived ? 1 : 0, -$0.vintage) < ($1.isArchived ? 1 : 0, -$1.vintage) }).first {
            return PriceAlarmTarget(kind: .cellar(wine))
        }
        if let watch {
            let entry = directory.entry(id: watch.wineKey) ?? watch.target.catalogEntry
            return PriceAlarmTarget(kind: .catalog(entry))
        }
        if let entry = directory.entries.first(where: { CatalogKey.group(producer: $0.producer, name: $0.name) == group }) {
            return PriceAlarmTarget(kind: .catalog(entry))
        }
        return nil
    }
}

/// Die Detailseite als Blatt, mit aufgeklappter Karte „Preise“.
struct PriceAlarmWineSheet: View {

    let target: PriceAlarmTarget

    @Environment(\.dismiss) private var dismiss
    @Environment(CatalogCenter.self) private var catalog

    var body: some View {
        NavigationStack {
            Group {
                switch target.kind {
                case .cellar(let wine):
                    WineDetailView(wine: wine)
                case .catalog(let entry):
                    CatalogWineDetailView(wine: entry, entries: catalog.directory.entries)
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Fertig") { dismiss() }
                }
            }
        }
        .environment(\.expandsPriceCard, true)
    }
}
