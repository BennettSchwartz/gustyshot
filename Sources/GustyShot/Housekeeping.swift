import AppKit
import GustyCore
import GustyQuickAccess
import GustyRecord

/// Keeps what GustyShot leaves on disk in line with its promises while it runs (a menu bar app
/// can stay open for weeks): history expires on schedule, and as soon as the retention setting is
/// shortened; temporary copies (Quick Access drag files, History share copies, unsaved
/// recordings) are deleted after a couple of hours instead of only at the next launch. An unsaved
/// recording stays while its thumbnail shows or the clipboard holds it.
@MainActor
final class Housekeeping {
    static let shared = Housekeeping()

    /// How long temporary copies live: long enough that a Quick Access thumbnail left on screen
    /// stays draggable for a while, short enough that private captures don't pile up.
    static let temporaryFileLifetime: TimeInterval = 2 * 60 * 60
    private static let interval: TimeInterval = 60 * 60

    private var timer: Timer?
    private var retentionDays = Prefs.historyRetentionDays

    private init() {}

    /// Runs once now, then hourly, after waking from sleep and whenever the retention changes.
    func start() {
        guard timer == nil else { return }
        runNow()

        let timer = Timer(timeInterval: Self.interval, repeats: true) { _ in
            MainActor.assumeIsolated { Housekeeping.shared.runNow() }
        }
        timer.tolerance = 5 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer

        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Housekeeping.shared.runNow() }
        }
        // Settings › Privacy writes the retention through @AppStorage.
        _ = NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Housekeeping.shared.retentionMayHaveChanged() }
        }
    }

    func runNow() {
        HistoryStore.shared.prune()
        cleanTemporaryFiles()
    }

    private func retentionMayHaveChanged() {
        let days = Prefs.historyRetentionDays
        guard days != retentionDays else { return }
        retentionDays = days
        HistoryStore.shared.prune()
    }

    private func cleanTemporaryFiles() {
        // An unchanging screen produces no frames, so a running recording's file can look old.
        guard !ScreenRecorder.shared.isBusy else { return }
        let lifetime = Self.temporaryFileLifetime
        // A thumbnail or the clipboard may still need an unsaved recording.
        let inUse = QuickAccess.shared.temporaryFilesInUse()
        Task.detached(priority: .utility) { CaptureExporter.cleanTemporaryFiles(olderThan: lifetime, keeping: inUse) }
    }

    /// The file the running recording is writing to, if it can be told apart: the newest
    /// `Recording-*` file in the temporary folder created since that recording began. (Earlier
    /// recordings were created before it, and only one recording runs at a time.)
    static func activeRecordingFile(elapsed: TimeInterval) -> URL? {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: CaptureExporter.temporaryDirectory(), includingPropertiesForKeys: [.creationDateKey]
        ) else { return nil }
        let since = Date().addingTimeInterval(-(elapsed + 30))
        let candidates: [(url: URL, created: Date)] = files.compactMap { url in
            guard url.lastPathComponent.hasPrefix("Recording-"),
                  let created = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate,
                  created >= since else { return nil }
            return (url, created)
        }
        return candidates.max { $0.created < $1.created }?.url
    }
}
