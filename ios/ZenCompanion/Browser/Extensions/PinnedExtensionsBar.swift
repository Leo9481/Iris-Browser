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
    @State private var showingAll = false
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

    /// Every extension, to run one or pin it to the row: a small list
    /// rather than a menu, as a menu row can't hold a second button.
    private func allExtensionsMenu(_ items: [WebExtensionMenuItem]) -> some View {
        Button {
            showingAll = true
        } label: {
            Image(systemName: "puzzlepiece.extension")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(Color.primary.opacity(0.8))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressedButtonStyle())
        .accessibilityLabel(Text("All extensions"))
        .popover(isPresented: $showingAll, arrowEdge: .bottom) {
            AllExtensionsList(items: items) { item in
                showingAll = false
                // Once the list is gone too, so the popup sheet has the
                // screen to itself.
                run(item, after: .milliseconds(450))
            }
            .presentationCompactAdaptation(.popover)
        }
    }

    private var badgeColor: Color {
        Palette.theme.isClassic ? Color.red : Palette.accentSecondary(scheme)
    }

    private func run(_ item: WebExtensionMenuItem, after delay: Duration = .milliseconds(250)) {
        collapse()
        // After the menu has folded away, so a popup sheet isn't presented
        // over a closing menu.
        Task { @MainActor in
            try? await Task.sleep(for: delay)
            host.performAction(item.id, on: model)
        }
    }
}

/// The list behind the row's puzzle-piece button: tap a name to run the
/// extension, the pin beside it to put it in the row or take it out.
@available(iOS 18.4, *)
private struct AllExtensionsList: View {
    let items: [WebExtensionMenuItem]
    let run: (WebExtensionMenuItem) -> Void

    @Environment(\.colorScheme) private var scheme
    private let pins = PinnedExtensions.shared
    private static let rowHeight: CGFloat = 48

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(items) { item in
                    row(item)
                    if item.id != items.last?.id {
                        Divider().padding(.leading, 52)
                    }
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(width: 290, height: min(CGFloat(items.count) * (Self.rowHeight + 1), 432))
    }

    private func row(_ item: WebExtensionMenuItem) -> some View {
        let pinned = pins.isPinned(item.id)
        return HStack(spacing: 0) {
            Button {
                run(item)
            } label: {
                HStack(spacing: 12) {
                    icon(item)
                        .frame(width: 24, height: 24)
                    Text(verbatim: item.title)
                        .lineLimit(1)
                    if !item.badge.isEmpty {
                        Text(verbatim: item.badge)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                }
                .padding(.leading, 16)
                .frame(minHeight: Self.rowHeight)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(!item.isEnabled)
            .opacity(item.isEnabled ? 1 : 0.4)
            .accessibilityValue(Text(verbatim: item.badge))

            Button {
                withAnimation(.snappy) { pins.setPinned(!pinned, for: item.id) }
            } label: {
                Image(systemName: pinned ? "pin.fill" : "pin")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(pinned ? Palette.accent(scheme) : Color.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 48, height: Self.rowHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(pinned ? "Unpin" : "Pin"))
            .accessibilityValue(Text(verbatim: item.title))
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
                .foregroundStyle(.secondary)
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
