import SwiftUI

/// Lasso's colours: a clear sky, navy rope and a bit of sun. Named by what they're for.
enum Theme {
    /// Behind everything.
    static let ground = shade(0xC3DCF4, 0x0C1636)
    static let card = shade(0xF5FAFF, 0x192752)
    static let ink = shade(0x12235C, 0xEAF3FF)
    static let quiet = shade(0x35467A, 0xAFBFE0)
    /// The rope.
    static let line = shade(0x12235C, 0xA9CDF2)
    /// Main buttons and anything ticked, with `onBrand` on top.
    static let brand = shade(0x12235C, 0xA9CDF2)
    static let onBrand = shade(0xF5FAFF, 0x0C1636)
    /// Coloured text and icons on `ground` or `card`.
    static let accent = shade(0x1E3FA8, 0xA9CDF2)
    /// The one warm colour, always with `onSun` on top.
    static let sun = shade(0xFFE27A, 0xFFD95E)
    static let onSun = shade(0x12235C, 0x0C1636)
    /// Full-screen pages where a photo needs the attention.
    static let deep = shade(0x12235C, 0x081028)
    static let onDeep = shade(0xF5FAFF, 0xEAF3FF)
    static let ringOnDeep = shade(0xC3DCF4, 0xA9CDF2)

    static func shade(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { traits in
            let hex = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(red: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }

    static func display(_ style: Font.TextStyle) -> Font { .system(style, weight: .black) }

    /// Titles in the bar at the top can only be styled this way.
    @MainActor static func styleTitles() {
        let base = UIFont.preferredFont(forTextStyle: .headline)
        let font = UIFont.systemFont(ofSize: base.pointSize, weight: .black)
        UINavigationBar.appearance().titleTextAttributes = [.font: font, .foregroundColor: UIColor(ink)]
    }
}

struct BigButton: ButtonStyle {
    enum Kind { case main, onHeader, onDeep, outline, soft }
    var kind = Kind.main
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(.body, weight: .heavy))
            .lineLimit(1).minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 12)
            .foregroundStyle(colors.text)
            .background(colors.fill, in: Capsule())
            .opacity(isEnabled ? 1 : 0.4)
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.snappy(duration: 0.15), value: configuration.isPressed)
    }

    private var colors: (text: Color, fill: Color) {
        switch kind {
        case .main: (Theme.onBrand, Theme.brand)
        case .onHeader: (Theme.onSun, Theme.sun)
        case .onDeep: (Theme.deep, Theme.onDeep)
        case .outline: (Theme.onDeep, Theme.onDeep.opacity(0.16))
        case .soft: (Theme.accent, Theme.accent.opacity(0.13))
        }
    }
}

extension View {
    func cardStyle(padding: CGFloat = 18) -> some View {
        self.padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: UnevenRoundedRectangle(topLeadingRadius: 30, bottomLeadingRadius: 22, bottomTrailingRadius: 34, topTrailingRadius: 24))
    }

    func groundStyle() -> some View {
        foregroundStyle(Theme.ink).background(Theme.ground.ignoresSafeArea())
    }
}

extension View {
    /// The coloured block at the top of a page. The colour carries on above it, so pulling down shows no gap.
    func headerStyle(_ color: Color = Theme.ground, text: Color = Theme.ink) -> some View {
        foregroundStyle(text)
            .padding(.horizontal, 20).padding(.top, 62).padding(.bottom, color == Theme.ground ? 8 : 24)
            .frame(maxWidth: .infinity)
            .background { UnevenRoundedRectangle(bottomLeadingRadius: 36, bottomTrailingRadius: 36).fill(color).padding(.top, -1000) }
    }

    /// For the scrolling page that `headerStyle` is on. The header's colour always stays behind the
    /// clock, in place of the blur iOS adds there, so the page underneath never shows through.
    func headerPage(_ color: Color = Theme.ground) -> some View {
        ignoresSafeArea(edges: .top)
            .hidesTopBlur()
            .overlay(alignment: .top) {
                Color.clear.frame(height: 0).background(color, ignoresSafeAreaEdges: .top).allowsHitTesting(false)
            }
    }

    @ViewBuilder private func hidesTopBlur() -> some View {
        if #available(iOS 26, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
    }
}

/// A picture with its name and a count over the bottom of it.
struct CoverTile: View {
    let assetID: String
    let title: String
    var subtitle: String?
    let count: Int
    var ratio: CGFloat = 1

    var body: some View {
        Theme.quiet.opacity(0.2)
            .aspectRatio(ratio, contentMode: .fit)
            .overlay { AssetThumbnail(assetID: assetID, side: ratio > 1.3 ? 1200 : 700) }
            .overlay { LinearGradient(colors: [.clear, .black.opacity(0.7)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(Theme.display(.title3)).lineLimit(2).minimumScaleFactor(0.8)
                    Text([count.of("item"), subtitle].compactMap { $0 }.joined(separator: " · ")).lineLimit(1).minimumScaleFactor(0.8).font(.footnote.weight(.semibold)).opacity(0.9)
                }
                .foregroundStyle(.white).multilineTextAlignment(.leading).padding(14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 24))
            .contentShape(RoundedRectangle(cornerRadius: 24))
            .accessibilityElement()
            .accessibilityLabel("\(title), \(count)")
            .accessibilityAddTraits(.isButton)
    }
}

/// The title block for tabs that don't have anything else at the top.
struct TitleHeader: View {
    let title: String
    let detail: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Theme.display(.largeTitle))
            Text(detail).font(.subheadline.weight(.semibold)).foregroundStyle(Theme.quiet)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .headerStyle()
    }
}

struct RoundIcon: View {
    let name: String
    var body: some View {
        Image(systemName: name).font(.subheadline.bold()).foregroundStyle(Theme.accent).frame(width: 44, height: 44)
            .background(Theme.accent.opacity(0.13), in: Circle())
    }
}

/// Shown wherever photos would be, if the app isn't allowed to see them.
struct NoAccess: View {
    @Environment(\.openURL) private var openURL

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle").font(.system(size: 44, weight: .bold)).foregroundStyle(Theme.accent).padding(.top, 10)
            Text("Lasso can't see your photos").font(Theme.display(.title2))
            Text("Open Settings, tap Photos, then choose Full Access.").font(.subheadline).foregroundStyle(Theme.quiet)
            Button("Open Settings") { if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) } }.buttonStyle(BigButton()).padding(.top, 4)
        }
        .multilineTextAlignment(.center).frame(maxWidth: .infinity).cardStyle()
    }
}

extension Int {
    /// Such as "1 file" or "1,204 files".
    func of(_ thing: String) -> String { "\(formatted()) \(thing)\(self == 1 ? "" : "s")" }
}
