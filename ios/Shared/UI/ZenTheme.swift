import ImageIO
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// The app's colours, from the theme chosen in Settings › Appearance
/// (`AppTheme`). Reading any of them inside a view's body makes that view
/// redraw when the theme changes.
enum Palette {
    static var theme: AppTheme { ThemeStore.shared.theme }

    static func tokens(_ scheme: ColorScheme) -> ThemeTokens { theme.tokens(scheme) }

    /// The brand colour: the theme's accent (Classic's teal).
    static func coral(_ scheme: ColorScheme) -> Color { tokens(scheme).accent }

    static func accent(_ scheme: ColorScheme) -> Color { tokens(scheme).accent }
    static func accentSecondary(_ scheme: ColorScheme) -> Color { tokens(scheme).accent2 }
    static func accentSoft(_ scheme: ColorScheme) -> Color { tokens(scheme).accentSoft }
    static func liftStrong(_ scheme: ColorScheme) -> Color { tokens(scheme).liftStrong }
    static func separator(_ scheme: ColorScheme) -> Color { tokens(scheme).separator }

    /// The accent's soft glow under a selected card. None in Classic.
    static func glow(_ scheme: ColorScheme) -> Color {
        theme.isClassic ? .clear : tokens(scheme).accent.opacity(scheme == .dark ? 0.34 : 0.22)
    }

    /// A menu switch: Classic keeps the [ink] it was given (a private page
    /// has its own); the Iris themes use the accent, resolved for whatever
    /// appearance the switch is drawn in.
    static func switchTint(ink: Color) -> Color {
        let theme = theme
        guard !theme.isClassic else { return ink }
        return Color(uiColor: UIColor { traits in
            UIColor(theme.tokens(traits.userInterfaceStyle == .dark ? .dark : .light).accent)
        })
    }

    /// The main call to action (the overview's +): the accent running into
    /// the second accent. Classic keeps the plain lift.
    static func ctaFill(_ scheme: ColorScheme) -> AnyShapeStyle {
        theme.isClassic
            ? AnyShapeStyle(lift(scheme))
            : AnyShapeStyle(LinearGradient(
                colors: [accent(scheme), accentSecondary(scheme)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            ))
    }

    /// The normal surface for chrome, sheets and pages. The `paper` below
    /// stays the base of an empty space.
    static func background(_ scheme: ColorScheme) -> Color { tokens(scheme).background }

    /// The paper base under a space. A space without its own colour shows
    /// this tone; everything else uses `background` above.
    static func paper(_ scheme: ColorScheme) -> Color { tokens(scheme).paper }

    static func ink(_ scheme: ColorScheme) -> Color { tokens(scheme).ink }

    /// Foreground for content placed on top of `coral` (the brand capsule):
    /// paper on the dark light-mode brand, near-black on the light dark-mode
    /// brand. Both hold AA contrast regardless of what shows through the glass.
    static func onCoral(_ scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 31 / 255, green: 31 / 255, blue: 31 / 255)
            : Color(red: 243 / 255, green: 236 / 255, blue: 230 / 255)
    }

    static func lift(_ scheme: ColorScheme) -> Color { tokens(scheme).lift }

    /// Continuous corner on the lift tiles. 16pt on a 44pt side is large
    /// enough to read as a squircle, and still leaves a flat edge.
    static let liftCornerRadius: CGFloat = 16

    /// One hairline weight for every lift surface, so a tile and a settings
    /// card share the same edge. Android keeps its own slightly lighter pair
    /// in `ButtonChrome.kt`.
    static let rimWidth: CGFloat = 0.6
    static let rimOpacity: Double = 0.12
    /// The essentials' lighter hairline: flat tiles in a dense grid, where the
    /// full rim would read as a grid of outlines.
    static let essentialRimOpacity: Double = 0.07

}

