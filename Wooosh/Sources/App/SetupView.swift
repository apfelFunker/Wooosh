import AppKit
import SwiftUI

/// The one piece of UI Wooosh has.
///
/// It answers the questions a user can have: is it working, what has it done,
/// and — if it is stuck — what to do about it. Everything else the app does is
/// invisible by design.
///
/// The look is a terminal's: one monospace face at one size on black, no
/// borders, no panels. Hierarchy comes from color and weight alone, and every
/// action is a key.
struct SetupView: View {
    @ObservedObject var model: SetupModel

    private static let top = "top"

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // The title bar holds the traffic lights and the app's mark,
            // nothing else; the content starts below it with room to breathe.
            HStack(spacing: 0) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 20, height: 20)
                Spacer()
            }
            .padding(.leading, Theme.trafficLightsWidth)
            .frame(height: Theme.titleBarHeight)

            VStack(alignment: .leading, spacing: 0) {
                header
                    .padding(.bottom, 14)
                stats
                    .padding(.bottom, 26)
                HistoryChart(days: model.history, tint: Theme.blue)
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 18)

            ScrollViewReader { proxy in
                ScrollView {
                    Group {
                        if model.isBlocked {
                            instructions
                        } else {
                            runningSummary
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, Theme.margin)
                    .padding(.vertical, Theme.fade)
                    .id(Self.top)
                }
                .scrollIndicators(.never)
                // Opening the window puts keyboard focus on a control, and
                // AppKit scrolls that control into view — often the last one.
                // The window should always open at the top.
                .onAppear {
                    DispatchQueue.main.async { proxy.scrollTo(Self.top, anchor: .top) }
                }
                .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
                    DispatchQueue.main.async { proxy.scrollTo(Self.top, anchor: .top) }
                }
            }
            // Rows fade out at the top and bottom edge instead of being cut
            // through the middle of a line.
            .mask(
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: Theme.fade)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: Theme.fade)
                })
            .padding(.top, 6)

            footer
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, Theme.margin)
        }
        .font(Theme.font)
        .foregroundStyle(Theme.fg)
        .frame(minWidth: 620, idealWidth: 700, maxWidth: .infinity,
               minHeight: 520, idealHeight: 860, maxHeight: .infinity,
               alignment: .topLeading)
        .background(Theme.bg)
        // The content runs up under the transparent title bar, so the first
        // line sits just below the traffic lights instead of a bar's height
        // further down.
        .ignoresSafeArea(.container, edges: .top)
        .preferredColorScheme(.dark)
    }

    // MARK: - Header

    private var header: some View {
        HStack(spacing: 0) {
            Text("wooosh").fontWeight(.bold)
            Text("  \(model.volumeName)").foregroundStyle(Theme.faint)
            Spacer()
            Text(status.detail).foregroundStyle(Theme.faint)
            Text("  \u{25CF} \(status.word)").foregroundStyle(status.color)
        }
    }

    private var status: (word: String, detail: String, color: Color) {
        if model.isBlocked {
            return ("waiting", "needs Full Disk Access", Theme.amber)
        }
        if !model.automaticEnabled {
            return ("paused", "automatic sweeps off", Theme.amber)
        }
        return ("active", "running in the background", Theme.green)
    }

    private var stats: some View {
        HStack(spacing: 0) {
            Measure(model.diskUsed, bold: true)
            Text(" used of \(model.diskTotal)").foregroundStyle(Theme.muted)
            separator
            Measure(model.freeSpace)
            Text(" free").foregroundStyle(Theme.muted)
            separator
            Text("\(Int((model.diskUsedFraction * 100).rounded()))%")
                .foregroundStyle(usageTint)
            Text(" full").foregroundStyle(Theme.muted)
            Spacer()
            if !model.isBlocked {
                Text("\(model.totalFreed) freed").foregroundStyle(Theme.green)
            }
        }
        .lineLimit(1)
    }

    private var separator: some View {
        Text("   \u{00B7}   ").foregroundStyle(Theme.faint)
    }

    /// Calm until the disk gets tight.
    private var usageTint: Color {
        switch model.diskUsedFraction {
        case ..<0.75: return Theme.fg
        case ..<0.9: return Theme.amber
        default: return Theme.red
        }
    }

    // MARK: - Blocked

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("one more step").foregroundStyle(Theme.muted)
                Text(" / ").foregroundStyle(Theme.faint)
                Text("Full Disk Access").fontWeight(.bold).foregroundStyle(Theme.blue)
                Spacer()
                Text("needed").foregroundStyle(Theme.amber)
            }
            .padding(.bottom, 6)

            Caption("""
                macOS protects the folder where the iCloud cache piles up. Without \
                this permission Wooosh sees an empty directory there and clears nothing.
                """)
                .padding(.bottom, 16)

            VStack(alignment: .leading, spacing: 9) {
                step(1, "Click \u{201C}Open System Settings\u{201D}.")
                step(2, "Under \u{201C}Full Disk Access\u{201D}, click \u{201C}+\u{201D}.")
                step(3, "Pick Wooosh \u{2014} \u{201C}Show in Finder\u{201D} leads you to it.")
                step(4, "Turn on the switch next to Wooosh.")
                step(5, "If macOS asks, choose \u{201C}Quit & Reopen\u{201D}.")
            }
            .padding(.bottom, 18)

            warning("""
                macOS quits Wooosh while you grant access \u{2014} new permissions take \
                hold only on the next start. If Wooosh simply disappears, open it once more.
                """)

            if !model.isInApplicationsFolder {
                warning("""
                    Wooosh is not in Applications yet. Move it there first \u{2014} from \
                    there the permission and the start at login hold reliably.
                    """)
            }

            Caption("Wooosh notices within a few seconds once access is granted and starts right away.")
                .padding(.bottom, 16)

            HStack(spacing: 10) {
                ActionButton("Open System Settings", prominent: true) { model.openPrivacySettings() }
                    .keyboardShortcut(.defaultAction)
                ActionButton("Show in Finder") { model.revealInFinder() }
            }
            .padding(.bottom, 26)

            // Fresh start does not need Full Disk Access, so it works — and can
            // be switched — while the rest waits.
            freshStartSection
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text("  \(number)  ").fontWeight(.bold).foregroundStyle(Theme.blue)
            Text(text)
                .foregroundStyle(Theme.row)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func warning(_ text: String) -> some View {
        HStack(alignment: .top, spacing: 0) {
            Text("! ").fontWeight(.bold).foregroundStyle(Theme.amber)
            Text(text)
                .foregroundStyle(Theme.amber.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.bottom, 10)
    }

    // MARK: - Running

    private var runningSummary: some View {
        VStack(alignment: .leading, spacing: 28) {
            if !model.stuckDownloads.isEmpty {
                stuckSection
            }
            automaticSection
            freshStartSection
            temporarySection
        }
        .onAppear { model.measureTemporaryFiles() }
    }

    private var automaticSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("cleared automatically").foregroundStyle(Theme.muted)
                Spacer()
                Switch(isOn: model.automaticEnabled) { model.setAutomaticEnabled($0) }
            }
            .padding(.bottom, 8)

            ForEach(model.breakdown) { row in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 0) {
                        Text("\u{25A0} ").foregroundStyle(Theme.color(for: row.id))
                        Text(row.name).foregroundStyle(Theme.row)
                        Spacer()
                        Text(row.freed)
                            .foregroundStyle(row.bytes > 0 ? Theme.fg : Theme.faint)
                            .monospacedDigit()
                            .padding(.trailing, 14)
                        DotBar(fraction: row.share, color: Theme.color(for: row.id),
                               seed: row.id.unicodeScalars.reduce(0) { $0 &* 31 &+ Int($1.value) })
                            .frame(width: 128, height: 10)
                    }
                    Branch(row.rule)
                }
                .padding(.vertical, 5)
            }
            .opacity(model.automaticEnabled ? 1 : 0.4)

            if !model.automaticEnabled {
                Text("paused \u{2014} nothing is cleared until you switch it back on")
                    .foregroundStyle(Theme.amber)
                    .padding(.top, 6)
            }
        }
        .animation(.easeOut(duration: 0.2), value: model.automaticEnabled)
    }

    /// Downloads that keep failing. Shown only while there is one.
    private var stuckSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("icloud download stuck", trailing: nil)
                .padding(.bottom, 8)
            ForEach(model.stuckDownloads) { row in
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 0) {
                        Text("\u{25A0} ").foregroundStyle(Theme.red)
                        Text(row.name).foregroundStyle(Theme.fg).lineLimit(1).truncationMode(.middle)
                        Spacer(minLength: 12)
                        Text(row.size).foregroundStyle(Theme.red).monospacedDigit()
                    }
                    Branch("in \(row.folder) \u{2014} \(row.detail)")
                        .padding(.bottom, 8)
                    HStack(spacing: 14) {
                        ActionButton("Keep in iCloud Only", prominent: true) {
                            model.keepInCloudOnly(row)
                        }
                        .disabled(!row.canStop || model.stopActions[row.id] == .running)
                        ActionStatus(state: model.stopActions[row.id] ?? .idle, running: "stopping")
                    }
                    .padding(.leading, 18)
                }
                .padding(.vertical, 5)
            }
        }
    }

    private var freshStartSection: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("fresh start").foregroundStyle(Theme.muted)
                Spacer()
                Switch(isOn: model.freshStartEnabled) { model.setFreshStart($0) }
            }
            .padding(.bottom, 8)

            HStack(spacing: 0) {
                Text("\u{25A0} ").foregroundStyle(Theme.pink)
                Text("Apps stay closed after a restart")
                    .foregroundStyle(Theme.row)
                    .opacity(model.freshStartEnabled ? 1 : 0.4)
                Spacer()
                if model.freshStartEnabled && model.macOSReopensApps {
                    Text("pending").foregroundStyle(Theme.amber)
                }
            }
            .padding(.bottom, 3)
            Branch(freshStartCaption)
        }
        .animation(.easeOut(duration: 0.2), value: model.freshStartEnabled)
    }

    private var freshStartCaption: String {
        switch (model.freshStartEnabled, model.macOSReopensApps) {
        case (true, false):
            return "macOS no longer reopens the apps and windows that were open at shutdown"
        case (true, true):
            return "macOS still has \u{201C}reopen windows\u{201D} set \u{2014} see the log"
        default:
            return "off \u{2014} macOS reopens every app and window that was open at shutdown"
        }
    }

    private var temporarySection: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionTitle("temporary files", trailing: model.temporarySize.map { "\($0) now" })
                .padding(.bottom, 8)
            HStack(spacing: 0) {
                Text("\u{25A0} ").foregroundStyle(Theme.orange)
                Text("Scratch files apps leave behind").foregroundStyle(Theme.row)
                Spacer()
                Text("on request").foregroundStyle(Theme.faint)
            }
            .padding(.bottom, 3)
            Branch("what a restart would clear. Anything in use, or touched in the last hour, stays.")
                .padding(.bottom, 10)
            HStack(spacing: 14) {
                ActionButton("Clear Temporary Files", prominent: true) {
                    model.clearTemporaryFiles()
                }
                .disabled(model.temporaryAction == .running)
                ActionStatus(state: model.temporaryAction, running: "clearing")
            }
            .padding(.leading, 18)
        }
    }

    // MARK: - Footer

    private var footer: some View {
        VStack(alignment: .leading, spacing: 12) {
            Rectangle().fill(Theme.unlit).frame(height: 1)
                .padding(.bottom, 2)
            HStack(spacing: 10) {
                if !model.isBlocked {
                    ActionButton("Sweep Now") { model.sweepNow() }
                        .disabled(model.sweepAction == .running || !model.automaticEnabled)
                }
                ActionButton("Open Log") { model.openLog() }
                ActionStatus(state: model.sweepAction, running: "sweeping")
                    .padding(.leading, 4)
                Spacer()
                Text("open at login").foregroundStyle(Theme.muted)
                Switch(isOn: model.launchAtLogin) { model.setLaunchAtLogin($0) }
            }
            if let last = model.lastSweepDescription, !model.isBlocked {
                Text("\(last)  \u{00B7}  \(model.sweepCount.formatted()) sweeps")
                    .foregroundStyle(Theme.faint)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
    }
}

// MARK: - Theme

enum Theme {
    static let bg = Color.black
    static let fg = Color(hex: 0xE6E6E6)
    static let row = Color(hex: 0xB5B5B5)
    static let muted = Color(hex: 0x8C8C8C)
    static let faint = Color(hex: 0x4F4F4F)
    static let unlit = Color(hex: 0x1C1C1C)

    static let green = Color(hex: 0x4ADE80)
    static let amber = Color(hex: 0xFBBF24)
    static let red = Color(hex: 0xF87171)
    static let blue = Color(hex: 0x3B82F6)
    static let cyan = Color(hex: 0x22D3EE)
    static let emerald = Color(hex: 0x22C55E)
    static let violet = Color(hex: 0x8B5CF6)
    static let pink = Color(hex: 0xEC4899)
    static let orange = Color(hex: 0xF97316)

    static let font = Font.system(size: 12.5, design: .monospaced)

    /// One margin on every side, so the content sits evenly in the window.
    static let margin: CGFloat = 26
    /// The title bar's line: traffic lights and the app's mark.
    static let titleBarHeight: CGFloat = 34
    /// Where the mark starts: past the three traffic lights.
    static let trafficLightsWidth: CGFloat = 82
    /// Height of the soft edge where scrolled rows fade out.
    static let fade: CGFloat = 16

    static func color(for target: String) -> Color {
        switch target {
        case "cloudkit.bird": return blue
        case "pasteboard.handoff": return cyan
        case "xcode.devicesupport": return emerald
        case SimulatorCleanup.id: return violet
        default: return muted
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255)
    }
}

/// A stable pseudo-random value in 0..<1, so every dot keeps its character from
/// frame to frame and from launch to launch.
private func noise(_ index: Int, _ seed: Int) -> Double {
    var x = UInt64(bitPattern: Int64((index &* 73_856_093) ^ (seed &* 19_349_663)))
    x ^= x >> 33
    x = x &* 0xff51afd7ed558ccd
    x ^= x >> 33
    x = x &* 0xc4ceb9fe1a85ec53
    x ^= x >> 33
    return Double(x % 10_000) / 10_000
}

// MARK: - Pieces

/// "176.5 GB" with the number bright and the unit dimmed.
private struct Measure: View {
    let text: String
    let bold: Bool

    init(_ text: String, bold: Bool = false) {
        self.text = text
        self.bold = bold
    }

    var body: some View {
        let parts = text.split(separator: " ", maxSplits: 1).map(String.init)
        HStack(spacing: 0) {
            Text(parts.first ?? text).fontWeight(bold ? .bold : .regular).monospacedDigit()
            if parts.count > 1 {
                Text(" \(parts[1])").foregroundStyle(bold ? Theme.fg : Theme.muted)
            }
        }
    }
}

private struct SectionTitle: View {
    let title: String
    let trailing: String?

    init(_ title: String, trailing: String?) {
        self.title = title
        self.trailing = trailing
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(title).foregroundStyle(Theme.muted)
            Spacer()
            if let trailing {
                Text(trailing).foregroundStyle(Theme.faint).monospacedDigit()
            }
        }
    }
}

