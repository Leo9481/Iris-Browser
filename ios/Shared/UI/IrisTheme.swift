import Observation
import SwiftUI
import UIKit

// MARK: - Themes

/// The app's colour themes. Iris Twilight is the default; Classic keeps the
/// grey look the app had before 3.0, with its monochrome icons.
enum AppTheme: String, CaseIterable, Identifiable {
    case irisTwilight
    case midnightOrchid
    case amethystVelvet
    case classic

    static let storageKey = "appTheme"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .irisTwilight: String(localized: "Iris Twilight")
        case .midnightOrchid: String(localized: "Midnight + Orchid")
        case .amethystVelvet: String(localized: "Amethyst Velvet")
        case .classic: String(localized: "Classic")
        }
    }

    var isClassic: Bool { self == .classic }

    func tokens(_ scheme: ColorScheme) -> ThemeTokens {
        let dark = scheme == .dark
        switch self {
        case .irisTwilight:
            return dark
                ? ThemeTokens(
                    background: .hex(0x110B19), paper: .hex(0x140E1E), sheet: .hex(0x160F21),
                    lift: .white.opacity(0.065), liftStrong: .white.opacity(0.10),
                    dock: .hex(0x221632, 0.78), rim: .hex(0xE0BEFF, 0.13), rimTop: .hex(0xF2D8FF, 0.24),
                    separator: .hex(0xE0BEFF, 0.08), ink: .hex(0xF6F0FB),
                    accent: .hex(0xB87BFF), accent2: .hex(0xE6699B), accentSoft: .hex(0xB87BFF, 0.20),
                    aura: [.hex(0xA844B2, 0.28), .hex(0x4A56D6, 0.24), .hex(0xD64886, 0.16)])
                : ThemeTokens(
                    background: .hex(0xF7F3FB), paper: .hex(0xF1EAF8), sheet: .hex(0xF8F4FC),
                    lift: .black.opacity(0.045), liftStrong: .black.opacity(0.065),
                    dock: .white.opacity(0.82), rim: .hex(0x52267A, 0.10), rimTop: .white.opacity(0.7),
                    separator: .hex(0x52267A, 0.08), ink: .hex(0x22182D),
                    accent: .hex(0x7C3AED), accent2: .hex(0xDB2777), accentSoft: .hex(0x7C3AED, 0.12),
                    aura: [.hex(0xA844B2, 0.12), .hex(0x4A56D6, 0.10), .hex(0xD64886, 0.08)])
        case .midnightOrchid:
            return dark
                ? ThemeTokens(
                    background: .hex(0x111015), paper: .hex(0x14131A), sheet: .hex(0x16141C),
                    lift: .white.opacity(0.055), liftStrong: .white.opacity(0.09),
                    dock: .hex(0x1C1A24, 0.84), rim: .white.opacity(0.09), rimTop: .hex(0xE6CEFF, 0.18),
                    separator: .white.opacity(0.07), ink: .hex(0xF4F3F8),
                    accent: .hex(0xC084FC), accent2: .hex(0xF472B6), accentSoft: .hex(0xC084FC, 0.17),
                    aura: [.hex(0x9A5CF6, 0.16), .hex(0x6366F1, 0.12), .hex(0xE86B9A, 0.08)])
                : ThemeTokens(
                    background: .hex(0xF6F6F9), paper: .hex(0xEFEFF5), sheet: .hex(0xF8F8FB),
                    lift: .black.opacity(0.045), liftStrong: .black.opacity(0.065),
                    dock: .white.opacity(0.85), rim: .black.opacity(0.08), rimTop: .white.opacity(0.7),
                    separator: .black.opacity(0.07), ink: .hex(0x1D1B24),
                    accent: .hex(0x7E22CE), accent2: .hex(0xDB2777), accentSoft: .hex(0x7E22CE, 0.11),
                    aura: [.hex(0x9A5CF6, 0.07), .hex(0x6366F1, 0.06), .hex(0xE86B9A, 0.04)])
        case .amethystVelvet:
            return dark
                ? ThemeTokens(
                    background: .hex(0x180D24), paper: .hex(0x1C102B), sheet: .hex(0x1E112D),
                    lift: .hex(0xFFEEFF, 0.075), liftStrong: .hex(0xFFEEFF, 0.12),
                    dock: .hex(0x2D1842, 0.76), rim: .hex(0xF2C6FF, 0.16), rimTop: .hex(0xFFE0FF, 0.28),
                    separator: .hex(0xF2C6FF, 0.09), ink: .hex(0xFBF4FF),
                    accent: .hex(0xD287FF), accent2: .hex(0xFF6EA8), accentSoft: .hex(0xD287FF, 0.22),
                    aura: [.hex(0xCE46A8, 0.34), .hex(0x6048E8, 0.28), .hex(0xEC6284, 0.22)])
                : ThemeTokens(
                    background: .hex(0xFAF2FB), paper: .hex(0xF5E8F8), sheet: .hex(0xFBF4FC),
                    lift: .hex(0x3A104E, 0.05), liftStrong: .hex(0x3A104E, 0.075),
                    dock: .hex(0xFFF8FF, 0.82), rim: .hex(0x6E1F82, 0.11), rimTop: .white.opacity(0.75),
                    separator: .hex(0x6E1F82, 0.09), ink: .hex(0x281433),
                    accent: .hex(0x9333EA), accent2: .hex(0xE11D74), accentSoft: .hex(0x9333EA, 0.14),
                    aura: [.hex(0xCE46A8, 0.14), .hex(0x6048E8, 0.12), .hex(0xEC6284, 0.10)])
        case .classic:
            // The look from before 3.0, value for value.
            return dark
                ? ThemeTokens(
                    background: .hex(0x1F1F1F), paper: .hex(0x1F1F1F), sheet: .hex(0x1F1F1F),
                    lift: .white.opacity(0.07), liftStrong: .white.opacity(0.11),
                    dock: .hex(0x2E2E2E, 0.88), rim: .black.opacity(Palette.rimOpacity), rimTop: .clear,
                    separator: .hex(0xF3ECE6, 0.15), ink: .hex(0xF3ECE6),
                    accent: .hex(0xA3CCC6), accent2: .hex(0xA3CCC6), accentSoft: .white.opacity(0.10),
                    aura: [])
                : ThemeTokens(
                    background: .hex(0xFAF7F1), paper: .hex(0xF3ECE6), sheet: .hex(0xFAF7F1),
                    lift: .black.opacity(0.06), liftStrong: .black.opacity(0.08),
                    dock: .white.opacity(0.88), rim: .black.opacity(Palette.rimOpacity), rimTop: .clear,
                    separator: .hex(0x2E2E2E, 0.15), ink: .hex(0x2E2E2E),
                    accent: .hex(0x264540), accent2: .hex(0x264540), accentSoft: .black.opacity(0.07),
                    aura: [])
        }
    }
}

