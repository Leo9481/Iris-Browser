import SwiftUI
import UIKit

/// A white ring around the edges of the screen, to light a face for the
/// front camera. It sits over the page and under every control, and goes as
/// soon as the page leaves the screen: the tab overview, another tab, the
/// app going to the background. While it is on, the screen is at full
/// brightness; the reader's own level comes back with it off.
@MainActor
@Observable
final class RingLight {
    static let shared = RingLight()
    /// All the way left, no ring.
    static let range: ClosedRange<Double> = 0...140
    private static let thicknessKey = "ringLight.thickness"
    private static let opacityKey = "ringLight.opacity"

    private(set) var isOn = false
    /// The slider on its own, as a pill over the page.
    var showsPill = false
    /// Where the pill was dragged to, from its starting place.
    var pillOffset: CGSize = .zero
    var thickness: Double {
        didSet { UserDefaults.standard.set(thickness, forKey: Self.thicknessKey) }
    }

    /// 0 to 100: 0 barely shows, 100 is solid white.
    var opacityPercent: Int {
        didSet { UserDefaults.standard.set(opacityPercent, forKey: Self.opacityKey) }
    }

    var opacity: Double { 0.05 + 0.95 * Double(opacityPercent) / 100 }

    @ObservationIgnored private var savedBrightness: CGFloat?

    private init() {
        let defaults = UserDefaults.standard
        thickness = defaults.object(forKey: Self.thicknessKey) == nil
            ? 48
            : min(max(defaults.double(forKey: Self.thicknessKey), Self.range.lowerBound), Self.range.upperBound)
        opacityPercent = defaults.object(forKey: Self.opacityKey) == nil
            ? 100
            : min(max(defaults.integer(forKey: Self.opacityKey), 0), 100)
    }

    func setOn(_ on: Bool) {
        guard on != isOn else { return }
        isOn = on
        if on {
            raiseBrightness()
        } else {
            showsPill = false
            restoreBrightness()
        }
    }

    func turnOff() { setOn(false) }

    private var screen: UIScreen? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?.screen
            ?? UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.screen }.first
    }

    private func raiseBrightness() {
        guard let screen else { return }
        if savedBrightness == nil { savedBrightness = screen.brightness }
        screen.brightness = 1
    }

    private func restoreBrightness() {
        guard let saved = savedBrightness else { return }
        savedBrightness = nil
        screen?.brightness = saved
    }
}

/// The ring itself: the whole screen in white, with a rounded window cut
/// out of it. Touches go through to the page.
struct RingLightOverlay: View {
    private let ring = RingLight.shared
    var hidden: Bool

    var body: some View {
        ZStack {
            if ring.isOn && !hidden && ring.thickness >= 0.5 {
                RingLightShape(thickness: ring.thickness)
                    .fill(Color.white, style: FillStyle(eoFill: true))
                    .opacity(ring.opacity)
                    .ignoresSafeArea()
                    .transition(.opacity)
            }
        }
        .allowsHitTesting(false)
        .animation(.easeOut(duration: 0.2), value: ring.isOn && !hidden && ring.thickness >= 0.5)
        .accessibilityHidden(true)
    }
}

private struct RingLightShape: Shape {
    var thickness: Double

    var animatableData: Double {
        get { thickness }
        set { thickness = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        let inner = rect.insetBy(dx: thickness, dy: thickness)
        guard inner.width > 0, inner.height > 0 else { return path }
        // Follows the screen's own rounded corners, about 52 points on a
        // current iPhone, and stays round when the ring is thick.
        let corner = min(max(52 - thickness, 0) + 22, min(inner.width, inner.height) / 2)
        path.addRoundedRect(in: inner, cornerSize: CGSize(width: corner, height: corner), style: .continuous)
        return path
    }
}

/// The thickness slider in the browser menu, under its switch.
struct RingLightMenuRows: View {
    @Bindable private var ring = RingLight.shared
    let ink: Color
    /// Shows the slider as a pill on the page; the menu closes.
    let onPopOut: () -> Void
    @State private var opacityText = ""
    @FocusState private var opacityFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                MenuRowIcon(systemName: "circle.circle")
                Text("Ring light")
                    .zenFont(16, weight: .medium, design: .rounded)
                Spacer(minLength: 8)
                Toggle("Ring light", isOn: Binding(get: { ring.isOn }, set: { ring.setOn($0) }))
                    .labelsHidden()
                    .tint(Palette.switchTint(ink: ink))
            }
            .foregroundStyle(Color.primary)
            .frame(minHeight: 44)

