// Rendert die Kreativ-Assets ab iOS 27 aus kopf.html nach AppStore/Kopfzeile-und-Suche/.
//
//   swift AppStore/Vorlage/kopf.swift            → kopfzeile.png, universal.png, suche-de.png …
//   swift AppStore/Vorlage/kopf.swift raster     → dasselbe mit eingeblendetem Schutzbereich
//                                                   (Dateien mit „-raster“, nur zum Prüfen)
//
// Ausgabe als PNG ohne Alphakanal in genau Apples Pixelgrösse.
import AppKit
import WebKit

struct Item {
    let query: String
    let width: Int
    let height: Int
    let name: String
}

let raster = CommandLine.arguments.dropFirst().first == "raster"
let languages = ["de", "en", "fr", "it", "sr"]
var items = [
    Item(query: "art=kopfzeile", width: 3840, height: 1646, name: "kopfzeile"),
    Item(query: "art=universal", width: 5244, height: 2950, name: "universal")
]
items += languages.map { Item(query: "art=suche&sprache=\($0)", width: 3840, height: 2560, name: "suche-\($0)") }

let scriptDir = URL(fileURLWithPath: #filePath).absoluteURL.deletingLastPathComponent()
let outDir = scriptDir.deletingLastPathComponent().appendingPathComponent("Kopfzeile-und-Suche")
try? FileManager.default.createDirectory(at: outDir, withIntermediateDirectories: true)

@MainActor
final class Renderer: NSObject, WKNavigationDelegate {
    let items: [Item]
    let base: URL
    let outDir: URL
    let raster: Bool
    var index = 0
    var web: WKWebView?

    init(items: [Item], base: URL, outDir: URL, raster: Bool) {
        self.items = items
        self.base = base
        self.outDir = outDir
        self.raster = raster
    }

    func next() {
        guard index < items.count else { exit(0) }
        let item = items[index]
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: item.width, height: item.height))
        view.navigationDelegate = self
        web = view
        var parts = URLComponents(url: base.appendingPathComponent("kopf.html"), resolvingAgainstBaseURL: false)!
        parts.percentEncodedQuery = item.query + (raster ? "&raster=1" : "")
        view.loadFileURL(parts.url!, allowingReadAccessTo: base.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        waitUntilReady(tries: 0)
    }

    func waitUntilReady(tries: Int) {
        web?.evaluateJavaScript("document.title") { value, _ in
            if (value as? String) == "bereit" || tries > 50 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.snapshot() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.waitUntilReady(tries: tries + 1) }
            }
        }
    }

    func snapshot() {
        let item = items[index]
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(x: 0, y: 0, width: item.width, height: item.height)
        config.snapshotWidth = NSNumber(value: Double(item.width) / Double(NSScreen.main?.backingScaleFactor ?? 2))
        web?.takeSnapshot(with: config) { image, error in
            guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                print("Schnappschuss fehlgeschlagen: \(String(describing: error))"); exit(1)
            }
            let ctx = CGContext(data: nil, width: item.width, height: item.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: item.width, height: item.height))
            let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
            let file = item.name + (self.raster ? "-raster" : "") + ".png"
            let url = self.outDir.appendingPathComponent(file)
            try! rep.representation(using: .png, properties: [:])!.write(to: url)
            print("geschrieben: \(file) (\(cg.width)×\(cg.height) → \(item.width)×\(item.height))")
            self.index += 1
            self.next()
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
MainActor.assumeIsolated {
    let renderer = Renderer(items: items, base: scriptDir, outDir: outDir, raster: raster)
    renderer.next()
    objc_setAssociatedObject(app, "renderer", renderer, .OBJC_ASSOCIATION_RETAIN)
}
app.run()