/// One theme's colours in one appearance.
struct ThemeTokens {
    let background: Color
    let paper: Color
    let sheet: Color
    let lift: Color
    /// A slightly stronger lift, for value pills inside a card.
    let liftStrong: Color
    let dock: Color
    /// The card stroke, and the brighter line along its top edge.
    let rim: Color
    let rimTop: Color
    let separator: Color
    let ink: Color
    let accent: Color
    let accent2: Color
    /// The accent as a soft fill: selected tiles, count pills.
    let accentSoft: Color
    /// The three soft glows behind a screen. Empty for Classic.
    let aura: [Color]
}

/// The chosen theme. Views that read it through `Palette` redraw when it
/// changes: Observation tracks the read wherever it happens in a body.
/// Kept in the App Group, so the share sheet draws the same theme.
@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    var theme: AppTheme {
        didSet { AppGroup.defaults.set(theme.rawValue, forKey: AppTheme.storageKey) }
    }

    private init() {
        theme = AppGroup.defaults.string(forKey: AppTheme.storageKey)
            .flatMap(AppTheme.init(rawValue:)) ?? .irisTwilight
    }
}

extension Color {
    static func hex(_ value: UInt32, _ opacity: Double = 1) -> Color {
        Color(
            .sRGB,
            red: Double((value >> 16) & 0xFF) / 255,
            green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255,
            opacity: opacity
        )
    }

