import SwiftUI

/// Hand-drawn landmarks for well-known places.
enum Landmark: CaseIterable {
    case bigBen, eiffel, colosseum, leaningTower, liberty, skyneedle, pyramids, spires, sails, torii, mosque, suspensionBridge, archBridge
    case temple, windmill, tajMahal, castle, dome, gate, waterTowers, ferrisWheel, tram

    /// The one for this city. Nil if there isn't one, rather than a wrong one.
    init?(city: String) {
        guard let found = Self.cities[Self.plain(city)] else { return nil }
        self = found
    }

    /// The best one for a country: from the places you go most, or else the country's own.
    init?(country: Library.Country) {
        guard let found = country.places.lazy.compactMap({ Landmark(city: $0.city) }).first ?? Self.countries[Self.plain(country.name)] else { return nil }
        self = found
    }

    private static func plain(_ name: String) -> String { name.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en")) }

    private static let cities: [String: Landmark] = [
        "london": .bigBen, "westminster": .bigBen, "city of london": .bigBen,
        "paris": .eiffel, "blackpool": .eiffel, "tokyo": .eiffel, "minato": .eiffel,
        "rome": .colosseum, "verona": .colosseum, "nimes": .colosseum, "pisa": .leaningTower,
        "new york": .liberty, "new york city": .liberty, "manhattan": .liberty, "jersey city": .liberty,
        "dubai": .skyneedle, "berlin": .gate,
        "cairo": .pyramids, "giza": .pyramids, "al giza": .pyramids,
        "barcelona": .spires, "sydney": .sails,
        "kyoto": .torii, "hiroshima": .torii, "nara": .torii,
        "istanbul": .mosque, "abu dhabi": .mosque, "muscat": .mosque, "medina": .mosque, "mecca": .mosque, "makkah": .mosque, "jerusalem": .mosque, "karbala": .mosque, "najaf": .mosque,
        "baghdad": .mosque, "casablanca": .mosque, "san francisco": .suspensionBridge, "bristol": .suspensionBridge, "lisbon": .suspensionBridge,
        "newcastle upon tyne": .archBridge, "gateshead": .archBridge, "porto": .archBridge, "ironbridge": .archBridge,
        "athens": .temple, "agrigento": .temple, "amsterdam": .windmill, "zaandam": .windmill, "agra": .tajMahal,
        "edinburgh": .castle, "windsor": .castle, "cardiff": .castle, "conwy": .castle, "caernarfon": .castle, "warwick": .castle, "dover": .castle, "granada": .castle, "prague": .castle,
        "florence": .dome, "oxford": .dome, "vatican city": .dome, "washington": .dome, "marrakech": .gate, "marrakesh": .gate, "mumbai": .gate, "delhi": .gate, "new delhi": .gate,
        "kuwait city": .waterTowers, "vienna": .ferrisWheel, "singapore": .ferrisWheel, "santa monica": .ferrisWheel
    ]

    private static let countries: [String: Landmark] = [
        "united kingdom": .bigBen, "england": .bigBen, "scotland": .castle, "wales": .castle, "ireland": .castle, "france": .eiffel, "italy": .colosseum, "vatican city": .dome,
        "united states": .liberty, "united arab emirates": .skyneedle, "egypt": .pyramids, "spain": .spires, "australia": .sails, "japan": .torii,
        "turkey": .mosque, "turkiye": .mosque, "oman": .mosque, "saudi arabia": .mosque, "iraq": .mosque, "greece": .temple, "netherlands": .windmill, "india": .tajMahal,
        "czechia": .castle, "germany": .gate, "morocco": .gate, "kuwait": .waterTowers, "portugal": .tram, "austria": .ferrisWheel, "singapore": .ferrisWheel
    ]

    /// Drawn standing on `at`, up to `size` tall.
    func draw(in canvas: GraphicsContext, at: CGPoint, size: CGFloat, t: Double) {
        var c = canvas
        c.translateBy(x: at.x, y: at.y)
        c.scaleBy(x: size / 100, y: size / 100)
        Art(c: c, t: t).draw(self)
    }
}

/// A landmark by itself, standing still.
struct LandmarkIcon: View {
    let landmark: Landmark
    let size: CGFloat

