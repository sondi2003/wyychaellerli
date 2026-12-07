import SwiftUI
import VisionKit

/// Live-Kamera, die Strichcodes (EAN-13 und EAN-8; UPC-A liest die Kamera als EAN-13) und
/// 2D-Codes nach GS1 (QR mit Digital Link, DataMatrix) von selbst erkennt – ohne Auslöser,
/// auf dem Gerät, ohne Netz. Meldet den ersten Code, der die Prüfziffer besteht
/// (`Barcode.fromScan`), genau einmal.
///
/// Mehrere Codes gleichzeitig: Auf vielen Flaschen steht neben dem Strichcode ein QR-Code
/// zum E-Label, der keine Artikelnummer trägt. Läse die Kamera nur einen Code, könnte sie an
/// diesem hängen bleiben. Strichcodes gehen vor, ein QR ohne Nummer wird übergangen.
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
            recognizedDataTypes: [.barcode(symbologies: [.ean13, .ean8, .qr, .dataMatrix])],
            qualityLevel: .balanced,
            recognizesMultipleItems: true,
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
            report(allItems, from: dataScanner)
        }

        func dataScanner(_ dataScanner: DataScannerViewController, didUpdate updatedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            report(allItems, from: dataScanner)
        }

        private func report(_ items: [RecognizedItem], from scanner: DataScannerViewController) {
            guard !didReport else { return }
            let barcodes = items.compactMap { item -> RecognizedItem.Barcode? in
                if case .barcode(let barcode) = item { return barcode }
                return nil
            }
            // Strichcodes zuerst, dann 2D-Codes.
            let ordered = barcodes.sorted { !Self.isTwoDimensional($0) && Self.isTwoDimensional($1) }
            for barcode in ordered {
                let code = Barcode.fromScan(barcode.payloadStringValue ?? "",
                                            isTwoDimensional: Self.isTwoDimensional(barcode))
                guard !code.isEmpty else { continue }
                didReport = true
                scanner.stopScanning()
                onCode(code)
                return
            }
        }

        private static func isTwoDimensional(_ barcode: RecognizedItem.Barcode) -> Bool {
            [.qr, .dataMatrix].contains(barcode.observation.symbology)
        }
    }
}
