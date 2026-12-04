import CoreServices
import Foundation

enum Version {
    /// Read from the bundle, so the log cannot fall behind project.yml.
    static let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
}

/// Runs the sweeps. Two triggers:
///
///  * a periodic timer, so nothing is missed;
///  * an FSEvents stream on the watched containers, so a cache that suddenly
///    balloons is collected within the throttle window rather than at the next
///    tick.
///
/// Owned by the app delegate and kept alive for the whole process lifetime.
final class SweepEngine {

    /// Called on the main queue after every sweep and whenever access changes.
    var onChange: (() -> Void)?

    private(set) var state: State
    private(set) var access: AccessProbe.Result = .init(blocked: [], reachable: [])

    private var config: Config
    private var sweeper: Sweeper

    private let queue = DispatchQueue(label: "com.juliuspaetzke.wooosh.engine")
    private var timer: DispatchSourceTimer?
    private var stream: FSEventStreamRef?
    private var pendingWork: DispatchWorkItem?

    init() {
        self.config = Config.load()
        self.sweeper = Sweeper(config: config)
        self.state = State.load()
        self.automaticEnabled = config.enabled
        Log.shared.verbose = config.verboseLogging

        if state.daily == nil {
            state.daily = History.rebuild(fromLog: Log.shared.fileURL)
            state.note(free: Volume.availableBytes(), freed: 0)
            state.save()
            Log.shared.info("History rebuilt from the log: \(state.daily?.count ?? 0) days")
        }
    }

    /// iCloud downloads that keep failing, as of the last check. Read and
    /// written on the main queue only.
    private(set) var stuckDownloads: [ICloudWatch.Download] = []
    private var notifiedDownloads = Set<String>()

    /// Whether the automatic sweeps run. Mirrors `config.enabled` for the main
    /// queue; the config itself is only touched on the engine queue.
    private(set) var automaticEnabled: Bool

    /// Turns the automatic sweeps on or off and keeps the choice in
    /// config.json, so it holds across restarts like every other setting.
    func setAutomaticEnabled(_ enabled: Bool) {
        automaticEnabled = enabled
        queue.async { [weak self] in
            guard let self else { return }
            self.config.enabled = enabled
            self.sweeper = Sweeper(config: self.config)
            do {
                try self.config.save()
            } catch {
                Log.shared.warn("config.json could not be written: \(error.localizedDescription)")
            }
            Log.shared.info(enabled ? "Automatic sweeps on" : "Automatic sweeps off")
            if enabled { self.performSweep(reason: "turned on") }
            DispatchQueue.main.async { self.onChange?() }
        }
    }

    func start() {
        Log.shared.info("Wooosh \(Version.current) started (pid \(getpid()))")
        if let free = Volume.availableBytes() {
            Log.shared.info("Free space at start: \(Format.bytes(free))")
        }
        refreshAccess()
        startWatching()
        startTimer()
    }

    /// Re-reads config and permissions. Called when the setup window is open so
    /// granting Full Disk Access takes effect without a relaunch.
    func refreshAccess() {
        let result = AccessProbe.evaluate(config: config)
        let changed = result.blocked.map(\.id) != access.blocked.map(\.id)
        access = result

        if changed {
            if result.blocked.isEmpty {
                Log.shared.info("Access complete \u{2014} every active target is reachable")
                // Permission just arrived: do the work now instead of waiting
                // out the rest of the interval.
                queue.async { [weak self] in self?.performSweep(reason: "access granted") }
            } else {
                Log.shared.warn("Access missing for: \(result.blocked.map(\.id).joined(separator: ", "))")
            }
            DispatchQueue.main.async { [weak self] in self?.onChange?() }
        }
    }

    /// `completion` runs on the main queue once the sweep is over.
    func sweepNow(completion: ((SweepResult) -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = self.performSweep(reason: "by hand")
            DispatchQueue.main.async { completion?(result) }
        }
    }