/// The "└ …" line under a row. Wrapped text hangs under its first word, not
/// under the branch.
private struct Branch: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text("  \u{2514} ").foregroundStyle(Theme.faint)
            Text(text)
                .foregroundStyle(Theme.faint)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct Caption: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Text("\u{2514} ").foregroundStyle(Theme.faint)
            Text(text)
                .foregroundStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A plain button in the window's style: mono text in a thin rounded frame,
/// green when it is the action the section is about.
private struct ActionButton: View {
    let title: String
    let prominent: Bool
    let action: () -> Void

    init(_ title: String, prominent: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.prominent = prominent
        self.action = action
    }

    var body: some View {
        Button(title, action: action)
            .buttonStyle(FrameButtonStyle(prominent: prominent))
    }
}

private struct FrameButtonStyle: ButtonStyle {
    let prominent: Bool

    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let tint = prominent ? Theme.green : Theme.row
        configuration.label
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(tint.opacity(configuration.isPressed ? 0.22 : hovering ? 0.14 : 0.07)))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(tint.opacity(hovering ? 0.55 : 0.3), lineWidth: 1))
            .opacity(isEnabled ? 1 : 0.35)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

/// A real switch, tinted green, with the state spelled out next to it.
private struct Switch: View {
    let isOn: Bool
    let set: (Bool) -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(isOn ? "on" : "off")
                .foregroundStyle(isOn ? Theme.green : Theme.muted)
                .frame(width: 28, alignment: .trailing)
            Toggle("", isOn: Binding(get: { isOn }, set: set))
                .toggleStyle(.switch)
                .tint(Theme.green)
                .controlSize(.small)
                .labelsHidden()
        }
    }
}

