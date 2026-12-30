import Photos
import SwiftUI
import Vision

/// The kind of place somewhere is, worked out on the phone from the photos taken there.
enum Scenery: String, CaseIterable, Identifiable {
    case sea, waterfall, mountains, snow, desert, forest, city, fields
    var id: Self { self }

    var name: String {
        switch self {
        case .sea: "Sea"
        case .waterfall: "Waterfall"
        case .mountains: "Mountains"
        case .snow: "Snow"
        case .desert: "Desert"
        case .forest: "Forest"
        case .city: "City"
        case .fields: "Countryside"
        }
    }

    /// What Apple's image model calls things, and how strongly each one suggests this scenery.
    private var signs: [String: Float] {
        switch self {
        case .sea: ["beach": 1, "ocean": 1, "shore": 0.9, "harbour": 0.9, "pier": 0.8, "island": 0.8, "sailboat": 0.8, "surfing": 1, "sandcastle": 1,
                    "underwater": 0.8, "boat": 0.6, "lake": 0.7, "river": 0.4]
        case .waterfall: ["waterfall": 1.2]
        case .mountains: ["mountain": 1, "canyon": 0.9, "volcano": 1, "cliff": 0.7, "hill": 0.6]
        case .snow: ["snow": 1.1, "glacier": 1, "iceberg": 1, "skiing": 1, "snowboarding": 1, "snowman": 1]
        case .desert: ["desert": 1.1, "sand_dune": 1, "cactus": 0.6]
        case .forest: ["forest": 1, "jungle": 1, "tree": 0.4]
        case .city: ["cityscape": 1, "skyscraper": 1, "street": 0.8, "building": 0.6, "tower": 0.7, "clock_tower": 0.8, "streetcar": 0.8, "bridge": 0.5]
        case .fields: ["farm": 1, "rice_field": 1, "grass": 0.5, "garden": 0.4, "park": 0.6]
        }
    }

    /// Looks at a few photos spread across the place. Nil if none could be looked at.
    static func guess(from ids: [String]) async -> Scenery? {
        let step = max(1, ids.count / 8)
        let sample = stride(from: 0, to: ids.count, by: step).prefix(8).map { ids[$0] }
        return await Task.detached(priority: .utility) {
            let options = PHImageRequestOptions()
            options.isSynchronous = true
            options.deliveryMode = .fastFormat // never waits for iCloud
            options.resizeMode = .fast
            var scores: [Scenery: Float] = [:], looked = 0
            PHAsset.fetchAssets(withLocalIdentifiers: sample, options: nil).enumerateObjects { asset, _, _ in
                var picture: CGImage?
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 360, height: 360), contentMode: .aspectFit, options: options) { image, _ in picture = image?.cgImage }
                let request = VNClassifyImageRequest()
                guard let picture, (try? VNImageRequestHandler(cgImage: picture).perform([request])) != nil, let results = request.results else { return }
                looked += 1
                let seen = Dictionary(results.map { ($0.identifier, $0.confidence) }, uniquingKeysWith: max)
                for scenery in Scenery.allCases {
                    scores[scenery, default: 0] += scenery.signs.map { (seen[$0.key] ?? 0) * $0.value }.max() ?? 0
                }
            }
            guard looked > 0 else { return nil }
            guard let best = scores.max(by: { $0.value < $1.value }), best.value / Float(looked) > 0.1 else { return .fields }
            return best.key
        }.value
    }
}