    /// This colour moved toward [other] by [amount] (0...1). iOS 17 has no
    /// `mix(with:)`, so it's done on the components.
    func blended(with other: Color, by amount: CGFloat) -> Color {
        var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0
        var r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
        guard UIColor(self).getRed(&r1, green: &g1, blue: &b1, alpha: &a1),
              UIColor(other).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
        else { return self }
        return Color(
            .sRGB,
            red: Double(r1 + (r2 - r1) * amount),
            green: Double(g1 + (g2 - g1) * amount),
            blue: Double(b1 + (b2 - b1) * amount),
            opacity: Double(a1)
        )
    }
}

/// The app-wide tint: the theme's accent. Classic keeps the system's.
struct ThemeTint: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content.tint(Palette.theme.isClassic ? nil : Palette.accent(scheme))
    }
}

// MARK: - Background

/// A screen's background: the theme's colour with three soft glows, still
/// gradients only. Classic, and Reduce Transparency, keep the flat colour.
struct IrisBackground: View {
    var sheet = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        let tokens = Palette.tokens(scheme)
        ZStack {
            sheet ? tokens.sheet : tokens.background
            if !reduceTransparency, tokens.aura.count == 3 {
                GeometryReader { proxy in
                    let reach = max(proxy.size.width, 1) * 0.85
                    ZStack {
                        RadialGradient(colors: [tokens.aura[0], .clear], center: UnitPoint(x: 0.14, y: 0.05), startRadius: 0, endRadius: reach)
                        RadialGradient(colors: [tokens.aura[1], .clear], center: UnitPoint(x: 0.92, y: 0.10), startRadius: 0, endRadius: reach)
                        RadialGradient(colors: [tokens.aura[2], .clear], center: UnitPoint(x: 0.80, y: 0.92), startRadius: 0, endRadius: reach * 0.9)
                    }
                }
                .opacity(sheet ? 0.75 : 1)
            }
        }
    }
}

// MARK: - Icon badges