    var body: some View {
        Canvas { canvas, box in
            landmark.draw(in: canvas, at: CGPoint(x: box.width / 2, y: box.height), size: box.height, t: 0)
        }
        .frame(width: size * 1.1, height: size)
        .accessibilityHidden(true)
    }
}

/// Everything here stands on y = 0 and is at most 100 tall and about 110 wide.
private struct Art {
    let c: GraphicsContext
    let t: Double

    private static let stone = Theme.shade(0xEBCF96, 0xD9BE88), shadow = Theme.shade(0xC99F5C, 0x9C7F4C), dark = Theme.shade(0x12235C, 0x0A1330)
    private static let white = Theme.shade(0xFFFFFF, 0xE6EFFC), grey = Theme.shade(0xB9C7E2, 0x8FA2CC), steel = Theme.shade(0x6379B0, 0x7F94CB)
    private static let copper = Theme.shade(0x68B298, 0x62A68E), red = Theme.shade(0xE2654C, 0xDB6B55), sun = Theme.shade(0xFFD23F, 0xFFD95E)
    private static let brown = Theme.shade(0x9A6A48, 0x8C6650), blue = Theme.shade(0x4FA3E3, 0x4C93D0)

    func draw(_ landmark: Landmark) {
        switch landmark {
        case .bigBen: var middle = c; middle.translateBy(x: 20, y: 0); Art(c: middle, t: t).bigBen()
        case .eiffel: eiffel()
        case .colosseum: colosseum()
        case .leaningTower: leaningTower()
        case .liberty: liberty()
        case .skyneedle: skyneedle()
        case .pyramids: pyramids()
        case .spires: spires()
        case .sails: sails()
        case .torii: torii()
        case .mosque: mosque()
        case .suspensionBridge: suspensionBridge()
        case .archBridge: archBridge()
        case .temple: temple()
        case .windmill: windmill()
        case .tajMahal: tajMahal()
        case .castle: castle()
        case .dome: dome()
        case .gate: gate()
        case .waterTowers: waterTowers()
        case .ferrisWheel: ferrisWheel()
        case .tram: tram()
        }
    }

    // MARK: Pieces