/// One stretch of country, drawn from its skyline down. The skyline rises over the stretch above it.
struct SceneryView: View {
    static let rise: CGFloat = 90
    let scenery: Scenery
    /// Which side the photo is on: 1 for right, -1 for left. The other top corner is where the road isn't.
    let side: CGFloat
    let seed: Int
    let isMoving: Bool
    var landmark: Landmark?

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: !isMoving)) { time in
            Canvas { canvas, size in
                canvas.translateBy(x: 0, y: Self.rise)
                // Each stretch starts somewhere else in its loop, so two of the same don't move in step.
                let clock = isMoving ? time.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 36_000) : 5
                Painter(canvas: canvas, w: size.width, h: size.height - Self.rise, t: clock + Double(seed) * 7.3, side: side, seed: seed).draw(scenery, with: landmark)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct Painter {
    let canvas: GraphicsContext
    let w, h: CGFloat
    let t: Double
    let side: CGFloat
    let seed: Int

    private enum Paint {
        static let field = shade(0xB5DBA4, 0x1C4038), farField = shade(0x98CB95, 0x173530), leaf = shade(0x5FA67F, 0x2C6352), pine = shade(0x3F8570, 0x24574C)
        static let trunk = shade(0x8A6A54, 0x54465A), rock = shade(0x8FA6D0, 0x2E4078), darkRock = shade(0x7088B8, 0x243364)
        static let water = shade(0x7CB9EC, 0x173F7C), deepWater = shade(0x5EA3DE, 0x12336A), foam = shade(0xF5FAFF, 0x8FB4E4), sand = shade(0xFCE9B4, 0x4B4569)
        static let snow = shade(0xDDEAFB, 0x3A4C84), peak = shade(0xFFFFFF, 0xC3D5F2), dune = shade(0xF7D48F, 0x5B4B5F), farDune = shade(0xEFBF73, 0x4A3D55)
        static let street = shade(0xBCC8DF, 0x2A3B72), tower = shade(0x4A5F98, 0x0A1330), farTower = shade(0x7C90C0, 0x131F47)
        static let sun = shade(0xFFE27A, 0xFFD95E), cloud = shade(0xFFFFFF, 0x51659C), ink = shade(0x12235C, 0xEAF3FF), red = shade(0xF2836B, 0xD9705E)

        private static func shade(_ light: UInt32, _ dark: UInt32) -> Color { Theme.shade(light, dark) }
    }

    func draw(_ scenery: Scenery, with landmark: Landmark?) {
        draw(scenery)
        guard let landmark else { return }
        // On its own patch of ground, so it can stand in any scene.
        let at = CGPoint(x: spot(0.13), y: 17)
        canvas.fill(Path(ellipseIn: CGRect(x: at.x - 62, y: at.y - 9, width: 124, height: 34)), with: .color(scenery == .snow ? Paint.snow : scenery == .desert ? Paint.dune : scenery == .sea ? Paint.sand : Paint.field))
        landmark.draw(in: canvas, at: at, size: 88, t: t)
    }

    private func draw(_ scenery: Scenery) {
        switch scenery {
        case .sea: sea()
        case .waterfall: waterfall()
        case .mountains: mountains()
        case .snow: snow()
        case .desert: desert()
        case .forest: forest()
        case .city: city()
        case .fields: fields()
        }
    }

    // MARK: Scenes

    private func fields() {
        land(Paint.farField, top: -44, height: 16, waves: 1.3)
        windmill(CGPoint(x: spot(0.36), y: -26))
        land(Paint.field, top: -14, height: 12, waves: 1)
        for (x, y) in [(-0.4, 6.0), (-0.3, 14), (0.16, 8)] { tree(CGPoint(x: spot(x), y: y), 30, Paint.leaf) }
        for i in 0..<9 { tuft(CGPoint(x: random(i) * w, y: 60 + random(i + 20) * (h - 80))) }
        cloud(speed: 9, y: -66, size: 1)
        birds(y: -40)
    }

    private func forest() {
        land(Paint.farField, top: -22, height: 10, waves: 1.6)
        for i in 0..<11 { pine(CGPoint(x: (CGFloat(i) + 0.5) / 11 * w, y: -8 + random(i) * 8), 54 + random(i + 3) * 24, sway: Double(i)) }
        land(Paint.field, top: 0, height: 8, waves: 1.2)
        for i in 0..<5 { pine(CGPoint(x: spot(-0.44 + CGFloat(i) * 0.022), y: 90 + CGFloat(i) * 52), 44, sway: Double(i) * 2) }
        // Leaves coming down.
        for i in 0..<12 {
            let fall = wrap(CGFloat(t) * (16 + random(i) * 12) + random(i + 9) * 900, h + 60) - 50
            let x = random(i + 40) * w + sin(t * 1.3 + Double(i)) * 14
            var leaf = canvas
            leaf.translateBy(x: x, y: fall); leaf.rotate(by: .radians(t + Double(i)))
            leaf.fill(Path(ellipseIn: CGRect(x: -5, y: -2.5, width: 10, height: 5)), with: .color(i.isMultiple(of: 3) ? Paint.sun : Paint.leaf))
        }
    }

    private func mountains() {
        for (x, width, height, color) in [(0.38, 0.5, 74.0, Paint.rock), (-0.4, 0.56, 66, Paint.rock), (0.02, 0.62, 84, Paint.darkRock)] {
            let peak = CGPoint(x: spot(x), y: -height), half = w * width / 2
            canvas.fill(poly([peak, CGPoint(x: peak.x + half, y: 30), CGPoint(x: peak.x - half, y: 30)]), with: .color(color))
            let cap = 0.3, jag = half * cap
            canvas.fill(poly([peak, CGPoint(x: peak.x + jag, y: -height + (height + 30) * cap), CGPoint(x: peak.x + jag * 0.35, y: -height + (height + 30) * cap * 0.75),
                              CGPoint(x: peak.x - jag * 0.1, y: -height + (height + 30) * cap * 1.15), CGPoint(x: peak.x - jag * 0.5, y: -height + (height + 30) * cap * 0.8),
                              CGPoint(x: peak.x - jag, y: -height + (height + 30) * cap)]), with: .color(Paint.peak))
        }
        land(Paint.farField, top: 6, height: 10, waves: 1.4)
        land(Paint.field, top: 34, height: 8, waves: 1)
        for (x, y) in [(-0.44, 34.0), (-0.38, 42), (0.42, 40), (0.36, 48)] { pine(CGPoint(x: spot(x), y: y), 38, sway: x * 9) }
        for i in 0..<7 { tuft(CGPoint(x: random(i) * w, y: 90 + random(i + 20) * (h - 110))) }
        cloud(speed: 7, y: -44, size: 1.1)
        cloud(speed: 12, y: -16, size: 0.7, start: 0.5)
        birds(y: -58)
    }

    private func waterfall() {
        land(Paint.farField, top: -56, height: 8, waves: 1.2)
        // A cliff in the free corner, with the water coming over it.
        let x = spot(0.27), half: CGFloat = 34
        canvas.fill(ropePath([CGPoint(x: x - 104, y: 84), CGPoint(x: x - 88, y: -22), CGPoint(x: x - 30, y: -52), CGPoint(x: x + 40, y: -50), CGPoint(x: x + 96, y: -30), CGPoint(x: x + 112, y: 84)]), with: .color(Paint.rock))
        for i in 0..<5 { canvas.fill(Path(ellipseIn: CGRect(x: x - 86 + CGFloat(i) * 38, y: -12 + random(i) * 40, width: 30, height: 12)), with: .color(Paint.darkRock)) }
        land(Paint.field, top: 44, height: 8, waves: 1)
        canvas.fill(Path(ellipseIn: CGRect(x: x - 92, y: 48, width: 184, height: 64)), with: .color(Paint.deepWater))
        canvas.fill(Path(roundedRect: CGRect(x: x - half, y: -53, width: half * 2, height: 124), cornerRadius: 12), with: .color(Paint.water))
        var falls = canvas
        falls.clip(to: Path(roundedRect: CGRect(x: x - half, y: -53, width: half * 2, height: 124), cornerRadius: 12))
        for i in 0..<9 {
            let y = wrap(CGFloat(t) * (90 + random(i) * 50) + random(i + 5) * 300, 190) - 100, at = x - half + 6 + CGFloat(i) * 7
            falls.fill(Path(roundedRect: CGRect(x: at, y: y, width: 3.5, height: 34), cornerRadius: 2), with: .color(Paint.foam.opacity(0.9)))
        }
        for i in 0..<7 { // spray
            let puff = wrap(CGFloat(t) * 0.7 + random(i), 1), size = 14 + 20 * puff
            canvas.fill(Path(ellipseIn: CGRect(x: x - 42 + CGFloat(i) * 14 - size / 2, y: 70 - puff * 18 - size / 2, width: size, height: size)), with: .color(Paint.foam.opacity(0.75 * (1 - puff))))
        }
        for (at, y) in [(-0.42, 30.0), (-0.33, 38)] { pine(CGPoint(x: spot(at), y: y), 46, sway: at * 9) }
        for i in 0..<7 { tuft(CGPoint(x: random(i) * w, y: 120 + random(i + 20) * (h - 140))) }
        birds(y: -72)
    }

    private func sea() {
        canvas.fill(Path(CGRect(x: 0, y: -46, width: w, height: h + 48)), with: .color(Paint.deepWater))
        boat(CGPoint(x: wrap(CGFloat(t) * 9 + random(1) * w, w + 120) - 60, y: -36 + sin(t * 1.4) * 2.5), tilt: sin(t * 1.1) * 4)
        for i in 0..<4 {
            let y = -28 + CGFloat(i) * 24
            canvas.fill(wave(y: y, height: 5, length: 74 + CGFloat(i) * 14, shift: CGFloat(t) * (12 + CGFloat(i) * 6) * (i.isMultiple(of: 2) ? 1 : -1)), with: .color(i.isMultiple(of: 2) ? Paint.water : Paint.deepWater))
        }
        // The tide going in and out.
        let tide = 92 + sin(t * 0.8) * 7
        canvas.fill(wave(y: tide, height: 6, length: 130, shift: CGFloat(t) * 8), with: .color(Paint.foam))
        canvas.fill(wave(y: tide + 9, height: 6, length: 130, shift: CGFloat(t) * 8), with: .color(Paint.sand))
        palm(CGPoint(x: spot(-0.42), y: h - 62), 74)
        parasol(CGPoint(x: spot(0.4), y: h - 34))
    }

    private func snow() {
        land(Paint.rock, top: -54, height: 18, waves: 1.2)
        land(Paint.snow, top: -34, height: 12, waves: 1.5)
        for (x, y) in [(-0.42, -10.0), (-0.32, 2), (0.42, -2), (-0.44, 150), (-0.42, 250)] { pine(CGPoint(x: spot(x), y: y), 48, sway: x * 9, snowy: true) }
        snowman(CGPoint(x: spot(0.24), y: 58))
        for i in 0..<46 {
            let size = 3 + random(i) * 4
            let y = wrap(CGFloat(t) * (18 + size * 5) + random(i + 60) * 2000, h + Self.top) - Self.top
            canvas.fill(Path(ellipseIn: CGRect(x: random(i + 120) * w + sin(t * 0.9 + Double(i)) * 10, y: y, width: size, height: size)), with: .color(Paint.peak))
        }
    }

    private func desert() {
        let glow = 32 + sin(t * 1.2) * 3, sun = CGPoint(x: spot(0.3), y: -42)
        canvas.fill(Path(ellipseIn: CGRect(x: sun.x - glow - 8, y: sun.y - glow - 8, width: glow * 2 + 16, height: glow * 2 + 16)), with: .color(Paint.sun.opacity(0.35)))
        canvas.fill(Path(ellipseIn: CGRect(x: sun.x - 30, y: sun.y - 30, width: 60, height: 60)), with: .color(Paint.sun))
        land(Paint.farDune, top: -24, height: 20, waves: 1.1)
        land(Paint.dune, top: 10, height: 14, waves: 0.8)
        for (x, y, size) in [(-0.38, 26.0, 44.0), (0.4, 44, 34), (-0.44, 170, 38)] { cactus(CGPoint(x: spot(x), y: y), size) }
        // Sand blowing, and a tumbleweed.
        for i in 0..<10 {
            let x = wrap(CGFloat(t) * (40 + random(i) * 40) + random(i + 8) * 900, w + 80) - 40, y = 40 + random(i + 30) * (h - 70)
            canvas.fill(Path(roundedRect: CGRect(x: x, y: y, width: 22, height: 2.5), cornerRadius: 1.2), with: .color(Paint.farDune.opacity(0.8)))
        }
        var weed = canvas
        let roll = wrap(CGFloat(t) * 46, w + 160) - 80
        weed.translateBy(x: roll, y: h - 46 - abs(sin(t * 3)) * 12); weed.rotate(by: .radians(Double(roll) / 13))
        for i in 0..<4 { weed.stroke(Path(ellipseIn: CGRect(x: -13, y: -13 + CGFloat(i) * 2, width: 26, height: 26 - CGFloat(i) * 4)), with: .color(Paint.trunk), lineWidth: 1.8) }
    }

    private func city() {
        for (count, color, tall, salt) in [(9, Paint.farTower, 54.0, 0), (8, Paint.tower, 34, 50)] {
            let wide = w / CGFloat(count)
            for i in 0..<count {
                let height = tall + random(i + salt) * 32, box = CGRect(x: CGFloat(i) * wide + 1, y: -height, width: wide - 2, height: height + 40)
                canvas.fill(Path(roundedRect: box, cornerRadius: 3), with: .color(color))
                guard salt > 0 else { continue }
                for row in 0..<Int(height / 13 + 1) {
                    for column in 0..<3 {
                        // Lights go on and off, a few at a time.
                        let lit = sin(t * 0.5 + Double(random(i * 31 + row * 7 + column) * 40)) > -0.1
                        canvas.fill(Path(CGRect(x: box.minX + 6 + CGFloat(column) * (wide - 14) / 3, y: box.minY + 7 + CGFloat(row) * 13, width: 6, height: 7)), with: .color(lit ? Paint.sun : Paint.farTower))
                    }
                }
            }
        }
        canvas.fill(Path(CGRect(x: 0, y: 24, width: w, height: h - 22)), with: .color(Paint.street))
        // City blocks and trees.
        for i in 0..<5 {
            let block = CGRect(x: spot(-0.47) - (side < 0 ? 22 : 0), y: 66 + CGFloat(i) * 60, width: 22, height: 34)
            canvas.fill(Path(roundedRect: block, cornerRadius: 5), with: .color(i.isMultiple(of: 2) ? Paint.farTower : Paint.tower))
        }
        for (x, y) in [(0.44, 50.0), (0.34, 50), (-0.36, 52)] { tree(CGPoint(x: spot(x), y: y), 22, Paint.leaf) }
        // A plane going over.
        let x = wrap(CGFloat(t) * 34, w + 400) - 120
        canvas.fill(Path(roundedRect: CGRect(x: x - 70, y: -80.5, width: 66, height: 3), cornerRadius: 1.5), with: .linearGradient(Gradient(colors: [Paint.cloud.opacity(0), Paint.cloud]), startPoint: CGPoint(x: x - 70, y: 0), endPoint: CGPoint(x: x - 4, y: 0)))
        var plane = canvas
        plane.translateBy(x: x, y: -79)
        plane.fill(poly([CGPoint(x: 12, y: 0), CGPoint(x: -6, y: 3), CGPoint(x: -10, y: -7), CGPoint(x: -4, y: -2)]), with: .color(Paint.ink))
        plane.fill(poly([CGPoint(x: 3, y: 0), CGPoint(x: -7, y: 9), CGPoint(x: -3, y: 0)]), with: .color(Paint.ink))
    }

    // MARK: Pieces

    private static let top = SceneryView.rise

    /// Across from the middle, positive towards the photo's side.
    private func spot(_ x: CGFloat) -> CGFloat { w * (0.5 + side * x) }
    private func wrap(_ x: CGFloat, _ length: CGFloat) -> CGFloat { let r = x.truncatingRemainder(dividingBy: length); return r < 0 ? r + length : r }
    /// The same number from 0 to 1 every time for the same place.
    private func random(_ i: Int) -> CGFloat { let x = sin(Double(i &+ seed &* 17) * 12.9898) * 43758.5453; return CGFloat(x - x.rounded(.down)) }

    private func poly(_ points: [CGPoint]) -> Path { var path = Path(); path.addLines(points); path.closeSubpath(); return path }

    private func land(_ color: Color, top: CGFloat, height: CGFloat, waves: CGFloat) {
        canvas.fill(wave(y: top, height: height, length: w / waves, shift: CGFloat(seed) * 61), with: .color(color))
    }

    /// Everything below a wavy line.
    private func wave(y: CGFloat, height: CGFloat, length: CGFloat, shift: CGFloat) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 0, y: h + 2))
        for x in stride(from: CGFloat(0), through: w + 8, by: 8) { path.addLine(to: CGPoint(x: x, y: y + sin((x + shift) / length * 2 * .pi) * height)) }
        path.addLine(to: CGPoint(x: w + 8, y: h + 2))
        path.closeSubpath()
        return path
    }

    /// Something rooted at the bottom that leans in the wind.
    private func swaying(_ at: CGPoint, _ phase: Double, _ degrees: Double = 2.2) -> GraphicsContext {
        var copy = canvas
        copy.translateBy(x: at.x, y: at.y)
        copy.rotate(by: .degrees(sin(t * 1.3 + phase) * degrees))
        return copy
    }

    private func tree(_ at: CGPoint, _ size: CGFloat, _ color: Color) {
        let c = swaying(at, Double(at.x))
        c.fill(Path(CGRect(x: -2.5, y: -size * 0.6, width: 5, height: size * 0.6)), with: .color(Paint.trunk))
        c.fill(Path(ellipseIn: CGRect(x: -size / 2, y: -size * 1.4, width: size, height: size)), with: .color(color))
    }

    private func pine(_ at: CGPoint, _ size: CGFloat, sway: Double, snowy: Bool = false) {
        let c = swaying(at, sway, 1.6)
        c.fill(Path(CGRect(x: -2.5, y: -size * 0.2, width: 5, height: size * 0.2)), with: .color(Paint.trunk))
        for i in 0..<3 {
            let base = -size * (0.15 + 0.25 * CGFloat(i)), half = size * (0.3 - 0.06 * CGFloat(i)), tip = base - size * 0.38
            c.fill(poly([CGPoint(x: 0, y: tip), CGPoint(x: half, y: base), CGPoint(x: -half, y: base)]), with: .color(Paint.pine))
            if snowy { c.fill(poly([CGPoint(x: 0, y: tip), CGPoint(x: half * 0.4, y: tip + size * 0.15), CGPoint(x: -half * 0.4, y: tip + size * 0.15)]), with: .color(Paint.peak)) }
        }
    }

    private func palm(_ at: CGPoint, _ size: CGFloat) {
        let c = swaying(at, 0, 3)
        var trunk = Path(); trunk.move(to: .zero); trunk.addQuadCurve(to: CGPoint(x: 8 * side, y: -size), control: CGPoint(x: -8 * side, y: -size * 0.5))
        c.stroke(trunk, with: .color(Paint.trunk), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        for angle in [-170.0, -130, -80, -40, -5] {
            let a = angle * .pi / 180, top = CGPoint(x: 8 * side, y: -size), reach = size * 0.46
            var leaf = Path(); leaf.move(to: top)
            leaf.addQuadCurve(to: CGPoint(x: top.x + cos(a) * reach, y: top.y + sin(a) * reach * 0.5 + 14), control: CGPoint(x: top.x + cos(a) * reach * 0.6, y: top.y + sin(a) * reach * 0.8 - 8))
            c.stroke(leaf, with: .color(Paint.pine), style: StrokeStyle(lineWidth: 7, lineCap: .round))
        }
    }

    private func parasol(_ at: CGPoint) {
        let c = swaying(at, 2, 1.5)
        c.fill(Path(CGRect(x: -1.5, y: -34, width: 3, height: 34)), with: .color(Paint.trunk))
        var top = Path(); top.addArc(center: CGPoint(x: 0, y: -32), radius: 24, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false); top.closeSubpath()
        c.fill(top, with: .color(Paint.red))
        var stripe = Path(); stripe.move(to: CGPoint(x: -8, y: -32)); stripe.addQuadCurve(to: CGPoint(x: 0, y: -56), control: CGPoint(x: -8, y: -48)); stripe.addQuadCurve(to: CGPoint(x: 8, y: -32), control: CGPoint(x: 8, y: -48))
        c.fill(stripe, with: .color(Paint.foam))
    }

    private func boat(_ at: CGPoint, tilt: Double) {
        var c = canvas
        c.translateBy(x: at.x, y: at.y); c.rotate(by: .degrees(tilt))
        c.fill(poly([CGPoint(x: -20, y: 0), CGPoint(x: 22, y: 0), CGPoint(x: 14, y: 11), CGPoint(x: -14, y: 11)]), with: .color(Paint.ink))
        c.fill(poly([CGPoint(x: 1, y: -40), CGPoint(x: 1, y: -3), CGPoint(x: 21, y: -3)]), with: .color(Paint.foam))
        c.fill(poly([CGPoint(x: -2, y: -34), CGPoint(x: -2, y: -3), CGPoint(x: -16, y: -3)]), with: .color(Paint.sun))
    }

    private func windmill(_ at: CGPoint) {
        var c = canvas
        c.translateBy(x: at.x, y: at.y)
        c.fill(poly([CGPoint(x: -7, y: -36), CGPoint(x: 7, y: -36), CGPoint(x: 11, y: 14), CGPoint(x: -11, y: 14)]), with: .color(Paint.foam))
        c.translateBy(x: 0, y: -34); c.rotate(by: .radians(t * 0.9))
        for _ in 0..<4 { c.rotate(by: .degrees(90)); c.fill(Path(roundedRect: CGRect(x: -2, y: -28, width: 8, height: 27), cornerRadius: 2), with: .color(Paint.ink)) }
        c.fill(Path(ellipseIn: CGRect(x: -4, y: -4, width: 8, height: 8)), with: .color(Paint.sun))
    }

    private func cactus(_ at: CGPoint, _ size: CGFloat) {
        var path = Path(); path.move(to: .zero); path.addLine(to: CGPoint(x: 0, y: -size))
        path.move(to: CGPoint(x: 0, y: -size * 0.35)); path.addLines([CGPoint(x: 0, y: -size * 0.35), CGPoint(x: size * 0.3, y: -size * 0.35), CGPoint(x: size * 0.3, y: -size * 0.7)])
        path.addLines([CGPoint(x: 0, y: -size * 0.5), CGPoint(x: -size * 0.28, y: -size * 0.5), CGPoint(x: -size * 0.28, y: -size * 0.78)])
        canvas.stroke(path.offsetBy(dx: at.x, dy: at.y), with: .color(Paint.pine), style: StrokeStyle(lineWidth: size * 0.19, lineCap: .round, lineJoin: .round))
    }

    private func snowman(_ at: CGPoint) {
        for (y, r) in [(-13.0, 15.0), (-35, 11)] { canvas.fill(Path(ellipseIn: CGRect(x: at.x - r, y: at.y + y - r, width: r * 2, height: r * 2)), with: .color(Paint.peak)) }
        canvas.fill(poly([CGPoint(x: at.x, y: at.y - 37), CGPoint(x: at.x - 13 * side, y: at.y - 34), CGPoint(x: at.x, y: at.y - 32)]), with: .color(Paint.red))
        canvas.fill(Path(roundedRect: CGRect(x: at.x - 11, y: at.y - 28, width: 22, height: 5), cornerRadius: 2.5), with: .color(Paint.red))
    }

    private func tuft(_ at: CGPoint) {
        let c = swaying(at, Double(at.x), 6)
        for lean in [-4.0, 0, 4] { c.stroke(Path { $0.move(to: .zero); $0.addLine(to: CGPoint(x: lean, y: -9)) }, with: .color(Paint.leaf), style: StrokeStyle(lineWidth: 2, lineCap: .round)) }
    }

    private func cloud(speed: CGFloat, y: CGFloat, size: CGFloat, start: CGFloat = 0) {
        let x = wrap(CGFloat(t) * speed + (start + random(2)) * w, w + 140) - 70
        var path = Path()
        for (dx, dy, r) in [(-22.0, 0.0, 11.0), (-6, -6, 15), (14, -3, 13), (28, 2, 9)] { path.addEllipse(in: CGRect(x: x + (dx - r) * size, y: y + (dy - r) * size, width: r * 2 * size, height: r * 2 * size)) }
        path.addRoundedRect(in: CGRect(x: x - 32 * size, y: y, width: 68 * size, height: 11 * size), cornerSize: CGSize(width: 5, height: 5))
        canvas.fill(path, with: .color(Paint.cloud))
    }

    private func birds(y: CGFloat) {
        for i in 0..<3 {
            let x = wrap(CGFloat(t) * 22 + random(4) * w - CGFloat(i) * 20, w + 160) - 60, flap = sin(t * 7 + Double(i)) * 4, at = y + CGFloat(i % 2) * 9
            canvas.stroke(Path { $0.move(to: CGPoint(x: x - 7, y: at - flap)); $0.addQuadCurve(to: CGPoint(x: x, y: at), control: CGPoint(x: x - 3, y: at - 4)); $0.addQuadCurve(to: CGPoint(x: x + 7, y: at - flap), control: CGPoint(x: x + 3, y: at - 4)) },
                          with: .color(Paint.ink), style: StrokeStyle(lineWidth: 2, lineCap: .round))
        }
    }
}
