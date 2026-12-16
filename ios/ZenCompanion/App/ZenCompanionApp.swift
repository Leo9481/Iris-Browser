import SwiftUI
import UIKit

@main
struct ZenCompanionApp: App {
    /// Only for which way the app may turn: a fullscreen page turns sideways.
    @UIApplicationDelegateAdaptor(ZenAppDelegate.self) private var appDelegate

    init() {
        // Before any screen writes preferences: tells an update from a fresh
        // install, so only returning readers get release notes.
        WhatsNewStore.recordFirstLaunch()
        // Automatic backups may run while the app is in the background.
        BrowserBackup.registerBackgroundTask()
        // The tab grid keeps an even column count on a wide phone (a Duo's fold).
        PageGridGeometry.isPhone = UIDevice.current.userInterfaceIdiom == .phone
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .modifier(ThemeTint())
                // Loads the switches and lists, and starts the weekly download.
                .task { ContentBlocker.shared.start() }
                // The browser VPN, if it was left on.
                .task { BrowserVPN.shared.start() }
                // An automatic backup, when one is due.
                .task { BrowserBackup.shared.start() }
                // Dark Reader is large: read it while the first page loads.
                // Sites chosen to be forgotten, left by an app ended from the switcher.
                .task { HistoryAutoDelete.clean() }
                .task { await Task.detached(priority: .utility) { WebsiteDarkMode.preload() }.value }
        }
    }
}
