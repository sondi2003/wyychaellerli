import SwiftUI
import VisionKit

/// Live-Kamera, die Strichcodes (EAN-13 und EAN-8; UPC-A liest die Kamera als EAN-13) von selbst erkennt – ohne Auslöser,
/// auf dem Gerät, ohne Netz. Meldet den ersten Code, der die Prüfziffer besteht
/// (`Barcode.normalized`), genau einmal.
///
/// Anders als `CameraCaptureView` (Foto für die Etikettlesung) nimmt dieser Weg kein Bild
/// auf: Für den Katalog genügt der Code.
struct BarcodeCameraView: UIViewControllerRepresentable {

    /// Kamera vorhanden und erlaubt? Im Simulator nie – dort bleibt das Eintippen.
    @MainActor static var isAvailable: Bool {
        DataScannerViewController.isSupported && DataScannerViewController.isAvailable
    }

    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isGuidanceEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        // Erst starten, wenn die Ansicht im Fenster steht; vorher schlägt es still fehl.
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onCode: (String) -> Void
        private var didReport = false

        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            report(addedItems, from: dataScanner)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            report(updatedItems, from: dataScanner)
        }

        private func report(_ items: [RecognizedItem], from scanner: DataScannerViewController) {
            guard !didReport else { return }
            for item in items {
                guard case .barcode(let barcode) = item else { continue }
                let code = Barcode.normalized(barcode.payloadStringValue ?? "")
                guard !code.isEmpty else { continue }
                didReport = true
                scanner.stopScanning()
                onCode(code)
                return
            }
        }
    }
}
