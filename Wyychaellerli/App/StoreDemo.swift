#if DEBUG
import CoreData
import UIKit

/// Vorführkeller für die Bildschirmfotos im App Store (`CELLAR_DEMO=store`, nur DEBUG).
///
/// Alle Weine und Produzenten sind erfunden, die Etiketten gezeichnet – so zeigen die
/// Bilder keine fremden Marken. Legt nur in einem leeren Keller etwas an.
@MainActor
enum StoreDemo {

    private struct Entry {
        let name: String
        let producer: String
        let age: Int
        let grape: String
        let region: String
        let country: String
        let type: WineType
        let bottles: Int
        let alcohol: Double
        let from: Int
        let to: Int
        let food: [String]
        let stars: Int
        let label: LabelStyle
    }

    /// Farben des gezeichneten Etiketts: Grund, Schrift, Zierlinie.
    private struct LabelStyle {
        let paper: UIColor
        let ink: UIColor
        let accent: UIColor
    }

    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> UIColor {
        UIColor(red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }

    static func fill(_ context: NSManagedObjectContext) {
        guard (try? context.count(for: Wine.fetchRequest())) == 0 else { return }
        let cellar = Cellar.active(in: context)
        let year = Calendar.current.component(.year, from: .now)

        let cream = LabelStyle(paper: rgb(246, 239, 222), ink: rgb(43, 5, 13), accent: rgb(153, 23, 47))
        let night = LabelStyle(paper: rgb(28, 30, 38), ink: rgb(236, 221, 184), accent: rgb(196, 164, 98))
        let white = LabelStyle(paper: rgb(250, 250, 247), ink: rgb(30, 52, 48), accent: rgb(118, 150, 96))
        let bordeaux = LabelStyle(paper: rgb(110, 18, 36), ink: rgb(250, 238, 220), accent: rgb(214, 182, 120))
        let sky = LabelStyle(paper: rgb(232, 240, 244), ink: rgb(24, 52, 78), accent: rgb(70, 120, 160))
        let blush = LabelStyle(paper: rgb(250, 232, 228), ink: rgb(120, 40, 50), accent: rgb(220, 130, 130))
        let olive = LabelStyle(paper: rgb(238, 232, 210), ink: rgb(62, 58, 30), accent: rgb(140, 120, 50))
        let sand = LabelStyle(paper: rgb(240, 226, 200), ink: rgb(90, 20, 20), accent: rgb(170, 60, 40))

        let entries: [Entry] = [
            Entry(name: "Halde Pinot Noir", producer: "Weingut Sonnenhalde", age: 5, grape: "Pinot Noir",
                  region: "Bündner Herrschaft", country: "Schweiz", type: .red, bottles: 3, alcohol: 13.5,
                  from: year - 2, to: year + 4, food: ["Rindsfilet", "Pilzrisotto", "Hartkäse"], stars: 5, label: cream),
            Entry(name: "Barolo Vigna Alta", producer: "Cantina Colle Alto", age: 6, grape: "Nebbiolo",
                  region: "Piemont", country: "Italien", type: .red, bottles: 6, alcohol: 14.5,
                  from: year + 1, to: year + 12, food: ["Brasato", "Trüffelpasta"], stars: 0, label: night),
            Entry(name: "Fendant Les Terrasses", producer: "Domaine des Roches", age: 1, grape: "Chasselas",
                  region: "Wallis", country: "Schweiz", type: .white, bottles: 4, alcohol: 12,
                  from: year - 1, to: year + 1, food: ["Raclette", "Fondue"], stars: 4, label: white),
            Entry(name: "Grand Vin", producer: "Château Belle Rive", age: 10, grape: "Merlot, Cabernet Sauvignon",
                  region: "Bordeaux", country: "Frankreich", type: .red, bottles: 2, alcohol: 14,
                  from: year - 4, to: year, food: ["Lamm"], stars: 5, label: bordeaux),
            Entry(name: "Riesling Schieferhang", producer: "Weingut Moselblick", age: 3, grape: "Riesling",
                  region: "Mosel", country: "Deutschland", type: .white, bottles: 5, alcohol: 11,
                  from: year - 1, to: year + 8, food: ["Forelle", "Thai-Curry"], stars: 4, label: sky),
            Entry(name: "Rioja Reserva", producer: "Bodegas Valle Rojo", age: 7, grape: "Tempranillo",
                  region: "La Rioja", country: "Spanien", type: .red, bottles: 4, alcohol: 14,
                  from: year - 2, to: year + 5, food: ["Tapas", "Lammkoteletts"], stars: 0, label: sand),
            Entry(name: "Chianti Classico Riserva", producer: "Podere San Lorenzo", age: 5, grape: "Sangiovese",
                  region: "Toskana", country: "Italien", type: .red, bottles: 2, alcohol: 13.5,
                  from: year - 1, to: year + 6, food: ["Bistecca", "Pasta al ragù"], stars: 4, label: olive),
            Entry(name: "Crémant Brut", producer: "Maison Vogel", age: 0, grape: "Chardonnay",
                  region: "Elsass", country: "Frankreich", type: .sparkling, bottles: 3, alcohol: 12.5,
                  from: 0, to: 0, food: ["Apéro"], stars: 0, label: white),
            Entry(name: "Clair de Lune", producer: "Domaine du Mistral", age: 1, grape: "Grenache, Cinsault",
                  region: "Provence", country: "Frankreich", type: .rose, bottles: 2, alcohol: 12.5,
                  from: year - 1, to: year + 1, food: ["Bouillabaisse"], stars: 0, label: blush)
        ]

        for (index, entry) in entries.enumerated() {
            let vintage = entry.age == 0 ? 0 : year - entry.age
            let wine = Wine.create(
                in: context, cellar: cellar, name: entry.name, producer: entry.producer, vintage: vintage,
                grape: entry.grape, region: entry.region, country: entry.country, type: entry.type,
                quantity: entry.bottles, alcoholPercent: entry.alcohol, foodPairings: entry.food,
                labelImageData: label(for: entry, vintage: vintage),
                drinkFrom: entry.from, drinkTo: entry.to,
                createdAt: .now.addingTimeInterval(TimeInterval(-index * 86_400))
            )
            if entry.stars > 0 {
                let rating = Rating.create(in: context, wine: wine, raterID: "demo", raterName: "Richard")
                rating.stars = Double(entry.stars)
            }
        }
        context.saveChanges()
    }

    /// Feste Berater-Antwort zu Wild, aus den Weinen des Vorführkellers.
    static func pairing(for wines: [Wine]) -> PairingResponse? {
        func vintage(_ name: String) -> Int? {
            wines.first { $0.name == name }.map { Int($0.vintage) }
        }
        guard let pinot = vintage("Halde Pinot Noir"), let rioja = vintage("Rioja Reserva") else { return nil }
        return PairingResponse(
            recommendations: [
                PairingRecommendation(
                    rank: 1, wineName: "Halde Pinot Noir", vintage: pinot, fit: .excellent,
                    reasoning: "Feine Tannine und die Kirschfrucht des Pinot Noir tragen das zarte Reh, ohne es zu überdecken. Die würzige Note passt zu Rahmsauce und Spätzli.",
                    servingTip: "Bei 16 °C servieren, 30 Minuten vorher öffnen."
                ),
                PairingRecommendation(
                    rank: 2, wineName: "Rioja Reserva", vintage: rioja, fit: .good,
                    reasoning: "Gereifter Tempranillo mit Noten von Leder und Gewürz – kräftiger, aber schön zu Wild und Preiselbeeren.",
                    servingTip: "Eine Stunde dekantieren, bei 17 °C servieren."
                )
            ],
            generalNote: "Zu Wild passen Rotweine mit feiner Säure und reifen Tanninen.",
            noGoodMatch: false
        )
    }

    /// Ein schlichtes, gezeichnetes Etikett im Hochformat.
    private static func label(for entry: Entry, vintage: Int) -> Data? {
        let size = CGSize(width: 600, height: 800)
        let style = entry.label
        let serif = UIFontDescriptor.preferredFontDescriptor(withTextStyle: .body).withDesign(.serif)!

        func font(_ size: CGFloat, _ weight: UIFont.Weight) -> UIFont {
            let descriptor = serif.addingAttributes([.traits: [UIFontDescriptor.TraitKey.weight: weight]])
            return UIFont(descriptor: descriptor, size: size)
        }

        func draw(_ text: String, _ font: UIFont, _ color: UIColor, y: CGFloat, kern: CGFloat = 0) -> CGFloat {
            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center
            let attributed = NSAttributedString(string: text, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: paragraph, .kern: kern
            ])
            let rect = CGRect(x: 60, y: y, width: size.width - 120, height: 400)
            let height = attributed.boundingRect(with: rect.size, options: .usesLineFragmentOrigin, context: nil).height
            attributed.draw(with: rect, options: .usesLineFragmentOrigin, context: nil)
            return y + ceil(height)
        }

        return UIGraphicsImageRenderer(size: size).image { ctx in
            let cg = ctx.cgContext
            style.paper.setFill()
            cg.fill(CGRect(origin: .zero, size: size))

            // Doppelter Rahmen
            style.accent.setStroke()
            cg.setLineWidth(4)
            cg.stroke(CGRect(x: 30, y: 30, width: size.width - 60, height: size.height - 60))
            cg.setLineWidth(1.5)
            cg.stroke(CGRect(x: 44, y: 44, width: size.width - 88, height: size.height - 88))

            // Traube als Zierde
            style.accent.setFill()
            let center = CGPoint(x: size.width / 2, y: 150)
            let rows: [[CGFloat]] = [[-36, -12, 12, 36], [-24, 0, 24], [-12, 12], [0]]
            for (row, offsets) in rows.enumerated() {
                for dx in offsets {
                    let berry = CGRect(x: center.x + dx - 11, y: center.y + CGFloat(row) * 20 - 11, width: 22, height: 22)
                    cg.fillEllipse(in: berry)
                }
            }
            cg.setLineWidth(3)
            cg.move(to: CGPoint(x: center.x, y: center.y - 14))
            cg.addQuadCurve(to: CGPoint(x: center.x + 18, y: center.y - 44), control: CGPoint(x: center.x - 6, y: center.y - 36))
            cg.strokePath()

            var y: CGFloat = 250
            y = draw(entry.producer.uppercased(), font(22, .semibold), style.accent, y: y, kern: 3) + 30
            y = draw(entry.name, font(entry.name.count > 16 ? 54 : 64, .bold), style.ink, y: y) + 26
            cg.setFillColor(style.accent.cgColor)
            cg.fill(CGRect(x: size.width / 2 - 70, y: y, width: 140, height: 3))
            y += 30
            y = draw(entry.region, font(26, .regular), style.ink, y: y) + 8
            _ = draw(entry.country.uppercased(), font(18, .medium), style.ink.withAlphaComponent(0.7), y: y, kern: 2)

            let bottom = vintage > 0 ? String(vintage) : "Brut"
            _ = draw(bottom, font(40, .bold), style.accent, y: size.height - 150)
        }.jpegData(compressionQuality: 0.85)
    }
}
#endif
