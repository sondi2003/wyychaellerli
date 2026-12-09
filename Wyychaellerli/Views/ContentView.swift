import CoreData
import PhotosUI
import SwiftUI
import TipKit
import UIKit

/// Die Reiter der App. Die Einstellungen sind keiner: Man braucht sie selten, sie öffnen
/// sich über das Zahnrad oben im Keller (`openSettings`).
enum AppTab: Hashable {
    case cellar
    case advisor
    case rack
    case ratings
    /// Der abgesetzte Knopf der Leiste (Weinflasche mit Plus). Wird nie gewählt: Der Tipp
    /// öffnet das Blatt „Wein hinzufügen“.
    case scan
}

/// Die Wege zum neuen Wein, alle im Blatt hinter dem Knopf der Leiste (`AddWineSheet`).
enum AddWineOption { case camera, barcode, photos, manual }

/// Öffnet die Einstellungen als Blatt – von jedem Reiter aus, ohne den Reiter zu wechseln.
private struct OpenSettingsKey: EnvironmentKey {
    static let defaultValue: @MainActor () -> Void = {}
}

extension EnvironmentValues {
    var openSettings: @MainActor () -> Void {
        get { self[OpenSettingsKey.self] }
        set { self[OpenSettingsKey.self] = newValue }
    }
}

struct ContentView: View {

