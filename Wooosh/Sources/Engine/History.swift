import Foundation

/// One calendar day as the window charts it: how much space was free at the
/// day's last reading, and how much Wooosh cleared that day.
struct DayRecord: Codable, Equatable {
    var free: Int64?
    var freed: Int64 = 0
}

/// Day-by-day record of free space and freed bytes, keyed `yyyy-MM-dd` in the
/// local time zone.
///
/// Written on every sweep from now on. For the days before this existed, it is
/// rebuilt once from the log, which has always recorded free space after a
/// sweep and at start — in English and, before 2.2, in German.
enum History {

    /// How far back the record reaches. The chart shows as many of these days
    /// as the window is wide.
    static let keptDays = 120

    static func key(for date: Date) -> String {
        formatter.string(from: date)
    }

    static func date(for key: String) -> Date? {
        formatter.date(from: key)
    }

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = .current
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    /// Drops days older than `keptDays`.
    static func trimmed(_ days: [String: DayRecord], now: Date = Date()) -> [String: DayRecord] {
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -keptDays, to: now) else {
            return days
        }
        let oldest = key(for: cutoff)
        return days.filter { $0.key >= oldest }
    }

    // MARK: - Rebuilding from the log

    /// Reads the current log and its rotations, oldest first.
    static func rebuild(fromLog url: URL) -> [String: DayRecord] {
        var days: [String: DayRecord] = [:]
        let files = (1...3).reversed().map { url.appendingPathExtension("\($0)") } + [url]
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            for line in text.split(separator: "\n") {
                read(String(line), into: &days)
            }
        }
        return trimmed(days)
    }

    /// Prefixes of the lines that carry a number worth keeping.
    private static let freeAfter = ["Free: ", "Frei: "]
    private static let freeAtStart = ["Free space at start: ", "Freier Speicher beim Start: "]
    private static let sweepDone = ["Sweep done: ", "Sweep fertig: "]
    private static let temporaryDone = ["Temporary files: "]

    private static func read(_ line: String, into days: inout [String: DayRecord]) {
        // "2026-12-02 07:21:33 [INFO] Free: 79,29 GB -> 79,29 GB"
        guard line.count > 30, let close = line.range(of: "] ") else { return }
        let day = String(line.prefix(10))
        guard date(for: day) != nil else { return }
        let message = String(line[close.upperBound...])

        if let rest = strip(message, freeAfter),
           let arrow = rest.range(of: "-> "),
           let free = bytes(String(rest[arrow.upperBound...])) {
            days[day, default: DayRecord()].free = free
        } else if let rest = strip(message, freeAtStart), let free = bytes(rest) {
            days[day, default: DayRecord()].free = free
        } else if let rest = strip(message, sweepDone) ?? strip(message, temporaryDone),
                  let amount = leadingBytes(rest) {
            days[day, default: DayRecord()].freed += amount
        }
    }

    private static func strip(_ message: String, _ prefixes: [String]) -> String? {
        for prefix in prefixes where message.hasPrefix(prefix) {
            return String(message.dropFirst(prefix.count))
        }
        return nil
    }

    /// The size at the very start of `text`, e.g. "1,9 MB in 3 items".
    private static func leadingBytes(_ text: String) -> Int64? {
        let words = text.split(separator: " ", maxSplits: 2)
        guard words.count >= 2 else { return nil }
        return bytes("\(words[0]) \(words[1])")
    }

    /// Parses what `ByteCountFormatter` (file style, base 1000) wrote, with a
    /// decimal comma or point: "78,94 GB", "52 MB", "Zero KB".
    static func bytes(_ text: String) -> Int64? {
        let words = text.trimmingCharacters(in: .whitespaces).split(separator: " ")
        guard words.count >= 2 else { return nil }
        let unit = words[1].uppercased().trimmingCharacters(in: .punctuationCharacters)
        let multiplier: Double
        switch unit {
        case "BYTES", "BYTE": multiplier = 1
        case "KB": multiplier = 1e3
        case "MB": multiplier = 1e6
        case "GB": multiplier = 1e9
        case "TB": multiplier = 1e12
        default: return nil
        }
        let number = words[0].lowercased()
        if number == "zero" || number == "null" { return 0 }
        // A comma is the decimal mark where one appears; otherwise the point is.
        let normalised = number.contains(",")
            ? number.replacingOccurrences(of: ".", with: "").replacingOccurrences(of: ",", with: ".")
            : number
        guard let value = Double(normalised) else { return nil }
        return Int64(value * multiplier)
    }
}