private struct ActionStatus: View {
    let state: SetupModel.ActionState
    let running: String

    var body: some View {
        switch state {
        case .idle:
            EmptyView()
        case .running:
            TimelineView(.periodic(from: .now, by: 0.35)) { context in
                let step = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 4
                Text(running + String(repeating: ".", count: step))
                    .foregroundStyle(Theme.muted)
            }
        case .done(let message):
            Text("\u{2713} \(message)")
                .foregroundStyle(Theme.green)
                .transition(.opacity)
        }
    }
}

/// A short row of dots, lit in proportion to `fraction`.
private struct DotBar: View {
    let fraction: Double
    let color: Color
    let seed: Int
    var count = 14

    var body: some View {
        Canvas { context, size in
            let pitch = size.width / CGFloat(count)
            let dot = min(pitch * 0.5, size.height * 0.5)
            let lit = fraction > 0 ? max(1, Int((fraction * Double(count)).rounded())) : 0
            for i in 0..<count {
                let rect = CGRect(x: CGFloat(i) * pitch + (pitch - dot) / 2,
                                  y: (size.height - dot) / 2, width: dot, height: dot)
                let k = noise(i, seed)
                let fill: Color = i >= lit ? Theme.unlit
                    : k > 0.9 ? .white
                    : color.opacity(0.55 + k * 0.45)
                context.fill(Path(ellipseIn: rect), with: .color(fill))
            }
        }
    }
}

