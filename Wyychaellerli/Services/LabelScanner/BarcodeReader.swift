import CoreGraphics
import Foundation
import OSLog
import Vision

/// Liest den Strichcode (EAN-13, EAN-8) oder die Artikelnummer aus einem 2D-Code nach GS1
/// (QR, DataMatrix) aus den Etikettfotos – auf dem Gerät, ohne Netz.
///
/// Er steht meist auf der Rückseite und kommt aus denselben Fotos wie der Text: Der Scan
/// verlangt keinen zusätzlichen Schritt. Eine Amerika-Flasche mit UPC-A liest die Kamera
/// als EAN-13 mit führender Null; `Barcode.normalized` prüft die Prüfziffer.
enum BarcodeReader {

    private static let logger = Logger(subsystem: "com.weinkeller.app", category: "Barcode")

    /// Der erste gültige Code aus den Bildern, sonst leer. Rückseite zuerst übergeben.
    static func read(in images: [ScanImage]) async -> String {
        guard !images.isEmpty else { return "" }
        return await Task.detached(priority: .userInitiated) {
            for image in images {
                // Erst die verkleinerte Fassung (schnell), dann das volle Foto: Auf einer
                // schmalen Flasche ist der Code klein, und erst die volle Auflösung trägt ihn.
                for candidate in [image.cgImage, image.original].compactMap({ $0 }) {
                    if let code = detect(in: candidate, orientation: image.orientation) {
                        logger.info("Strichcode erkannt: \(code, privacy: .public)")
                        return code
                    }
                }
            }
            return ""
        }.value
    }

    private static func detect(in image: CGImage, orientation: CGImagePropertyOrientation) -> String? {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.ean13, .ean8, .qr, .dataMatrix]
        let handler = VNImageRequestHandler(cgImage: image, orientation: orientation)
        do {
            try handler.perform([request])
        } catch {
            logger.info("Strichcode-Suche fehlgeschlagen: \(error.localizedDescription, privacy: .public)")
            return nil
        }
        // Strichcodes zuerst; ein QR zum E-Label trägt meist keine Nummer.
        let twoDimensional: Set<VNBarcodeSymbology> = [.qr, .dataMatrix]
        let ordered = (request.results ?? []).sorted {
            !twoDimensional.contains($0.symbology) && twoDimensional.contains($1.symbology)
        }
        for observation in ordered {
            let code = Barcode.fromScan(observation.payloadStringValue ?? "",
                                        isTwoDimensional: twoDimensional.contains(observation.symbology))
            if !code.isEmpty { return code }
        }
        return nil
    }
}