    /// Empties the temporary directory. Queued behind any running sweep, so the
    /// two never delete side by side.
    func clearTemporaryFiles(completion: @escaping (SweepResult) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let before = Volume.availableBytes()
            let result = self.sweeper.sweepTemporaryFiles()
            if !result.aborted {
                self.record(result)
                if result.bytesFreed > 0, let before, let after = Volume.availableBytes() {
                    Log.shared.info("Free: \(Format.bytes(before)) -> \(Format.bytes(after))")
                }
            }
            DispatchQueue.main.async {
                completion(result)
                self.onChange?()
            }
        }
    }

    /// Size of the temporary directory on disk. Measured off the main queue.
    func measureTemporaryFiles(completion: @escaping (Int64) -> Void) {
        DispatchQueue.global(qos: .utility).async { [sweeper] in
            let url = URL(fileURLWithPath: Paths.userTemporaryDirectory, isDirectory: true)
            let size = sweeper.allocatedSize(of: url)
            DispatchQueue.main.async { completion(size) }
        }
    }

    // MARK: - Triggers

    private func startTimer() {
        let interval = max(60, config.sweepIntervalMinutes * 60)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 5, repeating: interval, leeway: .seconds(30))
        timer.setEventHandler { [weak self] in
            self?.performSweep(reason: "interval")
        }
        timer.resume()
        self.timer = timer
    }

    private func startWatching() {
        // Watch the deepest wildcard-free ancestor of each glob. Walking further
        // up (to ~/Library, say) would pull in the write traffic of every app on
        // the machine for no extra coverage.
        var candidates = Set<String>()
        for (target, enabled) in config.resolvedTargets() where enabled && !target.requiresRoot {
            let prefix = Glob.stablePrefix(of: Paths.expand(target.containerGlob))
            if !prefix.isEmpty, FileManager.default.fileExists(atPath: prefix) {
                candidates.insert(SafetyGate.standardize(prefix))
            }
        }
        // FSEvents watches recursively, so a path covered by an ancestor in the
        // set is redundant.
        let watched = candidates.filter { path in
            !candidates.contains { $0 != path && path.hasPrefix($0 + "/") }
        }
        guard !watched.isEmpty else {
            Log.shared.warn("No watchable paths found \u{2014} sweeps on the interval only")
            return
        }

        let context = UnsafeMutablePointer<FSEventStreamContext>.allocate(capacity: 1)
        context.initialize(to: FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil))

        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<SweepEngine>.fromOpaque(info).takeUnretainedValue().scheduleThrottledSweep()
        }

        let paths = Array(watched).sorted()
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, context, paths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 5.0,
            FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagWatchRoot)
        ) else {
            Log.shared.warn("FSEvents stream could not be created \u{2014} sweeps on the interval only")
            context.deinitialize(count: 1)
            context.deallocate()
            return
        }

        FSEventStreamSetDispatchQueue(stream, queue)
        guard FSEventStreamStart(stream) else {
            Log.shared.warn("FSEvents stream could not be started \u{2014} sweeps on the interval only")
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            return
        }
        self.stream = stream
        Log.shared.info("Watching \(paths.count) paths: \(paths.joined(separator: ", "))")
    }

    /// Trailing-edge throttle, deliberately not a resetting debounce: the first
    /// event of a burst starts the clock and later events fold into it. A
    /// resetting debounce would be starved outright on a busy cache directory,
    /// since the next write always lands before the timer expires. Protecting an
    /// in-flight transfer is the safety gate's job, not the scheduler's.
    private func scheduleThrottledSweep() {
        guard pendingWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingWork = nil
            self.performSweep(reason: "file system change")
        }
        pendingWork = work
        queue.asyncAfter(deadline: .now() + max(10, config.watchDebounceSeconds), execute: work)
    }

    // MARK: - Sweep

    @discardableResult
    private func performSweep(reason: String, transferCopiesAfter: TimeInterval? = nil) -> SweepResult {
        // Turned off: not a sweep, so it is neither logged nor counted.
        guard config.enabled else { return SweepResult() }
        Log.shared.debug("Sweep triggered: \(reason)")
        let before = Volume.availableBytes()
        let result = sweeper.sweep(transferCopiesAfter: transferCopiesAfter)
        guard !result.aborted else { return result }

        state.sweepCount += 1
        state.lastSweep = Date()
        state.lastSweepBytesFreed = result.bytesFreed
        record(result)

        if result.bytesFreed > 0, let before, let after = Volume.availableBytes() {
            Log.shared.info("Free: \(Format.bytes(before)) -> \(Format.bytes(after))")
        }
        checkICloudDownloads()
        DispatchQueue.main.async { [weak self] in self?.onChange?() }
        return result
    }

    /// Looks for iCloud downloads that keep failing. Runs after every sweep,
    /// so at most every 90 seconds while bird is busy and every 15 minutes
    /// otherwise. Each one is announced once.
    private func checkICloudDownloads() {
        let found = ICloudWatch.stuckDownloads(freeSpace: Volume.availableBytes())
        for download in found where !notifiedDownloads.contains(download.key) {
            notifiedDownloads.insert(download.key)
            var line = "iCloud: \(download.displayFolder)/\(download.displayName) "
                + "(\(Format.bytes(download.size))) keeps downloading"
            if let progress = download.progress { line += " at \(progress)" }
            if let error = download.error { line += " \u{2014} \(error)" }
            if !download.requestedBy.isEmpty {
                line += ", requested by \(download.requestedBy.joined(separator: ", "))"
            }
            Log.shared.warn(line)
            Notifier.notifyStuckDownload(download)
        }
        DispatchQueue.main.async { [weak self] in self?.stuckDownloads = found }
    }

    /// Leaves a stuck download's item in iCloud only, then looks again.
    func keepInCloudOnly(_ download: ICloudWatch.Download, completion: @escaping (Bool) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let ok = ICloudWatch.keepInCloudOnly(download)
            DispatchQueue.main.async {
                if ok { self.stuckDownloads.removeAll { $0.key == download.key } }
                completion(ok)
                self.onChange?()
            }
            // Give bird a moment to drop the transfer, then clear what it left:
            // with the download given up, none of its staged copies is needed.
            self.queue.asyncAfter(deadline: .now() + 20) { [weak self] in
                self?.performSweep(reason: "download stopped", transferCopiesAfter: 60)
            }
        }
    }

    /// Adds a result to the running totals and saves them.
    private func record(_ result: SweepResult) {
        if !config.dryRun {
            state.totalBytesFreed += result.bytesFreed
            state.totalItemsRemoved += result.itemsRemoved
            for (id, bytes) in result.perTarget {
                state.perTargetBytesFreed[id, default: 0] += bytes
            }
        }
        state.note(free: Volume.availableBytes(), freed: config.dryRun ? 0 : result.bytesFreed)
        state.save()
    }
}