    /// Liest eine Empfehlungsdatei ein.
    ///
    /// Kommt sie aus einer anderen App, liegt sie ausserhalb unseres Sandkastens –
    /// ohne `startAccessingSecurityScopedResource` gäbe es keinen Lesezugriff.
    static func readShare(at url: URL) -> WineShare? {
        guard url.pathExtension.lowercased() == WineShare.fileExtension else { return nil }
        let needsAccess = url.startAccessingSecurityScopedResource()
        defer { if needsAccess { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? WineShare.decoded(from: data)
    }


    @Environment(\.managedObjectContext) private var context
    @Environment(PartySession.self) private var party
    @Environment(CatalogCenter.self) private var catalog

    @State private var selectedTab: AppTab = .cellar
    /// Ein Sprachwechsel baut die Tabs neu auf, damit auch berechnete Texte nachziehen.
    @AppStorage(AppLanguage.storageKey) private var language: AppLanguage = .system
    @State private var isShowingSplash = true
    @AppStorage(WalkthroughView.seenKey) private var hasSeenWalkthrough = false
    @State private var isShowingWalkthrough = false
    /// Der Scan-Knopf neben der Leiste: Kamera, dann Scan-Blatt, dann Formular.
    @State private var isCapturingFront = false
    @State private var capturedFront: UIImage?
    @State private var frontForScan: CapturedPhoto?
    @State private var pendingScan: LabelScanResult?
    @State private var finishedScan: LabelScanResult?
    /// Rückfall ohne Kamera: Formular mit Scan-Blatt darin.
    @State private var isScanning = false
    /// Plus-Menü im Keller: Foto aus der Mediathek oder ganz ohne Foto.
    @State private var isPickingPhoto = false
    @State private var pickedPhoto: PhotosPickerItem?
    /// „Ohne Foto erfassen“ – mit Strichcode und Treffer von Open Food Facts, wenn sie aus dem
    /// Strichcode-Scan kommen. Als Wert (`sheet(item:)`): Eine Blatt-Closure mit `isPresented`
    /// sah den eben gesetzten Code nicht und öffnete das Formular leer.
    @State private var manualStart: ManualStart?
    /// Das Blatt „Wein hinzufügen“ und die darin gewählte Option. Gestartet wird erst, wenn
    /// das Blatt zu ist – zwei Blätter gleichzeitig zeigt SwiftUI nicht.
    @State private var isChoosingAdd = false
    @State private var chosenOption: AddWineOption?
    /// Strichcode-Scan und wohin es danach geht.
    @State private var isScanningBarcode = false
    @State private var barcodeOutcome: BarcodeAddView.Outcome?
    @State private var catalogStart: CatalogStart?
    /// Ein Code ohne Katalogtreffer reist mit in den Etikett-Scan oder ins leere Formular.
    @State private var carriedBarcode = ""
    @State private var isShowingSettings = false
    private let notificationRouter = NotificationRouter.shared
    /// Wein aus einer Preisalarm-Mitteilung, und einer, der wartet, bis die Einstellungen zu sind.
    @State private var priceAlarmWine: PriceAlarmTarget?
    @State private var pendingPriceAlarmWine: PriceAlarmTarget?
    /// Ein empfohlener Wein, den jemand als Datei geschickt hat.
    @State private var incomingShare: WineShare?

    /// Öffnet die Einstellungen, wenn eine Mitteilung ein Ziel dort hinterlassen hat und
    /// nichts im Weg ist. Bleibt das Ziel liegen, kommt es mit dem nächsten Anlass wieder hierher.
    private func openNotificationTarget() {
        guard let destination = notificationRouter.destination, !isShowingSplash, !party.isRunning else { return }
        if case .priceWatch(let group) = destination {
            _ = notificationRouter.consume()
            guard let target = PriceAlarmTarget.resolve(group: group, in: context, directory: catalog.directory) else { return }
            // Zwei Blätter auf einmal kann diese Ebene nicht zeigen: erst die Einstellungen schliessen.
            if isShowingSettings {
                pendingPriceAlarmWine = target
                isShowingSettings = false
            } else {
                priceAlarmWine = target
            }
            return
        }
        isShowingSettings = true
    }

    var body: some View {
        ZStack {
            tabs
            .environment(\.openSettings) { isShowingSettings = true }
            .sheet(isPresented: $isShowingSettings, onDismiss: {
                if let pending = pendingPriceAlarmWine {
                    pendingPriceAlarmWine = nil
                    priceAlarmWine = pending
                }
            }) {
                SettingsView(isSheet: true)
            }
            .sheet(item: $priceAlarmWine) { target in
                PriceAlarmWineSheet(target: target)
            }
            // Ein Foto aus der Mediathek nimmt denselben Weg wie eines aus der Kamera.
            .photosPicker(isPresented: $isPickingPhoto, selection: $pickedPhoto, matching: .images)
            .onChange(of: pickedPhoto) { _, item in
                guard let item else { return }
                Task { @MainActor in
                    if let data = try? await item.loadTransferable(type: Data.self),
                       let image = UIImage(data: data) {
                        frontForScan = CapturedPhoto(image: image)
                    }
                    pickedPhoto = nil
                }
            }
            .sheet(isPresented: $isChoosingAdd, onDismiss: {
                if let option = chosenOption {
                    chosenOption = nil
                    add(option)
                }
            }) {
                AddWineSheet { chosenOption = $0 }
                    .presentationDetents([.height(290), .large])
                    .presentationDragIndicator(.visible)
            }
            .fullScreenCover(isPresented: $isScanningBarcode, onDismiss: {
                guard let outcome = barcodeOutcome else { return }
                barcodeOutcome = nil
                switch outcome {
                case let .catalog(entry, images, barcode):
                    catalogStart = CatalogStart(entry: entry, images: images, barcode: barcode)
                case .scanLabel(let barcode):
                    carriedBarcode = barcode
                    startScan()
                case .manual(let barcode):
                    manualStart = ManualStart(barcode: barcode)
                case .openFoodFacts(let product):
                    manualStart = ManualStart(barcode: product.code, product: product)
                }
            }) {
                BarcodeAddView { barcodeOutcome = $0 }
            }
            .sheet(item: $catalogStart) { start in
                WineFormView(mode: .add, catalogEntry: start.entry, catalogImages: start.images, barcode: start.barcode)
            }
            .sheet(item: $manualStart) { start in
                WineFormView(mode: .add, barcode: start.barcode, openFoodFacts: start.product)
            }
            // Scan-Knopf: erst nur die Kamera, ohne Formular und Scan-Blatt darunter –
            // sonst stapeln sich drei Ebenen sichtbar übereinander. Danach das Scan-Blatt mit
            // der Vorderseite (für Rückseite und „Etikett lesen“), danach das Formular.
            .fullScreenCover(isPresented: $isCapturingFront, onDismiss: {
                if let image = capturedFront {
                    capturedFront = nil
                    frontForScan = CapturedPhoto(image: image)
                }
            }) {
                CameraCaptureView { image in
                    capturedFront = image
                    isCapturingFront = false
                }
                .ignoresSafeArea()
            }
            .sheet(item: $frontForScan, onDismiss: {
                if let result = pendingScan {
                    pendingScan = nil
                    finishedScan = result
                }
            }) { photo in
                LabelScanView(initialFront: photo.image) { result in
                    pendingScan = result
                }
            }
            .sheet(item: $finishedScan, onDismiss: { carriedBarcode = "" }) { result in
                WineFormView(mode: .add, scanResult: result, barcode: carriedBarcode)
            }
            // Ohne Kamera (z. B. iPad ohne Rückkamera) der bisherige Weg übers Formular.
            .sheet(isPresented: $isScanning, onDismiss: { carriedBarcode = "" }) {
                WineFormView(mode: .add, startWithScanner: true, barcode: carriedBarcode)
            }

            if isShowingSplash {
                SplashView()
                    .transition(.opacity.combined(with: .scale(scale: 1.04)))
                    .zIndex(1)
            }

            // Über allem: Wer das Gerät in der Hand hat, kommt nur mit Code heraus.
            // Auch nach einem Neustart – deshalb hier und nicht als Sheet in der Liste.
            if let model = party.model {
                PartyView(model: model) { party.end() }
                    .transition(.opacity)
                    .zIndex(2)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: party.isRunning)
        .onAppear { party.restoreIfNeeded(in: context) }
        // Tipp auf eine Katalog-Mitteilung: Die Einstellungen öffnen sich und führen selbst
        // zum Ziel (`SettingsView`). Erst nach dem Splash und nie während einer Party – der
        // Keller soll in der gesperrten Runde nicht über eine Mitteilung aufgehen.
        .onChange(of: notificationRouter.destination, initial: true) { openNotificationTarget() }
        .onChange(of: isShowingSplash) { openNotificationTarget() }
        .onChange(of: party.isRunning) { openNotificationTarget() }
        // Eine .wyy-Datei aus Nachrichten, Mail oder Dateien: erst zeigen, dann übernehmen.
        .onOpenURL { url in
            guard !party.isRunning, let share = Self.readShare(at: url) else { return }
            incomingShare = share
        }
        .sheet(item: $incomingShare) { share in
            WineImportSheet(share: share)
        }
        .task {
            try? await Task.sleep(for: SplashView.displayDuration)
            withAnimation(.easeInOut(duration: 0.5)) {
                isShowingSplash = false
            }
            // Die Einführung kommt erst, wenn der Splash weg ist – sonst überlagern sie sich.
            // Und nie während einer Party: Der gesperrte Modus muss der oberste bleiben.
            if !hasSeenWalkthrough, !party.isRunning {
                try? await Task.sleep(for: .milliseconds(400))
                isShowingWalkthrough = true
            }
        }
        .fullScreenCover(isPresented: $isShowingWalkthrough) {
            WalkthroughView()
        }
    }

    // MARK: Leiste

    /// Die Systemleiste: vier Reiter und ein abgesetzter fünfter als Knopf „Wein hinzufügen“
    /// (`TabRole.prominent`, neu in iOS 27). Er bleibt nie gewählt – die Bindung fängt den
    /// Tipp ab, öffnet das Auswahlblatt und stellt den vorherigen Reiter wieder her. Beim Scrollen nach unten zieht sich die
    /// Leiste auf den aktiven Reiter zusammen.
    ///
    /// Bis 24.11.2026 stand hier eine eigene Leiste (`BrandTabBar`): Die Systemleiste liess
    /// sich nicht weinrot färben und kannte keinen Aktionsknopf. Beides ist erledigt – die
    /// Leiste ist Glas, und `.prominent` ist der Aktionsknopf.
    private var tabs: some View {
        let selection = Binding<AppTab>(
            get: { selectedTab },
            set: { newValue in
                guard newValue == .scan else {
                    selectedTab = newValue
                    return
                }
                // Die Leiste hat den Scan-Reiter intern schon gewählt. Den Wert einfach nicht
                // zu übernehmen genügt nicht: Für SwiftUI hat sich dann nichts geändert, es
                // schiebt die Leiste nicht zurück, und nach dem Schliessen der Kamera steht
                // die leere Fläche des Scan-Reiters da (in Build 31 so passiert: weisser bzw.
                // schwarzer Bildschirm). Deshalb kurz übernehmen und gleich zurückstellen.
                let previous = selectedTab
                selectedTab = .scan
                isChoosingAdd = true
                Task { @MainActor in selectedTab = previous }
            }
        )
        // `.id(language)`: Ein Sprachwechsel baut die Reiter neu auf, damit auch berechnete
        // Texte nachziehen.
        return TabView(selection: selection) {
            Tab("Keller", systemImage: "cabinet", value: AppTab.cellar) { CellarView().id(language) }
            Tab("Berater", systemImage: "sparkles", value: AppTab.advisor) { AdvisorView().id(language) }
            Tab("Regal", systemImage: "square.grid.3x3", value: AppTab.rack) { RackView(isTab: true).id(language) }
            Tab("Bewertungen", systemImage: "star", value: AppTab.ratings) { RatingsOverviewView(isTab: true).id(language) }
            // Eigenes Symbol (Assets: AddWine): Apples Symbole kennen keine Weinflasche.
            Tab("Wein hinzufügen", image: "AddWine", value: AppTab.scan, role: .prominent) {
                // Nur für den einen Moment sichtbar, bis die Auswahl zurückspringt.
                Color(.systemGroupedBackground).ignoresSafeArea()
            }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
    }

    private func add(_ option: AddWineOption) {
        ScanOptionsTip().invalidate(reason: .actionPerformed)
        carriedBarcode = ""
        switch option {
        case .camera: startScan()
        case .barcode: isScanningBarcode = true
        case .photos: isPickingPhoto = true
        case .manual: manualStart = ManualStart()
        }
    }

    private func startScan() {
        if CameraCaptureView.isSupported {
            isCapturingFront = true
        } else {
            isScanning = true
        }
    }
}

/// Ein Katalogtreffer aus dem Strichcode-Scan, als Wert für `.sheet(item:)`.
private struct CatalogStart: Identifiable {
    let id = UUID()
    let entry: CatalogWine
    let images: CatalogStore.Images
    let barcode: String
}

/// „Ohne Foto erfassen“ als Wert für `.sheet(item:)`.
private struct ManualStart: Identifiable {
    let id = UUID()
    var barcode = ""
    var product: OpenFoodFacts.Product?
}

/// Ein Foto als Wert für `.sheet(item:)`.
private struct CapturedPhoto: Identifiable {
    let id = UUID()
    let image: UIImage
}

#Preview {
    ContentView()
        .environment(\.managedObjectContext, PreviewData.context)
        .environment(AISettings(defaults: PreviewData.defaults))
        .environment(CatalogCenter())
}
