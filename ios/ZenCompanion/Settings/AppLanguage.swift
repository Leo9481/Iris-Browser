import Foundation
import SwiftUI

/// The languages Z-Browser is translated into, and the reader's choice among
/// them (Settings › Language).
///
/// The choice is iOS's own per-app language: the app's `AppleLanguages`
/// preference, the same one Settings › Z-Browser › Language writes. Either
/// place shows and changes the same value, and iOS applies it the next time
/// the app opens. Kept in step with `scripts/localization/languages.py`.
enum AppLanguage {
    /// Xcode language codes, English first (the source language).
    static let codes = ["en", "de", "es", "fr", "it", "pt-BR", "ru", "zh-Hans"]

    private static let key = "AppleLanguages"

    /// The language chosen for Z-Browser, or nil when it follows the
    /// iPhone's languages.
    static var chosen: String? {
        // Only the app's own domain: UserDefaults would fall back to the
        // iPhone's list. Read the one key, not a copy of the whole domain.
        guard let list = CFPreferencesCopyValue(
                key as CFString, kCFPreferencesCurrentApplication,
                kCFPreferencesCurrentUser, kCFPreferencesAnyHost
              ) as? [String],
              let first = list.first
        else { return nil }
        return supported(first)
    }

    /// The language the app shows now. It only changes on a fresh launch.
    static let current: String =
        supported(Bundle.main.preferredLocalizations.first ?? "en") ?? "en"

    /// The language the app will show next time it opens.
    static var upcoming: String {
        upcoming(chosen: chosen, iPhone: iPhoneLanguages)
    }

    /// The language a launch shows for [chosen], or else for the iPhone's
    /// own list of languages.
    static func upcoming(chosen: String?, iPhone: [String]) -> String {
        if let chosen { return chosen }
        let preferred = Bundle.preferredLocalizations(from: codes, forPreferences: iPhone)
        return supported(preferred.first ?? "en") ?? "en"
    }

    /// The iPhone's languages, from its own settings: `Locale` keeps the
    /// list the app opened with, which is the old choice right after it is
    /// taken back.
    private static var iPhoneLanguages: [String] {
        CFPreferencesCopyValue(
            key as CFString, kCFPreferencesAnyApplication,
            kCFPreferencesCurrentUser, kCFPreferencesAnyHost
        ) as? [String] ?? Locale.preferredLanguages
    }

    /// Sets the language for the next launch; nil follows the iPhone again.
    /// Written straight to disk, as the next step is closing the app.
    static func choose(_ code: String?) {
        CFPreferencesSetAppValue(key as CFString, code.map { [$0] as CFArray as CFPropertyList }, kCFPreferencesCurrentApplication)
        CFPreferencesAppSynchronize(kCFPreferencesCurrentApplication)
    }

    /// The supported code for an `AppleLanguages` entry such as `it-IT`,
    /// `pt-PT` or `zh-Hans-CN`.
    static func supported(_ identifier: String) -> String? {
        if codes.contains(identifier) { return identifier }
        let language = Locale.Language(identifier: identifier)
        guard let base = language.languageCode?.identifier else { return nil }
        switch base {
        case "pt": return "pt-BR"
        // Traditional Chinese readers get Simplified rather than English.
        case "zh": return "zh-Hans"
        default: return codes.contains(base) ? base : nil
        }
    }

    /// The language's name in the language the app shows now ("Italian").
    static func name(_ code: String) -> String {
        Locale(identifier: current).localizedString(forIdentifier: code)?.capitalized(with: Locale(identifier: current))
            ?? code
    }

    /// The language's name in itself ("Italiano").
    static func nativeName(_ code: String) -> String {
        Locale(identifier: code).localizedString(forIdentifier: code)?.capitalized(with: Locale(identifier: code))
            ?? code
    }

    /// One row of the menu, its names worked out once.
    struct Choice: Identifiable {
        let code: String
        let name: String
        /// The name in the language itself, when it differs ("Italiano").
        let nativeName: String?
        var id: String { code }
    }

    /// Every language, in alphabetical order of its name as shown now. The
    /// names never change while the app runs, so they are made once.
    static let choices: [Choice] = codes
        .map { code in
            let shown = name(code)
            let native = nativeName(code)
            return Choice(code: code, name: shown, nativeName: native == shown ? nil : native)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
}

/// Settings › Language: one menu with the iPhone's language first, then every
/// language in alphabetical order, each also named in itself.
struct LanguageSettingsSection: View {
    let scheme: ColorScheme
    /// What the menu shows as picked: the stored choice, re-read when the
    /// settings open, so a change made in iOS Settings shows here too.
    @State private var chosen: String? = AppLanguage.chosen
    /// The language the next launch shows, kept so the body never re-reads
    /// the stored preferences.
    @State private var upcoming: String = AppLanguage.upcoming

    var body: some View {
        SettingsSection(title: "Language", scheme: scheme) {
            VStack(alignment: .leading, spacing: 6) {
                SettingsRow(title: "App language", systemImage: "globe", scheme: scheme) {
                    Menu {
                        Button {
                            pick(nil)
                        } label: {
                            if chosen == nil {
                                Label("Same as iPhone", systemImage: "checkmark")
                            } else {
                                Text("Same as iPhone")
                            }
                        }
                        Divider()
                        ForEach(AppLanguage.choices) { choice in
                            Button {
                                pick(choice.code)
                            } label: {
                                if chosen == choice.code {
                                    Label(choice.name, systemImage: "checkmark")
                                } else {
                                    Text(choice.name)
                                }
                                if let native = choice.nativeName {
                                    Text(native)
                                }
                            }
                        }
                    } label: {
                        SettingsMenuValue(text: valueText, scheme: scheme)
                    }
                }
                .settingsAnchor("app_language")
                .liftCard(scheme)

                if upcoming != AppLanguage.current {
                    Text("Iris switches to \(AppLanguage.name(upcoming)) the next time it opens. Close it from the app switcher and open it again.")
                        .zenFont(12, design: .rounded)
                        .foregroundStyle(Palette.ink(scheme).opacity(0.5))
                        .padding(.horizontal, 4)
                }
            }
        }
        .onAppear {
            chosen = AppLanguage.chosen
            upcoming = AppLanguage.upcoming
        }
    }

    private var valueText: String {
        guard let chosen else { return String(localized: "Same as iPhone") }
        return AppLanguage.choices.first { $0.code == chosen }?.name ?? AppLanguage.name(chosen)
    }

    private func pick(_ code: String?) {
        // Close the menu first; the save and redraw follow a moment later.
        DispatchQueue.main.async {
            AppLanguage.choose(code)
            chosen = AppLanguage.chosen
            upcoming = AppLanguage.upcoming
        }
    }
}
