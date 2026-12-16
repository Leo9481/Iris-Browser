import Observation
import SwiftUI

/// Which extensions sit in the page menu's bottom row. It keeps the ones
/// taken out, so every extension, a new one included, is pinned until it's
/// unpinned in Settings › Extensions.
@Observable
final class PinnedExtensions {
    static let shared = PinnedExtensions()
    static let storageKey = "unpinnedExtensions"

    private(set) var unpinned: Set<UUID>

    private init() {
        unpinned = Set(
            (UserDefaults.standard.stringArray(forKey: Self.storageKey) ?? []).compactMap(UUID.init(uuidString:))
        )
    }

    func isPinned(_ id: UUID) -> Bool { !unpinned.contains(id) }

    func setPinned(_ pinned: Bool, for id: UUID) {
        if pinned {
            unpinned.remove(id)
        } else {
            unpinned.insert(id)
        }
        UserDefaults.standard.set(unpinned.map(\.uuidString).sorted(), forKey: Self.storageKey)
    }
}

/// The page menu's fixed bottom row: the pinned extensions' buttons,
/// centred when they leave room and scrolling sideways when they don't, then
/// a button listing every extension. It stays put while the menu above it
/// scrolls.
@available(iOS 18.4, *)
struct PinnedExtensionsBar: View {
    let model: MiniBrowserModel
    let host: WebExtensionHost
    /// Folds the menu away before an extension acts.
    let collapse: () -> Void

    @Environment(\.colorScheme) private var scheme
    private let pins = PinnedExtensions.shared

    var body: some View {
        let items = host.menuItems(for: model)
        if !items.isEmpty {
            let pinned = items.filter { pins.isPinned($0.id) }
            VStack(spacing: 6) {
                FadingRule()
                    .padding(.horizontal, 18)
                HStack(spacing: 4) {
                    ViewThatFits(in: .horizontal) {
                        icons(pinned)
                        ScrollView(.horizontal) {
                            icons(pinned)
                                .padding(.horizontal, 2)
                        }
                        .scrollIndicators(.hidden)
                    }
                    .frame(maxWidth: .infinity)

                    if !pinned.isEmpty {
                        Rectangle()
                            .fill(Color.primary.opacity(0.12))
                            .frame(width: 1, height: 24)
                            .accessibilityHidden(true)
                    }
                    allExtensionsMenu(items)
                }
                .padding(.horizontal, 10)
            }
            .padding(.bottom, 8)
        }
    }

    private func icons(_ items: [WebExtensionMenuItem]) -> some View {
        HStack(spacing: 4) {
            ForEach(items) { item in
                Button {
                    run(item)
                } label: {
                    icon(item)
                        .frame(width: 28, height: 28)
                        .frame(width: 44, height: 44)
                        .overlay(alignment: .topTrailing) {
                            if !item.badge.isEmpty {
                                Text(verbatim: item.badge)
                                    .font(.system(size: 9, weight: .bold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                    // The text is the extension's own: kept
                                    // short so it can't spill over the
                                    // buttons beside it.
                                    .frame(maxWidth: 30)
                                    .padding(.horizontal, 4)
                                    .frame(minWidth: 15, minHeight: 15)
                                    .background(badgeColor, in: Capsule())
                                    .padding(.top, 3)
                                    .padding(.trailing, 1)
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressedButtonStyle())
                .disabled(!item.isEnabled)
                .opacity(item.isEnabled ? 1 : 0.4)
                .accessibilityLabel(Text(verbatim: item.title))
                .accessibilityValue(Text(verbatim: item.badge))
            }
        }
    }

    @ViewBuilder
    private func icon(_ item: WebExtensionMenuItem) -> some View {
        if let image = item.icon {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
        } else {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.8))
        }
    }

    private func allExtensionsMenu(_ items: [WebExtensionMenuItem]) -> some View {
        Menu {
            ForEach(items) { item in
                Button {
                    run(item)
                } label: {
                    Label {
                        Text(verbatim: item.badge.isEmpty ? item.title : "\(item.title) (\(item.badge))")
                    } icon: {
                        if let image = item.icon {
                            Image(uiImage: image)
                        } else {
                            Image(systemName: "puzzlepiece.extension")
                        }
                    }
                }
                .disabled(!item.isEnabled)
            }
        } label: {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.8))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(Text("All extensions"))
    }

    private var badgeColor: Color {
        Palette.theme.isClassic ? Color.red : Palette.accentSecondary(scheme)
    }

    private func run(_ item: WebExtensionMenuItem) {
        collapse()
        // After the menu has folded away, so a popup sheet isn't presented
        // over a closing menu.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            host.performAction(item.id, on: model)
        }
    }
}

/// A hairline that fades out at both ends, between the menu and its
/// extension row. Classic keeps a plain faint line.
struct FadingRule: View {
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Group {
            if Palette.theme.isClassic {
                Rectangle().fill(Color.primary.opacity(0.1))
            } else {
                let accent = Palette.accent(scheme)
                LinearGradient(
                    colors: [accent.opacity(0), accent.opacity(0.45), accent.opacity(0)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            }
        }
        .frame(height: 1)
        .accessibilityHidden(true)
    }
}