/// Free space day by day, one column of dots per day, today on the right.
///
/// Each column is lit from the bottom as far as the space that was free at the
/// day's last reading, scaled to the fullest day shown. A green dot on top marks
/// a day Wooosh cleared something, two a day it cleared a gigabyte or more —
/// sizes vary too much between days to share one scale with free space. A
/// downward slope is the disk filling up. Hovering a column gives the numbers.
private struct HistoryChart: View {
    let days: [SetupModel.DayPoint]
    let tint: Color

    /// Rows for free space; two more above them for the green marks.
    private let freeRows = 8
    private let rows = 10
    private let pitch: CGFloat = 8
    @State private var width: CGFloat = 600
    @State private var hovered: Int?

    /// As many of the most recent days as fit the width.
    private var visible: [SetupModel.DayPoint] {
        Array(days.suffix(max(7, Int(width / pitch))))
    }

    var body: some View {
        let shown = visible
        let scale = Double(max(1, shown.compactMap(\.free).max() ?? 1))

        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 0) {
                Text("free space per day").foregroundStyle(Theme.muted)
                Spacer()
                let freed = shown.reduce(Int64(0)) { $0 + $1.freed }
                Text("last \(shown.count) days").foregroundStyle(Theme.faint)
                if freed > 0 {
                    Text("  \u{00B7}  \(Format.bytes(freed)) freed").foregroundStyle(Theme.faint)
                }
            }
            .lineLimit(1)

