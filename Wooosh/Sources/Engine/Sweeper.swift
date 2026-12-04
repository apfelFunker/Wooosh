import Foundation

struct SweepResult {
    var bytesFreed: Int64 = 0
    var itemsRemoved: Int = 0
    var perTarget: [String: Int64] = [:]
    var skipped: [String: Int] = [:]
    var aborted: Bool = false
}

final class Sweeper {
    private let config: Config
    private let fm = FileManager.default

    init(config: Config) {
        self.config = config
    }

    /// Runs one full pass. `only` restricts the pass to a single target, which
    /// is what the filesystem watcher uses.
    @discardableResult
    ///
    /// `transferCopiesAfter` shortens the wait for iCloud's transfer copies,
    /// for the moment right after a download was given up.
    func sweep(only targetID: String? = nil, transferCopiesAfter: TimeInterval? = nil) -> SweepResult {
        var result = SweepResult()
        let started = Date()

        guard config.enabled else {
            Log.shared.info("Turned off in config (enabled=false) \u{2014} no sweep")
            return result
        }

        if let threshold = config.skipWhenFreeGigabytesAbove,
           let free = Volume.availableBytes() {
            let freeGB = Double(free) / 1_073_741_824
            if freeGB > threshold {
                Log.shared.info(
                    "\(Format.bytes(free)) free (above the \(threshold) GB threshold) \u{2014} no sweep")
                return result
            }
        }

        let openFiles = OpenFileIndex.snapshot()
        guard openFiles.isUsable else {
            Log.shared.error("Open-file index not available \u{2014} sweep stopped (fail closed)")
            result.aborted = true
            return result
        }
        Log.shared.debug("\(openFiles.count) offene Pfade erfasst")

        // Measured on a clock that stops while the Mac sleeps. A wall-clock
        // deadline expired whenever the lid closed mid-sweep, and the sweep woke
        // up already out of time.
        let deadline = SweepClock.now + config.maxSweepSeconds
        let now = Date()

        let underPressure = Volume.isRunningLow
        if underPressure, let free = Volume.availableBytes() {
            Log.shared.info("Low on space (\(Format.bytes(free)) free) \u{2014} transfer copies go after 10 min")
        }

        for (target, enabled) in config.resolvedTargets() {
            if let targetID, target.id != targetID { continue }
            guard enabled else { continue }

            if target.requiresRoot && getuid() != 0 {
                Log.shared.debug("\(target.id): skipped \u{2014} needs root")
                result.skipped[target.id, default: 0] += 1
                continue
            }
            if SweepClock.now > deadline {
                Log.shared.warn("Time budget of \(Format.duration(config.maxSweepSeconds)) used up \u{2014} the rest waits for the next sweep")
                break
            }

            var effective = target
            if underPressure, let shorter = target.minimumAgeUnderPressure {
                effective.minimumAge = min(target.minimumAge, shorter)
            }
            if let cap = transferCopiesAfter, target.id.hasPrefix("cloudkit.bird") {
                effective.minimumAge = min(effective.minimumAge, cap)
            }
            let freed = sweep(target: effective, openFiles: openFiles, now: now,
                              deadline: deadline, result: &result)
            if freed > 0 {
                result.perTarget[target.id] = freed
                Log.shared.info("\(target.displayName): \(Format.bytes(freed)) freed")
            }
        }

        if targetID == nil, SweepClock.now <= deadline {
            SimulatorCleanup.run(config: config, result: &result)
        }

        let elapsed = Date().timeIntervalSince(started)
        if result.bytesFreed > 0 {
            Log.shared.info(
                "Sweep done: \(Format.bytes(result.bytesFreed)) in \(result.itemsRemoved) items, "
                + "\(Format.duration(elapsed))")
        } else {
            Log.shared.debug("Sweep done: nothing to do (\(Format.duration(elapsed)))")
        }
        return result
    }

    /// Empties the temporary directory, as a restart would. Runs only on request.
    func sweepTemporaryFiles() -> SweepResult {
        var result = SweepResult()
        let started = Date()

        let openFiles = OpenFileIndex.snapshot()
        guard openFiles.isUsable else {
            Log.shared.error("Open-file index not available \u{2014} temporary files left alone (fail closed)")
            result.aborted = true
            return result
        }

        let target = TargetCatalogue.temporaryFiles
        let freed = sweep(target: target, openFiles: openFiles, now: started,
                          deadline: SweepClock.now + config.maxSweepSeconds, result: &result)
        if freed > 0 { result.perTarget[target.id] = freed }
        Log.shared.info(
            "\(target.displayName): \(Format.bytes(freed)) freed, \(result.skipped[target.id] ?? 0) "
            + "items in use kept (\(Format.duration(Date().timeIntervalSince(started))))")
        return result
    }

    // MARK: - Per target