            if ring.isOn {
                HStack(spacing: 12) {
                    MenuRowIcon(systemName: "circle.lefthalf.filled", small: true)
                    Text("Opacity")
                        .zenFont(15, weight: .medium, design: .rounded)
                    Spacer(minLength: 8)
                    HStack(spacing: 2) {
                        TextField("", text: $opacityText)
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .focused($opacityFocused)
                            .frame(width: 40)
                            .accessibilityLabel(Text("Ring opacity, percent"))
                        Text(verbatim: "%")
                            .foregroundStyle(Color.primary.opacity(0.6))
                    }
                    .zenFont(15, weight: .semibold, design: .rounded)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .contentShape(Rectangle())
                    .onTapGesture { opacityFocused = true }
                }
                .foregroundStyle(Color.primary)
                .frame(minHeight: 44)
                .onAppear { opacityText = String(ring.opacityPercent) }
                .onChange(of: opacityText) { _, text in
                    let digits = String(text.filter(\.isNumber).prefix(3))
                    guard let value = Int(digits) else {
                        if digits != text { opacityText = digits }
                        return
                    }
                    let clamped = min(value, 100)
                    ring.opacityPercent = clamped
                    if String(clamped) != text { opacityText = String(clamped) }
                }
                .onChange(of: opacityFocused) { _, focused in
                    // An empty box goes back to the value in use.
                    if !focused { opacityText = String(ring.opacityPercent) }
                }
                .toolbar {
                    if opacityFocused {
                        ToolbarItemGroup(placement: .keyboard) {
                            Spacer()
                            Button(String(localized: "Done")) { opacityFocused = false }
                        }
                    }
                }

                HStack(spacing: 10) {
                    Image(systemName: "circle")
                        .font(.system(size: 12, weight: .semibold))
                        .frame(width: 24)
                    Slider(value: $ring.thickness, in: RingLight.range)
                        .tint(Palette.switchTint(ink: ink))
                        .accessibilityLabel(Text("Ring thickness"))
                    Button(action: onPopOut) {
                        Image(systemName: "pip.exit")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(width: 36, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(Text("Show the slider on the page"))
                }
                .foregroundStyle(Color.primary)
                .frame(minHeight: 44)
            }
        }
    }
}

/// The slider on its own, small, over the page: drag it anywhere, × puts it
/// away (the ring stays).
struct RingLightPill: View {
    @Bindable private var ring = RingLight.shared
    var hidden: Bool
    @State private var drag: CGSize = .zero
    @State private var area: CGSize = .zero
    @Environment(\.colorScheme) private var scheme

    private static let size = CGSize(width: 236, height: 44)
    private static let topInset: CGFloat = 120

    var body: some View {
        ZStack(alignment: .top) {
            if ring.isOn && ring.showsPill && !hidden {
                pill
                    .offset(clamped(CGSize(
                        width: ring.pillOffset.width + drag.width,
                        height: ring.pillOffset.height + drag.height
                    )))
                    .padding(.top, Self.topInset)
                    .transition(.scale(scale: 0.9).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { area = $0 }
        .animation(.spring(duration: 0.25, bounce: 0), value: ring.isOn && ring.showsPill && !hidden)
    }

    private var pill: some View {
        HStack(spacing: 6) {
            Image(systemName: "circle.circle")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.6))
                .frame(width: 22)
            Slider(value: $ring.thickness, in: RingLight.range)
                .tint(Palette.ink(scheme))
                .accessibilityLabel(Text("Ring thickness"))
            Button {
                ring.showsPill = false
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(Color.primary.opacity(0.7))
                    .frame(width: 24, height: 24)
                    .background(Color.primary.opacity(0.1), in: Circle())
                    .frame(width: 32, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text("Hide the slider"))
        }
        .padding(.leading, 12)
        .padding(.trailing, 4)
        .frame(width: Self.size.width, height: Self.size.height)
        .background(.regularMaterial, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .contentShape(Capsule())
        // The slider keeps its own drags; the rest of the pill moves it.
        .gesture(
            DragGesture(coordinateSpace: .global)
                .onChanged { drag = $0.translation }
                .onEnded { value in
                    ring.pillOffset = clamped(CGSize(
                        width: ring.pillOffset.width + value.translation.width,
                        height: ring.pillOffset.height + value.translation.height
                    ))
                    drag = .zero
                }
        )
    }

    /// Keeps the whole pill on screen.
    private func clamped(_ offset: CGSize) -> CGSize {
        guard area.width > 0, area.height > 0 else { return offset }
        let maxX = max(0, (area.width - Self.size.width) / 2 - 8)
        let minY = -Self.topInset + 8
        let maxY = max(minY, area.height - Self.topInset - Self.size.height - 8)
        return CGSize(
            width: min(max(offset.width, -maxX), maxX),
            height: min(max(offset.height, minY), maxY)
        )
    }
}