            Canvas { context, size in
                let dot = pitch * 0.56
                let left = size.width - CGFloat(shown.count) * pitch
                for (column, day) in shown.enumerated() {
                    let freeDots = day.free.map {
                        min(freeRows, max(1, Int((Double($0) / scale * Double(freeRows)).rounded())))
                    } ?? 0
                    let freedDots = day.freed >= 1_000_000_000 ? 2 : day.freed > 0 ? 1 : 0
                    let dim = hovered != nil && hovered != column
                    for row in 0..<rows {
                        let x = left + CGFloat(column) * pitch + (pitch - dot) / 2
                        let y = size.height - CGFloat(row + 1) * pitch + (pitch - dot) / 2
                        let rect = CGRect(x: x, y: y, width: dot, height: dot)
                        let k = noise(column * rows + row, Int(day.date.timeIntervalSince1970 / 86_400))
                        var fill: Color
                        if day.free == nil && day.freed == 0 {
                            fill = row < freeRows ? Color.white.opacity(0.035) : .clear
                        } else if row < freeDots {
                            fill = k > 0.93 ? .white.opacity(0.85) : tint.opacity(0.55 + k * 0.45)
                        } else if row < freeDots + freedDots {
                            fill = Theme.green.opacity(0.75 + k * 0.25)
                        } else {
                            fill = row < freeRows ? Theme.unlit : .clear
                        }
                        if dim { fill = fill.opacity(0.4) }
                        context.fill(Path(ellipseIn: rect), with: .color(fill))
                    }
                }
            }
            .frame(height: CGFloat(rows) * pitch)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    let left = width - CGFloat(shown.count) * pitch
                    let column = Int((point.x - left) / pitch)
                    hovered = shown.indices.contains(column) ? column : nil
                case .ended:
                    hovered = nil
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Free space over the last \(shown.count) days")

