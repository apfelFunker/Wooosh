import AppKit
import Combine
import Foundation

/// View model for `SetupView`. Owns no logic of its own beyond formatting —
/// everything it reports comes from the engine.
final class SetupModel: ObservableObject {

    @Published private(set) var isBlocked: Bool = false
    @Published private(set) var totalFreed: String = "—"
    @Published private(set) var freeSpace: String = "—"
    @Published private(set) var sweepCount: Int = 0
    @Published private(set) var lastSweepDescription: String?
    @Published private(set) var launchAtLogin: Bool = false
    @Published private(set) var isInApplicationsFolder: Bool = true

    /// Share of the disk in use, 0...1.
    @Published private(set) var diskUsedFraction: Double = 0
    @Published private(set) var diskTotal: String = "—"
    @Published private(set) var diskUsed: String = "—"
    @Published private(set) var volumeName: String = "Macintosh HD"
    @Published private(set) var breakdown: [BreakdownRow] = []

    @Published private(set) var temporarySize: String?
    @Published private(set) var temporaryAction: ActionState = .idle
    @Published private(set) var sweepAction: ActionState = .idle

    /// Whether the automatic sweeps run.
    @Published private(set) var automaticEnabled: Bool = true

    /// iCloud downloads that keep failing.
    @Published private(set) var stuckDownloads: [StuckDownload] = []
    @Published private(set) var stopActions: [String: ActionState] = [:]

    struct StuckDownload: Identifiable {
        let id: String
        let name: String
        let folder: String
        let size: String
        let detail: String
        let canStop: Bool
        let download: ICloudWatch.Download
    }

    /// One entry per calendar day, oldest first, ending today.
    @Published private(set) var history: [DayPoint] = []

    /// Whether Wooosh keeps macOS from reopening apps after a restart.
    @Published private(set) var freshStartEnabled: Bool = FreshStart.isEnabled
    /// What loginwindow would do at the next restart, read back from it.
    @Published private(set) var macOSReopensApps: Bool = FreshStart.macOSReopensApps

    enum ActionState: Equatable {
        case idle
        case running
        case done(String)
    }

    struct DayPoint: Identifiable {
        let date: Date
        let free: Int64?
        let freed: Int64
        var id: Date { date }
    }

    struct BreakdownRow: Identifiable {
        let id: String
        let name: String
        let rule: String
        let freed: String
        let bytes: Int64
        /// Size against the largest row, 0...1.
        let share: Double
    }

    /// The automatic targets, in the order the window lists them.
    private static let rows: [(id: String, name: String, rule: String)] = [
        ("cloudkit.bird", "iCloud Drive copies",
         "transfer copies after 2 h, 10 min when space runs low; repeats of a failed download at once"),
        ("pasteboard.handoff", "Clipboard archives", "Universal Clipboard leftovers older than 1 h"),
        ("xcode.devicesupport", "Xcode device support", "OS versions unused for 60 days"),
        (SimulatorCleanup.id, "Orphaned simulators", "simulators whose runtime is gone"),
    ]

    private let engine: SweepEngine
    private var pollTimer: Timer?

    init(engine: SweepEngine) {
        self.engine = engine
        refresh()
    }

    func refresh() {
        isBlocked = !engine.access.isFullyReachable
        totalFreed = Format.bytes(engine.state.totalBytesFreed)
        let free = Volume.availableBytes()
        let total = Volume.totalBytes()
        freeSpace = free.map(Format.bytes) ?? "—"
        diskTotal = total.map(Format.bytes) ?? "—"
        if let free, let total { diskUsed = Format.bytes(max(0, total - free)) }
        volumeName = Volume.name ?? "Macintosh HD"
        if let free, let total, total > 0 {
            diskUsedFraction = min(1, max(0, 1 - Double(free) / Double(total)))
        }
        // The iCloud row counts its clones and partial transfers too.
        let perTarget = Self.rows.map { row in
            engine.state.perTargetBytesFreed
                .filter { $0.key == row.id || $0.key.hasPrefix(row.id + ".") }
                .values.reduce(0, +)
        }
        let largest = max(1, perTarget.max() ?? 0)
        breakdown = zip(Self.rows, perTarget).map { row, bytes in
            BreakdownRow(id: row.id, name: row.name, rule: row.rule,
                         freed: bytes > 0 ? Format.bytes(bytes) : "—",
                         bytes: bytes, share: Double(bytes) / Double(largest))
        }
        freshStartEnabled = FreshStart.isEnabled
        macOSReopensApps = FreshStart.macOSReopensApps
        automaticEnabled = engine.automaticEnabled
        stuckDownloads = engine.stuckDownloads.map { download in
            var detail = "never finishes"
            if let progress = download.progress { detail = "stops at \(progress)" }
            if let error = download.error { detail += " (\(error))" }
            detail += " \u{2014} every attempt leaves another copy"
            if !download.requestedBy.isEmpty {
                detail += ". Asked for by \(download.requestedBy.joined(separator: ", "))"
            }
            return StuckDownload(
                id: download.key, name: download.displayName, folder: download.displayFolder,
                size: Format.bytes(download.size), detail: detail,
                canStop: download.url != nil, download: download)
        }
        history = Self.days(from: engine.state.daily ?? [:])
        sweepCount = engine.state.sweepCount
        launchAtLogin = LoginItem.isRegistered
        isInApplicationsFolder = LoginItem.isInApplicationsFolder

        if let last = engine.state.lastSweep {
            let formatter = RelativeDateTimeFormatter()
            formatter.locale = Locale(identifier: "en_US")
            formatter.unitsStyle = .short
            // Under a minute the formatter says "in 0 sec." — a sweep that
            // just finished reads better as what it is.
            let when = Date().timeIntervalSince(last) < 60
                ? "just now"
                : formatter.localizedString(for: last, relativeTo: Date())
            let freed = Format.bytes(engine.state.lastSweepBytesFreed)
            lastSweepDescription = engine.state.lastSweepBytesFreed > 0
                ? "last sweep \(when) \u{00B7} \(freed) freed"
                : "last sweep \(when) \u{00B7} nothing to clear"
        } else {
            lastSweepDescription = nil
        }
    }