extension View {
    /// Flat hairline for lift surfaces: the same dark line in Light and Dark
    /// Mode. Stays inside the shape so neighboring tiles do not share an edge.
    /// The Iris themes draw it as glass: a brighter line along the top edge
    /// fading into the theme's rim.
    func glassRim(cornerRadius: CGFloat, opacity: Double = Palette.rimOpacity) -> some View {
        overlay {
            RimStroke(shape: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous), opacity: opacity)
        }
    }

    /// Same hairline on a pill. Capsules are the other lift shape in the app.
    func glassRimCapsule() -> some View {
        overlay {
            RimStroke(shape: Capsule(style: .continuous), opacity: Palette.rimOpacity)
        }
    }

    /// The one card look: lift fill plus the hairline rim, on the shared
    /// continuous corner. Every tappable card uses this so the chrome reads
    /// the same on every screen.
    func liftCard(
        _ scheme: ColorScheme,
        cornerRadius: CGFloat = Palette.liftCornerRadius
    ) -> some View {
        self
            .background(
                Palette.lift(scheme),
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
            .glassRim(cornerRadius: cornerRadius)
    }

    /// Pressed state for a custom button. Starts the moment the finger goes
    /// down and stays until it lifts. Scale stays off when motion is reduced.
    func pressedFeedback(isPressed: Bool, reduceMotion: Bool) -> some View {
        self
            .scaleEffect(reduceMotion || !isPressed ? 1 : 0.94)
            .opacity(isPressed ? 0.58 : 1)
            .animation(.easeOut(duration: reduceMotion ? 0.01 : 0.08), value: isPressed)
    }
}

/// The rim itself: Classic's flat dark line, or the Iris glass edge.
private struct RimStroke<S: InsettableShape>: View {
    let shape: S
    let opacity: Double
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if Palette.theme.isClassic {
                shape.strokeBorder(Color.black.opacity(opacity), lineWidth: Palette.rimWidth)
            } else {
                let tokens = Palette.tokens(scheme)
                shape.strokeBorder(
                    LinearGradient(colors: [tokens.rimTop, tokens.rim], startPoint: .top, endPoint: .bottom),
                    lineWidth: 0.75
                )
                // A caller asking for a fainter rim than the default gets
                // it here too.
                .opacity(min(1, opacity / Palette.rimOpacity))
            }
        }
        .allowsHitTesting(false)
    }
}

/// Replaces `.plain` where the label draws itself. `.plain` swallows the
/// system highlight, so a held finger otherwise changes nothing.
struct PressedButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label.pressedFeedback(
            isPressed: configuration.isPressed,
            reduceMotion: reduceMotion
        )
    }
}

// MARK: - Liquid feel without the glass material

/// A button's fill (the lift color by default) with a very slight dome: narrow
/// soft bands along the top and bottom edges, blended so they keep the hue. The
/// middle stays the exact fill color.
struct DomedFill<S: Shape>: ViewModifier {
    let shape: S
    let scheme: ColorScheme
    var fill: Color? = nil

    private var dome: LinearGradient {
        let isDark = scheme == .dark
        return LinearGradient(
            stops: [
                .init(color: .white.opacity(isDark ? 0.075 : 0.105), location: 0),
                .init(color: .white.opacity(0), location: 0.24),
                .init(color: .black.opacity(0), location: 0.76),
                .init(color: .black.opacity(isDark ? 0.075 : 0.052), location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    func body(content: Content) -> some View {
        content.background {
            shape.fill(fill ?? Palette.lift(scheme))
                .overlay(shape.fill(dome).blendMode(.softLight))
        }
    }
}

/// Moves like Liquid Glass without looking like it: the surface swells the
/// moment a finger lands, stretches toward a dragging finger and wobbles back
/// on release. Reduce Motion keeps the plain press.
struct LiquidPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        LiquidPressBody(configuration: configuration)
    }
}

private struct LiquidPressBody: View {
    let configuration: ButtonStyleConfiguration

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.isEnabled) private var isEnabled
    @State private var isTouching = false
    @State private var drag: CGSize = .zero
    @State private var size: CGSize = .zero

    /// Points added to width and height, so a pill and a circle swell alike.
    private static let grow: CGFloat = 3
    private static let maxShift: CGFloat = 4

    private var isDown: Bool { configuration.isPressed || isTouching }

    /// Follows the finger at first, then resists up to `maxShift`.
    private func rubberBand(_ value: CGFloat) -> CGFloat {
        let shift = Self.maxShift * (1 - 1 / (1 + abs(value) / (Self.maxShift * 4)))
        return value < 0 ? -shift : shift
    }

    var body: some View {
        if reduceMotion {
            configuration.label.pressedFeedback(
                isPressed: configuration.isPressed,
                reduceMotion: reduceMotion
            )
        } else if #available(iOS 18.0, *) {
            liquid.gesture(LiquidTouchTracker { translation in
                // A disabled button stays still under the finger.
                isTouching = isEnabled && translation != nil
                drag = isEnabled ? translation ?? .zero : .zero
            })
        } else {
            liquid
        }
    }