    private func sweep(
        target: CleanupTarget,
        openFiles: OpenFileIndex,
        now: Date,
        deadline: TimeInterval,
        result: inout SweepResult
    ) -> Int64 {
        var freedForTarget: Int64 = 0

        let pattern = Paths.expand(target.containerGlob)
        let containers = Glob.expand(pattern)

        // An empty expansion is ambiguous: the cache may simply not exist, or
        // this process may lack the rights to see it. Probing tells them apart
        // instead of silently reporting a clean sweep.
        if containers.isEmpty {
            let prefix = Glob.stablePrefix(of: pattern)
            let verdict = Glob.probe(prefix)
            // Readable and simply empty: the cache has nothing of this kind
            // right now, which for partial transfers is the normal case.
            if verdict.hasPrefix("readable") {
                Log.shared.debug("\(target.id): nothing matches \(target.containerGlob)")
                return 0
            }
            Log.shared.warn("\(target.id): no matches for \(target.containerGlob) \u{2014} \(prefix): \(verdict)")
            return 0
        }

        for container in containers {
            if let rejection = SafetyGate.validateContainer(container) {
                Log.shared.warn("\(target.id): Container \(container) abgelehnt — \(rejection)")
                continue
            }

            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: container, isDirectory: &isDirectory),
                  isDirectory.boolValue else { continue }

            let containerURL = URL(fileURLWithPath: container, isDirectory: true)
            let deviceID = (try? fm.attributesOfItem(atPath: container))?[.systemNumber] as? Int

            guard let children = try? fm.contentsOfDirectory(
                at: containerURL,
                includingPropertiesForKeys: nil,
                options: []
            ) else {
                Log.shared.warn("\(target.id): \(container) not readable")
                continue
            }

            let superseded = target.dropsSupersededCopies
                ? Self.supersededCopies(among: children)
                : []
            if !superseded.isEmpty {
                Log.shared.info("\(target.displayName): \(superseded.count) copies left behind by earlier attempts")
            }

            for child in children {
                if SweepClock.now > deadline { return freedForTarget }

                // A copy an earlier attempt left behind is dead the moment a
                // newer one exists. The short floor only rides out the instant
                // between the newer copy appearing and the older being dropped.
                let minimumAge = superseded.contains(child)
                    ? min(target.minimumAge, Self.supersededFloor)
                    : target.minimumAge

                if let rejection = SafetyGate.validateChild(
                    child,
                    minimumAge: minimumAge,
                    now: now,
                    openPaths: openFiles,
                    containerDeviceID: deviceID
                ) {
                    Log.shared.debug("\(target.id): \(child.lastPathComponent) behalten — \(rejection)")
                    result.skipped[target.id, default: 0] += 1
                    continue
                }

                let size = allocatedSize(of: child)

                if config.dryRun {
                    Log.shared.info("[dry-run] would delete: \(child.path) (\(Format.bytes(size)))")
                    freedForTarget += size
                    result.bytesFreed += size
                    result.itemsRemoved += 1
                    continue
                }

                do {
                    try fm.removeItem(at: child)
                    freedForTarget += size
                    result.bytesFreed += size
                    result.itemsRemoved += 1
                    Log.shared.debug("deleted: \(child.path) (\(Format.bytes(size)))")
                } catch {
                    Log.shared.warn(
                        "\(target.id): \(child.lastPathComponent) could not be deleted \u{2014} "
                        + error.localizedDescription)
                    result.skipped[target.id, default: 0] += 1
                }
            }
        }

        return freedForTarget
    }

    /// How long a superseded copy must sit untouched before it goes.
    static let supersededFloor: TimeInterval = 60

    /// Every child whose signature — the part of its name after the first dot
    /// — also belongs to a newer child. The newest of each signature stays.
    static func supersededCopies(among children: [URL]) -> Set<URL> {
        var groups: [String: [(url: URL, date: Date)]] = [:]
        for child in children {
            let name = child.lastPathComponent
            guard let dot = name.firstIndex(of: "."), name.index(after: dot) < name.endIndex
            else { continue }
            let signature = String(name[name.index(after: dot)...])
            guard signature.count >= 16 else { continue }
            let values = try? child.resourceValues(
                forKeys: [.contentModificationDateKey, .creationDateKey])
            let date = [values?.contentModificationDate, values?.creationDate]
                .compactMap { $0 }.max() ?? .distantFuture
            groups[signature, default: []].append((child, date))
        }
        var result = Set<URL>()
        for copies in groups.values where copies.count > 1 {
            let newest = copies.max { $0.date < $1.date }!.url
            for copy in copies where copy.url != newest { result.insert(copy.url) }
        }
        return result
    }

    /// On-disk size, which is what actually comes back as free space. Sparse and
    /// compressed files report far less than their logical length.
    func allocatedSize(of url: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.totalFileAllocatedSizeKey, .fileAllocatedSizeKey, .isDirectoryKey]

        guard let values = try? url.resourceValues(forKeys: keys) else { return 0 }

        if values.isDirectory != true {
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }

        var total: Int64 = 0
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys),
            options: []
        ) else { return 0 }

        for case let child as URL in enumerator {
            guard let childValues = try? child.resourceValues(forKeys: keys),
                  childValues.isDirectory != true else { continue }
            total += Int64(childValues.totalFileAllocatedSize ?? childValues.fileAllocatedSize ?? 0)
        }
        return total
    }
}

/// Seconds of uptime, not counting sleep. Budgets measured on it survive the
/// lid closing halfway through.
enum SweepClock {
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
}

enum Volume {
    static func availableBytes() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(
            forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// The name Finder shows for the volume the home folder lives on.
    static var name: String? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        return (try? url.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
    }

    /// True when less than a tenth of the disk, or under 20 GB, is free —
    /// the point where macOS starts to warn and a stalled download can fill
    /// the rest within minutes.
    static var isRunningLow: Bool {
        guard let free = availableBytes() else { return false }
        let floor = max(Int64(20_000_000_000), (totalBytes() ?? 0) / 10)
        return free < floor
    }

    static func totalBytes() -> Int64? {
        let url = URL(fileURLWithPath: NSHomeDirectory())
        let values = try? url.resourceValues(forKeys: [.volumeTotalCapacityKey])
        return values?.volumeTotalCapacity.map(Int64.init)
    }
}