            caption(shown)
        }
    }

    @ViewBuilder
    private func caption(_ shown: [SetupModel.DayPoint]) -> some View {
        HStack(spacing: 0) {
            if let hovered, shown.indices.contains(hovered) {
                let day = shown[hovered]
                Text(day.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)
                    .locale(Locale(identifier: "en_US"))))
                    .foregroundStyle(Theme.fg)
                Spacer()
                if let free = day.free {
                    Text(Format.bytes(free)).foregroundStyle(Theme.fg)
                    Text(" free").foregroundStyle(Theme.muted)
                } else {
                    Text("no reading").foregroundStyle(Theme.faint)
                }
                if day.freed > 0 {
                    Text("  \u{00B7}  ").foregroundStyle(Theme.faint)
                    Text("\(Format.bytes(day.freed)) freed").foregroundStyle(Theme.green)
                }
            } else {
                Text("\u{25A0} ").foregroundStyle(tint)
                Text("free that day").foregroundStyle(Theme.muted)
                Text("   \u{25A0} ").foregroundStyle(Theme.green)
                Text("cleared by Wooosh").foregroundStyle(Theme.muted)
                Spacer()
                Text("point at a day for its numbers").foregroundStyle(Theme.faint)
            }
        }
        .lineLimit(1)
    }
}