    private var liquid: some View {
        let shiftX = rubberBand(drag.width)
        let shiftY = rubberBand(drag.height)
        let grow = isDown ? Self.grow : 0
        // Stretching one way narrows the other, like a drop of liquid.
        let scaleX = 1 + (grow + abs(shiftX) - abs(shiftY) * 0.5) / max(size.width, 1)
        let scaleY = 1 + (grow + abs(shiftY) - abs(shiftX) * 0.5) / max(size.height, 1)

        return configuration.label
            .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
            .scaleEffect(x: scaleX, y: scaleY)
            .offset(x: shiftX, y: shiftY)
            // The press spring is innermost so it wins on release.
            .animation(.spring(response: 0.36, dampingFraction: 0.72), value: isDown)
            .animation(.interactiveSpring(response: 0.18, dampingFraction: 0.8), value: drag)
    }
}

/// Reports a finger's travel, or nil once it is gone, without ever claiming the
/// touch: buttons keep working and a scroll view's pan ends the tracking.
@available(iOS 18.0, *)
private struct LiquidTouchTracker: UIGestureRecognizerRepresentable {
    let onChange: (CGSize?) -> Void

    func makeUIGestureRecognizer(context: Context) -> PassiveTouchRecognizer {
        let recognizer = PassiveTouchRecognizer(target: nil, action: nil)
        recognizer.onChange = onChange
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: PassiveTouchRecognizer, context: Context) {
        recognizer.onChange = onChange
    }
}

private final class PassiveTouchRecognizer: UIGestureRecognizer {
    var onChange: (CGSize?) -> Void = { _ in }
    private var touch: UITouch?
    private var start: CGPoint = .zero

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
    }

    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }

    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool {
        preventingGestureRecognizer is UIPanGestureRecognizer
            && preventingGestureRecognizer.view is UIScrollView
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard touch == nil, let first = touches.first else { return }
        touch = first
        start = first.location(in: nil)
        onChange(.zero)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        let point = touch.location(in: nil)
        onChange(CGSize(width: point.x - start.x, height: point.y - start.y))
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        state = .failed
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let touch, touches.contains(touch) else { return }
        state = .failed
    }

    override func reset() {
        super.reset()
        guard touch != nil else { return }
        touch = nil
        onChange(nil)
    }
}

extension Color {
    /// Perceptual luminance test for colors that carry a real value: a page's
    /// `theme-color`, a hex or CSS rgb string, a native UIColor. Non-RGB colors
    /// (materials, dynamic system colors that cannot be resolved) report
    /// `false`; the caller decides its own fallback for those.
    var isDarkBackground: Bool {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return false
        }
        return 0.2126 * red + 0.7152 * green + 0.0722 * blue < 0.5
    }

    /// The same color, nudged away from the page so the bar reads as its own
    /// surface: a touch darker on light colors, a touch lighter on dark ones.
    /// Nil when the color cannot be resolved.
    func nudgedForBar(by amount: CGFloat = 0.08) -> Color? {
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        var alpha: CGFloat = 0
        guard UIColor(self).getRed(&red, green: &green, blue: &blue, alpha: &alpha) else {
            return nil
        }
        let luminance = 0.2126 * red + 0.7152 * green + 0.0722 * blue
        let target: CGFloat = luminance < 0.5 ? 1 : 0
        return Color(
            .sRGB,
            red: Double(red + (target - red) * amount),
            green: Double(green + (target - green) * amount),
            blue: Double(blue + (target - blue) * amount),
            opacity: Double(alpha)
        )
    }
}

/// The full-width call to action at the bottom of the onboarding and the
/// What's New sheet: a capsule in the brand colour with the liquid press.
struct PrimaryCapsuleButton: View {
    let titleKey: LocalizedStringKey
    let scheme: ColorScheme
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(titleKey)
                .zenFont(17, weight: .semibold, design: .rounded)
                .foregroundStyle(Palette.onCoral(scheme))
                .frame(maxWidth: .infinity)
                .frame(minHeight: 56)
                .modifier(DomedFill(shape: Capsule(style: .continuous), scheme: scheme, fill: Palette.coral(scheme)))
                .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(LiquidPressButtonStyle())
    }
}