    private func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, _ corner: CGFloat = 0, in c: GraphicsContext? = nil) {
        (c ?? self.c).fill(Path(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerRadius: corner), with: .color(color))
    }
    private func shape(_ points: [(CGFloat, CGFloat)], _ color: Color, in c: GraphicsContext? = nil) {
        var path = Path(); path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) }); path.closeSubpath()
        (c ?? self.c).fill(path, with: .color(color))
    }
    private func circle(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) { c.fill(Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)), with: .color(color)) }
    private func line(_ points: [(CGFloat, CGFloat)], _ color: Color, _ width: CGFloat) {
        var path = Path(); path.addLines(points.map { CGPoint(x: $0.0, y: $0.1) })
        c.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
    }
    private func curve(_ from: (CGFloat, CGFloat), _ bend: (CGFloat, CGFloat), _ to: (CGFloat, CGFloat), _ color: Color, _ width: CGFloat) {
        var path = Path(); path.move(to: CGPoint(x: from.0, y: from.1)); path.addQuadCurve(to: CGPoint(x: to.0, y: to.1), control: CGPoint(x: bend.0, y: bend.1))
        c.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: width, lineCap: .round))
    }
    /// A doorway or window with a round top, standing on `y`.
    private func arch(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: Color, in c: GraphicsContext? = nil) {
        var path = Path()
        path.move(to: CGPoint(x: x - w / 2, y: y)); path.addLine(to: CGPoint(x: x - w / 2, y: y - h + w / 2))
        path.addArc(center: CGPoint(x: x, y: y - h + w / 2), radius: w / 2, startAngle: .degrees(180), endAngle: .degrees(0), clockwise: false)
        path.addLine(to: CGPoint(x: x + w / 2, y: y)); path.closeSubpath()
        (c ?? self.c).fill(path, with: .color(color))
    }
    /// An onion dome sitting on `y`.
    private func onion(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ color: Color) {
        var path = Path()
        path.move(to: CGPoint(x: x - r * 0.8, y: y))
        path.addCurve(to: CGPoint(x: x, y: y - r * 2), control1: CGPoint(x: x - r * 1.5, y: y - r * 1.1), control2: CGPoint(x: x - r * 0.3, y: y - r * 1.4))
        path.addCurve(to: CGPoint(x: x + r * 0.8, y: y), control1: CGPoint(x: x + r * 0.3, y: y - r * 1.4), control2: CGPoint(x: x + r * 1.5, y: y - r * 1.1))
        path.closeSubpath()
        c.fill(path, with: .color(color))
    }
    private func minaret(_ x: CGFloat, _ h: CGFloat, _ color: Color, tip: Color) {
        box(x - 3, -h, 6, h, color); box(x - 5, -h * 0.72, 10, 3, color); shape([(x - 4, -h), (x, -h - 13), (x + 4, -h)], tip)
    }

    // MARK: Landmarks

    private func bigBen() {
        // The Houses of Parliament behind it.
        box(-52, -26, 44, 26, Self.shadow); for i in 0..<5 { shape([(-52 + CGFloat(i) * 9, -26), (-49 + CGFloat(i) * 9, -34), (-46 + CGFloat(i) * 9, -26)], Self.shadow); box(-50 + CGFloat(i) * 9, -20, 4, 12, Self.sun, 1) }
        box(-11, -70, 22, 70, Self.stone); for x in [-6.5, -1, 4.5] { box(x, -44, 2, 38, Self.shadow) }
        box(-13, -73, 26, 24, Self.stone, 1); box(-13, -49, 26, 2.5, Self.shadow)
        circle(0, -61, 9.5, Self.dark); circle(0, -61, 8, Self.white)
        // It tells the right time.
        let now = Calendar.current.dateComponents([.hour, .minute], from: .now), minute = Double(now.minute ?? 0), hour = Double((now.hour ?? 0) % 12) + minute / 60
        for (turn, length, width) in [(hour / 12, 4.4, 1.8), (minute / 60, 6.6, 1.2)] { let a = turn * 2 * .pi; line([(0, -61), (sin(a) * length, -61 - cos(a) * length)], Self.dark, width) }
        shape([(-13, -73), (-7, -84), (7, -84), (13, -73)], Self.steel); shape([(-6, -84), (0, -100), (6, -84)], Self.steel); box(-7, -85, 14, 2, Self.sun)
    }

    private func eiffel() {
        var legs = Path()
        for s in [-1.0, 1] { legs.move(to: CGPoint(x: s * 30, y: 0)); legs.addQuadCurve(to: CGPoint(x: s * 2, y: -88), control: CGPoint(x: s * 6, y: -34)); legs.addLine(to: CGPoint(x: 0, y: -88)); legs.addQuadCurve(to: CGPoint(x: s * 17, y: 0), control: CGPoint(x: s * 1, y: -30)); legs.closeSubpath() }
        c.fill(legs, with: .color(Self.brown))
        box(-19, -25, 38, 5, Self.brown, 1); box(-10.5, -48, 21, 4, Self.brown, 1); box(-4, -86, 8, 3, Self.brown, 1); box(-1, -100, 2, 14, Self.brown)
        curve((-15, -8), (0, -34), (15, -8), Self.brown, 2.5)
        for y in [-33.0, -56, -66, -76] { let w = y > -40 ? 10.0 : y > -60 ? 5.5 : 3.5; line([(-w, y), (w, y - 7)], Self.shadow, 1.4); line([(w, y), (-w, y - 7)], Self.shadow, 1.4) }
        if sin(t * 2) > 0 { circle(0, -100, 2.4, Self.sun) }
    }

    private func colosseum() {
        shape([(-50, 0), (-50, -46), (-20, -54), (14, -54), (22, -40), (36, -38), (40, -26), (50, -24), (50, 0)], Self.stone)
        for (row, count) in [(0, 8), (1, 7), (2, 5)] { for i in 0..<count { arch(-43 + CGFloat(i) * 12.3, -4 - CGFloat(row) * 16, 7, 11, Self.shadow) } }
        for y in [-17.0, -33] { box(-50, y, y > -20 ? 100 : 87, 1.6, Self.shadow) }
    }

    private func leaningTower() {
        var lean = c; lean.rotate(by: .degrees(7))
        box(-13, -80, 26, 80, Self.white, 1, in: lean)
        for row in 0..<6 { let y = -CGFloat(row) * 13; box(-14.5, y - 13, 29, 2, Self.grey, in: lean); for i in 0..<5 { arch(-10 + CGFloat(i) * 5, y - 1, 3, 9, Self.grey, in: lean) } }
        box(-9, -94, 18, 14, Self.white, 1, in: lean); for x in [-5.0, 0, 5] { arch(x, -82, 3, 9, Self.grey, in: lean) }; box(-10, -96, 20, 2.5, Self.grey, in: lean)
    }

    private func liberty() {
        box(-20, -10, 40, 10, Self.stone, 1); shape([(-14, -10), (-10, -36), (10, -36), (14, -10)], Self.stone); box(-11.5, -37, 23, 3, Self.shadow)
        shape([(-9, -37), (-6, -68), (6, -68), (10, -37)], Self.copper)
        line([(5, -66), (12, -80), (12, -90)], Self.copper, 4.5); box(9, -91, 6, 3, Self.sun); circle(12, -95 + sin(t * 5) * 0.6, 3.6, Self.sun) // torch
        line([(-6, -64), (-9, -54), (-4, -52)], Self.copper, 4); box(-10, -58, 5, 9, Self.white, 1)
        circle(0, -73, 5, Self.copper); for a in stride(from: -60.0, through: 60, by: 24) { let r = a * .pi / 180; line([(sin(r) * 5, -75 - cos(r) * 3), (sin(r) * 11, -75 - cos(r) * 9)], Self.copper, 1.5) }
        for x in [-3.0, 2] { line([(x, -62), (x * 1.6, -40)], Theme.shade(0x4C957C, 0x47816E), 1.2) }
    }

    private func skyneedle() {
        for (x, h) in [(-34.0, 30.0), (-22, 42), (20, 36), (32, 26)] { box(x - 5, -h, 10, h, Self.steel, 1) }
        for (w, h) in [(20.0, 34.0), (15, 54), (10, 72), (5, 88)] { box(-w / 2, -h, w, h, Self.grey, 1.5) }
        box(-0.8, -100, 1.6, 14, Self.grey)
        for i in 0..<9 where sin(t * 1.5 + Double(i) * 2) > -0.4 { box(-1, -10 - CGFloat(i) * 8, 2, 4, Self.sun, 0.5) }
    }

    private func pyramids() {
        for (x, h, w) in [(28.0, 42.0, 30.0), (-10, 70, 46), (44, 24, 16)] {
            shape([(x - w, 0), (x, -h), (x + w, 0)], Self.stone); shape([(x, -h), (x + w, 0), (x + w * 0.25, 0)], Self.shadow)
        }
    }

    private func spires() {
        for (x, h) in [(-22.0, 74.0), (-8, 94), (8, 94), (22, 74)] {
            shape([(x - 6.5, 0), (x - 5, -h * 0.6), (x, -h), (x + 5, -h * 0.6), (x + 6.5, 0)], Self.stone); circle(x, -h, 2.4, Self.sun)
            for i in 0..<4 { box(x - 1.2, -h * 0.74 + CGFloat(i) * 9, 2.4, 5, Self.shadow, 1) }
        }
        shape([(-26, 0), (-26, -24), (0, -40), (26, -24), (26, 0)], Self.shadow); arch(0, 0, 13, 22, Self.dark); circle(0, -28, 4, Self.blue)
    }

    private func sails() {
        box(-54, -9, 108, 9, Self.shadow, 2)
        for (x, h, w) in [(-40.0, 30.0, 24.0), (-24, 44, 30), (-4, 58, 36), (46, 26, -22), (34, 38, -28)] {
            var sail = Path(); sail.move(to: CGPoint(x: x, y: -9)); sail.addQuadCurve(to: CGPoint(x: x + w, y: -h - 6), control: CGPoint(x: x + w * 0.1, y: -h * 0.85))
            sail.addQuadCurve(to: CGPoint(x: x + w * 0.85, y: -9), control: CGPoint(x: x + w * 1.05, y: -h * 0.45)); sail.closeSubpath()
            c.fill(sail, with: .color(Self.white)); c.stroke(sail, with: .color(Self.grey), lineWidth: 1.5)
        }
    }

    private func torii() {
        for x in [-26.0, 26] { shape([(x - 4.5, 0), (x - 3.5, -66), (x + 3.5, -66), (x + 4.5, 0)], Self.red); box(x - 6, -6, 12, 6, Self.dark, 1) }
        box(-37, -54, 74, 6, Self.red, 1); box(-3, -66, 6, 13, Self.red)
        var top = Path(); top.move(to: CGPoint(x: -48, y: -82)); top.addQuadCurve(to: CGPoint(x: 48, y: -82), control: CGPoint(x: 0, y: -70)); top.addLine(to: CGPoint(x: 44, y: -68)); top.addQuadCurve(to: CGPoint(x: -44, y: -68), control: CGPoint(x: 0, y: -62)); top.closeSubpath()
        c.fill(top, with: .color(Self.red)); curve((-49, -83), (0, -71), (49, -83), Self.dark, 4)
    }

    private func mosque() {
        minaret(-44, 78, Self.white, tip: Self.steel); minaret(44, 78, Self.white, tip: Self.steel)
        box(-34, -28, 68, 28, Self.white, 1); for x in [-24.0, 24] { onion(x, -28, 9, Self.steel) }
        box(-17, -36, 34, 10, Self.white); onion(0, -35, 19, Self.steel); box(-0.8, -82, 1.6, 9, Self.sun); circle(0, -83, 2.6, Self.sun)
        for x in [-26.0, -14, 14, 26] { arch(x, 0, 7, 16, Self.blue) }; arch(0, 0, 11, 23, Self.blue)
    }

    private func suspensionBridge() {
        for x in [-28.0, 28] { box(x - 4, -78, 8, 78, Self.red, 1); box(x - 5.5, -80, 11, 4, Self.red, 1) }
        curve((-28, -76), (0, -4), (28, -76), Self.red, 2.4); curve((-28, -76), (-42, -30), (-55, -24), Self.red, 2.4); curve((28, -76), (42, -30), (55, -24), Self.red, 2.4)
        for i in 1..<8 { let x = -28 + CGFloat(i) * 7, u = (x + 28) / 56, y = -76 * (1 - 2 * u * (1 - u)) - 8 * u * (1 - u); line([(x, y), (x, -20)], Self.red, 1) }
        box(-55, -22, 110, 5, Self.red, 1)
    }

    private func archBridge() {
        for x in [-46.0, 46] { box(x - 6, -44, 12, 44, Self.stone, 1) }
        curve((-40, -10), (0, -120), (40, -10), Self.copper, 4.5); curve((-40, -4), (0, -100), (40, -4), Self.copper, 2.5)
        for i in 1..<10 { let x = -40 + CGFloat(i) * 8, u = (x + 40) / 80, y = -10 - 220 * u * (1 - u); line([(x, y), (x, -24)], Self.copper, 1.2) }
        box(-55, -26, 110, 5, Self.copper, 1)
    }

    private func temple() {
        box(-48, -5, 96, 5, Self.shadow); box(-44, -9, 88, 4, Self.stone)
        for i in 0..<8 { box(-41 + CGFloat(i) * 10.9, -44, 6, 35, Self.stone, 1); box(-39 + CGFloat(i) * 10.9, -42, 1.4, 32, Self.shadow) }
        box(-45, -51, 90, 7, Self.stone); box(-45, -45, 90, 1.5, Self.shadow); shape([(-47, -51), (0, -69), (47, -51)], Self.stone); shape([(-30, -53.5), (0, -65), (30, -53.5)], Self.shadow)
    }

    private func windmill() {
        shape([(-15, 0), (-9, -54), (9, -54), (15, 0)], Self.brown); shape([(-10, -53), (0, -68), (10, -53)], Self.dark); box(-19, -20, 38, 3, Self.white); arch(0, 0, 8, 14, Self.white)
        for y in [-44.0, -30] { box(-3, y, 6, 7, Self.white, 1) }
        for i in 0..<4 {
            var sail = c; sail.translateBy(x: 0, y: -57); sail.rotate(by: .radians(t * 0.7 + Double(i) * .pi / 2 + 0.6))
            box(-1, -41, 2, 41, Self.dark, in: sail); box(1, -40, 8, 30, Self.white, 1, in: sail); for y in [-32.0, -24, -16] { box(1, y, 8, 1, Self.grey, in: sail) }
        }
        circle(0, -57, 3, Self.sun)
    }

    private func tajMahal() {
        box(-52, -6, 104, 6, Self.grey, 1); for x in [-47.0, 47] { minaret(x, 62, Self.white, tip: Self.grey) }
        box(-32, -40, 64, 34, Self.white, 1); for x in [-21.0, 21] { onion(x, -40, 7.5, Self.white); arch(x, -24, 7, 12, Self.grey); arch(x, -8, 7, 12, Self.grey) }
        box(-12, -46, 24, 40, Self.white); arch(0, -6, 15, 31, Self.grey); arch(0, -6, 7, 17, Self.dark); box(-13, -52, 26, 7, Self.white); onion(0, -51, 17, Self.white); box(-0.8, -92, 1.6, 9, Self.sun)
        curve((-14, -52), (0, -49), (14, -52), Self.grey, 1.4)
    }

    private func castle() {
        // On its rock.
        shape([(-55, 0), (-46, -20), (-30, -28), (30, -30), (44, -18), (55, 0)], Self.steel); shape([(-10, 0), (0, -29), (30, -30), (44, -18), (55, 0)], Theme.shade(0x4F639A, 0x6478AE))
        for (x, w, h) in [(-22.0, 18.0, 34.0), (22, 16, 28), (0, 28, 24)] {
            box(x - w / 2, -27 - h, w, h, Self.stone); for i in 0..<3 { box(x - w / 2 + CGFloat(i) * (w - w / 5) / 2, -31 - h, w / 5, 5, Self.stone) }
            box(x - 1.5, -27 - h + 9, 3, 7, Self.dark, 1)
        }
        arch(0, -27, 9, 14, Self.dark); line([(-22, -64), (-22, -88)], Self.dark, 1.6)
        let wave = sin(t * 3) * 2; var flag = Path(); flag.move(to: CGPoint(x: -22, y: -88)); flag.addQuadCurve(to: CGPoint(x: -3, y: -86 + wave), control: CGPoint(x: -13, y: -92 - wave)); flag.addLine(to: CGPoint(x: -3, y: -76 + wave)); flag.addQuadCurve(to: CGPoint(x: -22, y: -77), control: CGPoint(x: -13, y: -81 - wave)); flag.closeSubpath()
        c.fill(flag, with: .color(Self.blue))
    }

    private func dome() {
        box(-42, -26, 84, 26, Self.stone, 1); for i in 0..<7 where i != 3 { arch(-34 + CGFloat(i) * 11.3, -5, 6, 14, Self.shadow) }
        box(-24, -42, 48, 17, Self.stone); for i in 0..<6 { box(-20 + CGFloat(i) * 7.4, -39, 3, 11, Self.shadow, 1) }
        var top = Path(); top.move(to: CGPoint(x: -23, y: -42)); top.addCurve(to: CGPoint(x: 23, y: -42), control1: CGPoint(x: -20, y: -92), control2: CGPoint(x: 20, y: -92)); top.closeSubpath()
        c.fill(top, with: .color(Self.red)); for x in [-9.0, 9] { curve((x * 1.3, -42), (x * 1.2, -66), (x * 0.3, -78), Self.white, 1.4) }
        box(-4, -88, 8, 10, Self.white, 1); shape([(-5, -88), (0, -98), (5, -88)], Self.red); arch(0, 0, 11, 19, Self.dark)
    }

    private func gate() {
        box(-40, -62, 80, 62, Self.stone, 1); arch(0, 0, 26, 46, Self.dark); for x in [-28.0, 28] { arch(x, 0, 12, 26, Self.dark); circle(x, -38, 4, Self.shadow) }
        box(-43, -66, 86, 5, Self.shadow, 1); box(-30, -76, 60, 11, Self.stone, 1); box(-32, -78, 64, 3, Self.shadow, 1); box(-40, -53, 80, 1.6, Self.shadow)
    }

    private func waterTowers() {
        for (x, h, ball) in [(-16.0, 98.0, 13.0), (18, 78, 11)] {
            shape([(x - 5, 0), (x - 1, -h), (x + 1, -h), (x + 5, 0)], Self.white); circle(x, -h * 0.56, ball, Self.blue)
            for (dx, dy) in [(-5.0, -4.0), (4, -5), (0, 3), (-7, 3), (7, 3)] { circle(x + dx, -h * 0.56 + dy, 1.7, Self.white) }
        }
        circle(-16, -80, 5.5, Self.blue); shape([(39, 0), (43, -60), (47, 0)], Self.white)
    }

    private func ferrisWheel() {
        line([(-22, 0), (0, -52), (22, 0)], Self.steel, 4)
        c.stroke(Path(ellipseIn: CGRect(x: -40, y: -92, width: 80, height: 80)), with: .color(Self.white), lineWidth: 3.5)
        for i in 0..<12 { let a = Double(i) * .pi / 6 + t * 0.15; line([(0, -52), (cos(a) * 40, -52 + sin(a) * 40)], Self.grey, 1); circle(cos(a) * 42, -52 + sin(a) * 42, 4, i.isMultiple(of: 2) ? Self.red : Self.blue) }
        circle(0, -52, 4.5, Self.steel)
    }

    private func tram() {
        line([(-55, -4), (55, -4)], Self.dark, 2); line([(-50, -78), (50, -78)], Self.dark, 1.2); line([(0, -58), (8, -78)], Self.dark, 2)
        box(-38, -54, 76, 46, Self.sun, 6); box(-40, -58, 80, 7, Self.white, 3); box(-38, -26, 76, 4, Self.white)
        for i in 0..<5 { box(-33 + CGFloat(i) * 13.6, -47, 11, 17, Self.dark, 2) }; for x in [-20.0, 20] { circle(x, -7, 7, Self.dark); circle(x, -7, 3, Self.grey) }; circle(35, -18, 3, Self.white)
    }
}
