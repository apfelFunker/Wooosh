import Foundation

/// Spots iCloud Drive downloads that keep failing.
///
/// A download that fails near the end is started again from scratch, and every
/// attempt stages the whole item once more in bird's cache. A 70 GB Final Cut
/// library that never finishes fills a disk within the hour. Wooosh clears the
/// copies, but only the user can decide to stop the download itself, so this
/// finds such downloads and says which item it is and who asked for it.
///
/// Read from `brctl status`, which is a diagnostic tool and masks names
/// (`B{9}n.fcpbundle`). The masks are matched back against the folder they sit
/// in. Anything that cannot be read or matched is simply not reported.
enum ICloudWatch {

    struct Download: Equatable {
        /// The name as brctl prints it, masked.
        let maskedName: String
        /// The folder inside iCloud Drive, as brctl prints it, e.g. `/BEGA`.
        let folder: String
        let size: Int64
        let progress: String?
        let error: String?
        /// The real item, when the mask matched exactly one entry.
        let url: URL?
        /// Processes that hold the item open, by name.
        var requestedBy: [String] = []

        var key: String { "\(folder)/\(maskedName)" }
        var displayName: String { url?.lastPathComponent ?? maskedName }
        var displayFolder: String {
            folder == "/" || folder.isEmpty ? "iCloud Drive" : "iCloud Drive\(folder)"
        }
    }

    /// Downloads worth telling the user about: at least a gigabyte, and either
    /// failing or bigger than the space left to put them in.
    static func stuckDownloads(freeSpace: Int64?) -> [Download] {
        guard let text = run("/usr/bin/brctl", ["status"], timeout: 30) else { return [] }
        var found = parse(text).filter { download in
            guard download.size >= 1_000_000_000 else { return false }
            if download.error != nil { return true }
            if let freeSpace, download.size > freeSpace { return true }
            return false
        }
        if !found.isEmpty {
            let holders = openFileHolders()
            for index in found.indices {
                guard let path = found[index].url?.path else { continue }
                let prefix = SafetyGate.standardize(path)
                found[index].requestedBy = holders
                    .filter { $0.path == prefix || $0.path.hasPrefix(prefix + "/") }
                    .map(\.process)
                    .reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
            }
        }
        return found
    }

    /// Leaves the item in iCloud only. Its local copy, if any, is dropped and
    /// the download is abandoned once nothing asks for the item any more.
    static func keepInCloudOnly(_ download: Download) -> Bool {
        guard let url = download.url else { return false }
        do {
            try FileManager.default.evictUbiquitousItem(at: url)
            Log.shared.info("iCloud: \(download.displayName) set to stay in iCloud only")
            return true
        } catch {
            // `evictUbiquitousItem` refuses items that are mid-download on some
            // systems; brctl does the same thing without that check.
            let ok = run("/usr/bin/brctl", ["evict", url.path], timeout: 60) != nil
            Log.shared.info(ok
                ? "iCloud: \(download.displayName) set to stay in iCloud only (brctl)"
                : "iCloud: \(download.displayName) could not be evicted \u{2014} \(error.localizedDescription)")
            return ok
        }
    }

    // MARK: - Parsing

    static func parse(_ raw: String) -> [Download] {
        let text = raw.replacingOccurrences(
            of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)

        var downloads: [Download] = []
        var container: String?
        var folder = "/"
        var pending: (name: String, size: Int64)?

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: true) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)

            if line.hasPrefix("<"), let bracket = line.firstIndex(of: "[") {
                container = String(line[line.index(after: line.startIndex)..<bracket])
                folder = "/"
                pending = nil
            } else if line.hasPrefix("Under ") {
                folder = String(line.dropFirst("Under ".count))
                pending = nil
            } else if line.hasPrefix("> downloader{"), let item = pending {
                pending = nil
                let isCloudDocs = container.map { matches(mask: $0, name: "com.apple.CloudDocs") } ?? false
                let url = isCloudDocs ? resolve(folder: folder, name: item.name) : nil
                downloads.append(Download(
                    maskedName: item.name,
                    folder: folder,
                    size: item.size,
                    progress: capture(#"downloading:([0-9.]+%)"#, in: line),
                    error: line.contains("last-error:")
                        ? capture(#"last-error:<[^"]*"([^"]+)""#, in: line) ?? "error"
                        : nil,
                    url: url))
            } else if line.contains(" n:\""), let name = capture(#" n:"([^"]+)""#, in: line) {
                let size = capture(#"sz:[^(]*\(([0-9]+)\)"#, in: line).flatMap { Int64($0) } ?? 0
                pending = (name, size)
            }
        }
        return downloads
    }

    /// Whether a brctl mask such as `B{9}n.fcpbundle` could stand for `name`.
    static func matches(mask: String, name: String) -> Bool {
        var pattern = "^"
        var index = mask.startIndex
        while index < mask.endIndex {
            if mask[index] == "{",
               let close = mask[index...].firstIndex(of: "}"),
               let count = Int(mask[mask.index(after: index)..<close]) {
                pattern += ".{\(count)}"
                index = mask.index(after: close)
            } else {
                pattern += NSRegularExpression.escapedPattern(for: String(mask[index]))
                index = mask.index(after: index)
            }
        }
        pattern += "$"
        return name.range(of: pattern, options: .regularExpression) != nil
    }

    /// Walks the masked folder path down from iCloud Drive's root, listing only
    /// the folders on the way — never the item itself, since listing the inside
    /// of a package that is not downloaded would ask for all of it.
    private static func resolve(folder: String, name: String) -> URL? {
        var url = Paths.home
            .appendingPathComponent("Library/Mobile Documents/com~apple~CloudDocs", isDirectory: true)
        for component in folder.split(separator: "/") {
            guard let next = entry(in: url, matching: String(component)) else { return nil }
            url = next
        }
        return entry(in: url, matching: name)
    }

    private static func entry(in directory: URL, matching mask: String) -> URL? {
        let direct = directory.appendingPathComponent(mask)
        if !mask.contains("{"), FileManager.default.fileExists(atPath: direct.path) { return direct }
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: directory.path)
        else { return nil }
        let hits = names.filter { matches(mask: mask, name: $0) }
        return hits.count == 1 ? directory.appendingPathComponent(hits[0]) : nil
    }

    private static func capture(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              match.numberOfRanges > 1,
              let range = Range(match.range(at: 1), in: text)
        else { return nil }
        return String(text[range])
    }

    // MARK: - Processes

    /// Every open file and working directory of this user's processes, with
    /// the process's name.
    private static func openFileHolders() -> [(process: String, path: String)] {
        guard let text = run("/usr/sbin/lsof", ["-w", "-n", "-F", "cn"], timeout: 60) else { return [] }
        var result: [(String, String)] = []
        var command = "?"
        for line in text.split(separator: "\n") {
            switch line.first {
            case "c": command = String(line.dropFirst())
            case "n":
                let path = String(line.dropFirst())
                if path.hasPrefix("/") { result.append((command, SafetyGate.standardize(path))) }
            default: break
            }
        }
        return result
    }

    /// Runs a tool and returns what it printed, or nil if it could not run or
    /// took too long.
    private static func run(_ tool: String, _ arguments: [String], timeout: TimeInterval) -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }

        var data = Data()
        let done = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            data = pipe.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        let deadline = SweepClock.now + timeout
        while process.isRunning && SweepClock.now < deadline { usleep(50_000) }
        if process.isRunning {
            process.terminate()
            _ = done.wait(timeout: .now() + 2)
            return nil
        }
        guard done.wait(timeout: .now() + 5) == .success else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
