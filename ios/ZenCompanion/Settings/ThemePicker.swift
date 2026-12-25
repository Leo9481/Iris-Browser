import SwiftUI

// MARK: - Theme picker

/// Settings › Appearance: the four themes as small previews, two by two.
struct ThemePicker: View {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: dynamicTypeSize.isAccessibilitySize ? 1 : 2)
        LazyVGrid(columns: columns, spacing: 12) {
            ForEach(AppTheme.allCases) { theme in
                card(theme)
            }
        }
    }

    private func card(_ theme: AppTheme) -> some View {
        let tokens = theme.tokens(scheme)
        let selected = Palette.theme == theme
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        return Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.22)) {
                ThemeStore.shared.theme = theme
            }
            AppServices.haptics.selectionChanged()
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 5) {
                    Capsule().fill(tokens.lift).frame(width: 74, height: 9)
                    Capsule().fill(tokens.lift).frame(width: 48, height: 9)
                }
                Spacer(minLength: 12)
                HStack(alignment: .bottom, spacing: 6) {
                    Text(verbatim: theme.title)
                        .zenFont(14, weight: .semibold, design: .rounded)
                        .foregroundStyle(tokens.ink)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    HStack(spacing: -5) {
                        Circle().fill(tokens.accent).frame(width: 16, height: 16)
                        Circle().fill(tokens.accent2).frame(width: 16, height: 16)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, minHeight: 112, alignment: .leading)
            .background {
                ZStack {
                    tokens.background
                    if tokens.aura.count == 3 {
                        RadialGradient(colors: [tokens.aura[0], .clear], center: UnitPoint(x: 0.15, y: 0.1), startRadius: 0, endRadius: 110)
                        RadialGradient(colors: [tokens.aura[1], .clear], center: UnitPoint(x: 0.9, y: 0.2), startRadius: 0, endRadius: 110)
                    }
                }
                .clipShape(shape)
            }
            .overlay {
                shape.strokeBorder(selected ? Palette.accent(scheme) : tokens.rim, lineWidth: selected ? 2 : 0.75)
            }
            .overlay(alignment: .topTrailing) {
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 22, height: 22)
                        .background(Palette.accent(scheme), in: Circle())
                        .padding(9)
                }
            }
            .shadow(color: selected ? Palette.glow(scheme) : .clear, radius: 10, y: 4)
            .contentShape(shape)
        }
        .buttonStyle(PressedButtonStyle())
        .accessibilityLabel(Text(verbatim: theme.title))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