/// A row's icon on a small tinted square, its colour picked by what it
/// shows. A switched-on row fills the square with its colour, so what's on
/// reads down a list at a glance. Classic draws the plain grey symbol.
struct IrisIconBadge: View {
    let systemName: String
    var tint: Color? = nil
    var isOn = false
    var side: CGFloat = 28

    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if Palette.theme.isClassic {
            Image(systemName: systemName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Palette.ink(scheme).opacity(0.6))
                .frame(width: 20, alignment: .center)
        } else {
            let color = tint ?? IrisIconBadge.tint(for: systemName, scheme: scheme)
            let shape = RoundedRectangle(cornerRadius: side * 0.27, style: .continuous)
            Image(systemName: systemName)
                .font(.system(size: side * 0.5, weight: .semibold))
                .foregroundStyle(isOn ? Color.white : glyph(color))
                .frame(width: side, height: side)
                .background(isOn ? color : color.opacity(0.18), in: shape)
                .overlay {
                    shape.strokeBorder(color.opacity(isOn ? 0 : 0.30), lineWidth: 0.75)
                }
                .animation(.easeOut(duration: 0.2), value: isOn)
                // Decoration: the row's text says what it is.
                .accessibilityHidden(true)
        }
    }

    /// The symbol on the soft square: lighter than the tint in Dark Mode,
    /// darker in Light Mode, so it holds contrast on either.
    private func glyph(_ color: Color) -> Color {
        scheme == .dark ? color.blended(with: .white, by: 0.45) : color.blended(with: .black, by: 0.2)
    }

    static let orchid = Color.hex(0xB87BFF)
    static let sky = Color.hex(0x60A5FA)
    static let indigo = Color.hex(0x6366F1)
    static let rose = Color.hex(0xE6699B)
    static let emerald = Color.hex(0x34D399)
    static let amber = Color.hex(0xFB923C)
    static let cyan = Color.hex(0x38BDF8)
    static let violet = Color.hex(0xA78BFA)
    static let teal = Color.hex(0x2DD4BF)
    static let gold = Color.hex(0xEAB308)
    static let crimson = Color.hex(0xF43F5E)
    static let blue = Color.hex(0x3B82F6)

    /// The colour for a symbol: families keep one colour wherever they show.
    static func tint(for systemName: String, scheme: ColorScheme) -> Color {
        let name = systemName.replacingOccurrences(of: ".fill", with: "")
        if let exact = tints[name] { return exact }
        for (prefix, color) in prefixTints where name.hasPrefix(prefix) { return color }
        return Palette.accent(scheme)
    }

    private static let tints: [String: Color] = [
        "pin": orchid, "pin.slash": orchid, "bookmark": orchid, "rectangle.grid.3x2": orchid,
        "puzzlepiece.extension": orchid, "slider.horizontal.3": orchid, "sliders": orchid,
        "globe": sky, "character.bubble": sky, "info.circle": sky, "cloud": sky, "plus.app": sky,
        "magnifyingglass": indigo, "arrow.up.and.down": indigo, "moon": indigo, "iphone.landscape": indigo,
        "externaldrive": indigo,
        "paintbrush": rose, "sparkles": rose, "textformat.size": rose, "mic": rose, "mic.slash": rose,
        "hand.raised": emerald, "arrow.up.forward.app": emerald, "phone": emerald,
        "clock.arrow.circlepath": amber, "doc.plaintext": amber, "calendar": amber,
        "person.badge.key": cyan, "key": cyan,
        "lock.rectangle": violet, "film.stack": violet, "clock.badge.xmark": violet, "moon.zzz": violet,
        "translate": teal, "bubble.left.and.text.bubble.right": teal, "arrow.triangle.branch": teal,
        "curlybraces": gold, "circle.circle": gold, "circle.lefthalf.filled": gold, "light.max": gold,
        "record.circle": crimson, "trash": crimson,
        "laptopcomputer": blue, "link": blue, "arrow.down.circle": blue, "square.and.arrow.up": blue,
    ]

    private static let prefixTints: [(String, Color)] = [
        ("shield", emerald), ("lock.shield", emerald), ("lock", violet), ("flashlight", amber),
        ("person", cyan), ("arrow.down", blue), ("doc", amber), ("clock", amber),
    ]
}

// MARK: - Menu row icon

/// The symbol at the start of a page-menu row. Classic keeps the bare
/// symbol in the row's colour; the Iris themes put it on a tinted badge.
/// [small] is for the rows that belong to the row above them.
struct MenuRowIcon: View {
    let systemName: String
    var isOn = false
    var small = false

    /// How far a child row starts in from its parent.
    static var childIndent: CGFloat { Palette.theme.isClassic ? 0 : 18 }

    var body: some View {
        if Palette.theme.isClassic {
            Image(systemName: systemName)
                .font(.system(size: small ? 14 : 16, weight: .semibold))
                .frame(width: 24)
        } else {
            IrisIconBadge(systemName: systemName, isOn: isOn, side: small ? 24 : 28)
                .frame(width: 28)
                .accessibilityHidden(true)
        }
    }
}

// MARK: - Section label

/// A section's name over its card: small capitals in the accent with a
/// hairline that fades out to the right. Classic keeps its quiet grey title.
struct IrisSectionLabel: View {
    let title: LocalizedStringKey
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if Palette.theme.isClassic {
            Text(title)
                .zenFont(13.5, weight: .semibold, design: .rounded)
                .foregroundStyle(Palette.ink(scheme).opacity(0.4))
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityAddTraits(.isHeader)
        } else {
            let accent = Palette.accent(scheme)
            HStack(spacing: 10) {
                Text(title)
                    .textCase(.uppercase)
                    .zenFont(12.5, weight: .bold, design: .rounded)
                    .tracking(0.9)
                    .foregroundStyle(accent.blended(with: Palette.ink(scheme), by: scheme == .dark ? 0.3 : 0.15))
                    .lineLimit(1)
                    .layoutPriority(1)
                LinearGradient(colors: [accent.opacity(0.45), accent.opacity(0)], startPoint: .leading, endPoint: .trailing)
                    .frame(height: 1)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 6)
            .accessibilityAddTraits(.isHeader)
        }
    }
}