    /// While the window is visible, re-check permissions on a short cycle. The
    /// user is expected to leave for System Settings and come back, and the app
    /// gets no callback when Full Disk Access is granted.
    func startPolling() {
        stopPolling()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            guard let self else { return }
            self.engine.refreshAccess()
            self.refresh()
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    // MARK: - Actions

    func openPrivacySettings() {
        // Deep link straight to the Full Disk Access list.
        let url = URL(string:
            "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!
        NSWorkspace.shared.open(url)
    }

    func revealInFinder() {
        NSWorkspace.shared.activateFileViewerSelecting([Bundle.main.bundleURL])
    }

    func openLog() {
        NSWorkspace.shared.open(Log.shared.fileURL)
    }

    func sweepNow() {
        guard sweepAction != .running else { return }
        sweepAction = .running
        engine.sweepNow { [weak self] result in
            guard let self else { return }
            self.sweepAction = .done(result.aborted
                ? "Stopped \u{2014} see the log"
                : result.bytesFreed > 0 ? "\(Format.bytes(result.bytesFreed)) freed" : "Nothing to clear")
            self.refresh()
        }
    }

    func measureTemporaryFiles() {
        engine.measureTemporaryFiles { [weak self] size in
            self?.temporarySize = Format.bytes(size)
        }
    }

    func clearTemporaryFiles() {
        guard temporaryAction != .running else { return }
        temporaryAction = .running
        engine.clearTemporaryFiles { [weak self] result in
            guard let self else { return }
            let kept = result.skipped[TargetCatalogue.temporaryFiles.id] ?? 0
            if result.aborted {
                self.temporaryAction = .done("Stopped \u{2014} open files could not be checked")
            } else {
                let freed = result.bytesFreed > 0 ? "\(Format.bytes(result.bytesFreed)) freed" : "Nothing to clear"
                self.temporaryAction = .done(kept > 0 ? "\(freed) \u{00B7} \(kept) in use, kept" : freed)
            }
            self.refresh()
            self.measureTemporaryFiles()
        }
    }

    /// Every day of the kept span, gaps included, so the chart's x axis is time.
    private static func days(from records: [String: DayRecord]) -> [DayPoint] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        return (0..<History.keptDays).reversed().compactMap { back in
            guard let date = calendar.date(byAdding: .day, value: -back, to: today) else { return nil }
            let record = records[History.key(for: date)]
            return DayPoint(date: date, free: record?.free, freed: record?.freed ?? 0)
        }
    }

    func keepInCloudOnly(_ row: StuckDownload) {
        guard stopActions[row.id] != .running else { return }
        stopActions[row.id] = .running
        engine.keepInCloudOnly(row.download) { [weak self] ok in
            self?.stopActions[row.id] = .done(ok ? "stays in iCloud only" : "could not be stopped \u{2014} see the log")
            self?.refresh()
        }
    }

    func setAutomaticEnabled(_ enabled: Bool) {
        engine.setAutomaticEnabled(enabled)
        automaticEnabled = enabled
    }

    func setFreshStart(_ enabled: Bool) {
        FreshStart.isEnabled = enabled
        freshStartEnabled = FreshStart.isEnabled
        macOSReopensApps = FreshStart.macOSReopensApps
        automaticEnabled = engine.automaticEnabled
        stuckDownloads = engine.stuckDownloads.map { download in
            var detail = "never finishes"
            if let progress = download.progress { detail = "stops at \(progress)" }
            if let error = download.error { detail += " (\(error))" }
            detail += " \u{2014} every attempt leaves another copy"
            if !download.requestedBy.isEmpty {
                detail += ". Asked for by \(download.requestedBy.joined(separator: ", "))"
            }
            return StuckDownload(
                id: download.key, name: download.displayName, folder: download.displayFolder,
                size: Format.bytes(download.size), detail: detail,
                canStop: download.url != nil, download: download)
        }
        history = Self.days(from: engine.state.daily ?? [:])
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        if enabled {
            LoginItem.register()
        } else {
            LoginItem.unregister()
        }
        launchAtLogin = LoginItem.isRegistered
    }
}
