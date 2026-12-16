import BackgroundTasks
import Foundation
import Observation
import UIKit

/// iOS 26 and later: downloads keep going after the reader leaves the app,
/// instead of pausing after the short while iOS otherwise gives. iOS shows
/// their progress itself (Lock Screen and Dynamic Island), where the reader
/// can also stop them; stopped or cut short by iOS, they pause and pick up
/// where they were when the app comes back.
///
/// One task covers the whole queue, from the first download that starts
/// while the app is on screen until nothing is left running.
@available(iOS 26.0, *)
@MainActor
@Observable
final class DownloadBackgroundTask {
    static let shared = DownloadBackgroundTask()

    /// Listed in Info.plist (`BGTaskSchedulerPermittedIdentifiers`) with a
    /// wildcard, as iOS wants for continued tasks: each request gets its
    /// own name under it, with its handler registered under that exact
    /// name just before it's asked for. (A handler registered under the
    /// wildcard itself matches no request: iOS ends the app when the task
    /// starts with no handler.)
    nonisolated static let identifierBase = "io.github.leo9481.zenbrowser.downloads"

    /// Called when iOS or the reader ends the task while downloads still
    /// run.
    @ObservationIgnored var onExpired: (@MainActor () -> Void)?
    /// Whether anything is still downloading, for a task iOS starts late.
    @ObservationIgnored var hasWork: (@MainActor () -> Bool)?
    /// Why iOS refused the last request, if it did: shown under the list,
    /// so a refusal isn't silent.
    private(set) var problem: String?

    @ObservationIgnored private var task: BGContinuedProcessingTask?
    /// The name of the request iOS hasn't started yet.
    @ObservationIgnored private var requested: String?
    /// Set while a request waits for iOS; still set at the next launch, the
    /// app ended before iOS answered (it crashed). That launch asks for no
    /// task, so a crash can't repeat at every launch.
    nonisolated static let pendingKey = "downloads.backgroundTaskPending"
    @ObservationIgnored private var skipsThisLaunch = false

    private init() {
        let defaults = UserDefaults.standard
        if defaults.bool(forKey: Self.pendingKey) {
            skipsThisLaunch = true
            defaults.removeObject(forKey: Self.pendingKey)
        }
    }

    /// Whether iOS is keeping the downloads going.
    var isRunning: Bool { task != nil }

    /// The handler for one request, under its exact name. Continued tasks
    /// may be registered at any time, unlike other background tasks.
    private static func register(_ name: String) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: name, using: .main) { task in
            MainActor.assumeIsolated {
                guard let continued = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                DownloadBackgroundTask.shared.started(continued)
            }
        }
    }

    /// Asks iOS for the task, once, while the app is on screen (iOS only
    /// takes it for work the reader began there). If iOS says no, the
    /// downloads still have the usual short while, and `problem` says why.
    func begin(subtitle: String) {
        guard task == nil, requested == nil, !skipsThisLaunch,
              UIApplication.shared.applicationState == .active else { return }
        let name = Self.identifierBase + "." + UUID().uuidString
        guard Self.register(name) else { return }
        let request = BGContinuedProcessingTaskRequest(
            identifier: name,
            title: String(localized: "Downloads"),
            subtitle: subtitle
        )
        // Started as soon as iOS can; one that starts after the downloads
        // ended is closed at once (`started`).
        request.strategy = .queue
        requested = name
        UserDefaults.standard.set(true, forKey: Self.pendingKey)
        problem = nil
        // LEGACY_SDK: built with an older Xcode (the backup build), which
        // lacks iOS 27's API.
        #if !LEGACY_SDK
        if #available(iOS 27.0, *) {
            // iOS 27 reports every refusal here, which `submit` couldn't.
            Task { @MainActor in
                do {
                    try await BGTaskScheduler.shared.submitTaskRequest(request)
                } catch {
                    refused(name, error)
                }
            }
            return
        }
        #endif
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            refused(name, error)
        }
    }

    private func refused(_ name: String, _ error: Error) {
        guard requested == name else { return }
        requested = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingKey)
        let code = (error as NSError).code
        var text = "\(error.localizedDescription) (\(code))"
        // iOS only takes names under the app's own ID: a signer that
        // changed it breaks them.
        let app = Bundle.main.bundleIdentifier ?? "?"
        if !Self.identifierBase.hasPrefix(app + ".") { text += " [\(app)]" }
        problem = text
    }

    private func started(_ task: BGContinuedProcessingTask) {
        requested = nil
        UserDefaults.standard.removeObject(forKey: Self.pendingKey)
        guard hasWork?() ?? true else {
            task.setTaskCompleted(success: true)
            return
        }
        self.task = task
        task.progress.totalUnitCount = 1000
        task.progress.completedUnitCount = 0
        task.expirationHandler = { [weak self] in
            Task { @MainActor in self?.expired() }
        }
    }

    /// Progress across the running downloads (0...1), and what's arriving.
    func update(fraction: Double, subtitle: String) {
        guard let task else { return }
        let completed = Int64((max(0, min(1, fraction)) * 1000).rounded())
        if task.progress.completedUnitCount != completed { task.progress.completedUnitCount = completed }
        task.updateTitle(String(localized: "Downloads"), subtitle: subtitle)
    }

    /// Nothing left running.
    func end() {
        if let task {
            task.progress.completedUnitCount = task.progress.totalUnitCount
            task.setTaskCompleted(success: true)
            self.task = nil
        }
        if let requested {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: requested)
            self.requested = nil
            UserDefaults.standard.removeObject(forKey: Self.pendingKey)
        }
    }

    private func expired() {
        guard let task else { return }
        self.task = nil
        // The downloads pause first, then iOS hears the task is over.
        onExpired?()
        task.setTaskCompleted(success: false)
    }
}
