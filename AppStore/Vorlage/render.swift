// Rendert die App-Store-Bilder aus mockup.html.
//
//   swift AppStore/Vorlage/render.swift iphone      → AppStore/iPhone/01.png …
//   swift AppStore/Vorlage/render.swift ipad        → AppStore/iPad/01.png …
//   swift AppStore/Vorlage/render.swift duo         → AppStore/Duo/01.png …
//
// Je Bild lädt eine WKWebView den passenden Ausschnitt des Panoramas, wartet auf das
// Fertig-Signal der Seite (Titel „bereit“) und speichert einen Schnappschuss in genau
// der Pixelgrösse, die App Store Connect verlangt (ohne Alphakanal).
//
// Das iPhone wird im Raster des 6,9″-Bildschirms gesetzt (1320 × 2868, so gross sind die
// Rohbilder) und auf 1206 × 2622 ausgegeben: App Store Connect verlangt seit 2026 die
// Grösse „iPhone mit Dynamic Island (mittleres Display)“ (6,1″/6,3″) und weist
// 1320 × 2868 ab. Die Seitenverhältnisse weichen nur um 0,07 % ab.
import AppKit
import WebKit

let device = CommandLine.arguments.dropFirst().first ?? "iphone"
// Gesetzt in (Breite, Höhe), ausgegeben in (Breite, Höhe), Ordner
let sizes: [String: (Int, Int, Int, Int, String)] = [
    "iphone": (1320, 2868, 1206, 2622, "iPhone"),
    "ipad": (2064, 2752, 2064, 2752, "iPad"),
    // iPhone Duo, innerer Bildschirm quer (App Store Connect nimmt 2853 × 2007 oder 2007 × 2853).
    "duo": (2853, 2007, 2853, 2007, "Duo")
]
guard let size = sizes[device] else {
    print("Unbekanntes Gerät: \(device)"); exit(1)
}

/// Alles, was der Renderer braucht – Klassen dürfen keine Werte des Skripts einfangen.
struct Job {
    let device: String
    let width: Int
    let height: Int
    let outWidth: Int
    let outHeight: Int
    let count = 4
    let base: URL
    var page: URL { base.appendingPathComponent("mockup.html") }
    let outDir: URL
}
let scriptDir = URL(fileURLWithPath: #filePath).absoluteURL.deletingLastPathComponent()
let job = Job(device: device, width: size.0, height: size.1, outWidth: size.2, outHeight: size.3, base: scriptDir,
              outDir: scriptDir.deletingLastPathComponent().appendingPathComponent(size.4))
try? FileManager.default.createDirectory(at: job.outDir, withIntermediateDirectories: true)

@MainActor
final class Renderer: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let job: Job
    var index = 0
    var width: Int { job.width }
    var height: Int { job.height }

    init(job: Job) {
        self.job = job
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: job.width, height: job.height))
        super.init()
        web.navigationDelegate = self
    }

    func next() {
        guard index < job.count else { exit(0) }
        var parts = URLComponents(url: job.page, resolvingAgainstBaseURL: false)!
        parts.queryItems = [URLQueryItem(name: "geraet", value: job.device), URLQueryItem(name: "bild", value: String(index))]
        web.loadFileURL(parts.url!, allowingReadAccessTo: job.base.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        waitUntilReady(tries: 0)
    }

    func waitUntilReady(tries: Int) {
        web.evaluateJavaScript("document.title") { value, _ in
            if (value as? String) == "bereit" || tries > 50 {
                // Schriften und Bilder kurz setzen lassen
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.snapshot() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.waitUntilReady(tries: tries + 1) }
            }
        }
    }

    func snapshot() {
        let width = self.width, height = self.height
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(x: 0, y: 0, width: width, height: height)
        config.snapshotWidth = NSNumber(value: Double(width) / Double(NSScreen.main?.backingScaleFactor ?? 2))
        web.takeSnapshot(with: config) { image, error in
            guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                print("Schnappschuss fehlgeschlagen: \(String(describing: error))"); exit(1)
            }
            // In ein Bild ohne Alphakanal und in exakter Grösse zeichnen.
            let space = CGColorSpace(name: CGColorSpace.sRGB)!
            let outW = self.job.outWidth, outH = self.job.outHeight
            let ctx = CGContext(data: nil, width: outW, height: outH, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: outW, height: outH))
            let rep = NSBitmapImageRep(cgImage: ctx.makeImage()!)
            let url = self.job.outDir.appendingPathComponent(String(format: "%02d.png", self.index + 1))
            try! rep.representation(using: .png, properties: [:])!.write(to: url)
            print("geschrieben: \(url.path) (\(cg.width)×\(cg.height) → \(outW)×\(outH))")
            self.index += 1
            self.next()
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
MainActor.assumeIsolated {
    let renderer = Renderer(job: job)
    renderer.next()
    objc_setAssociatedObject(app, "renderer", renderer, .OBJC_ASSOCIATION_RETAIN)
}
app.run()
