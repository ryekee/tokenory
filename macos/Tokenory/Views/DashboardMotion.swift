// [INPUT]: 已显示的日期范围、格式化读数及其数值。
// [OUTPUT]: 静止读数使用单个文本；切换日期时临时按共享进位轨迹绘制数字、跨单位淡入；为面板图形提供范围切换曲线。
// [POS]: 统计窗口短时、静音的日期过渡。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import SwiftUI

struct DashboardDateSpan: Equatable {
    let from: String?
    let to: String?
}

enum DashboardMotion {
    static let tabDuration: TimeInterval = 0.20
    static let disclosureDuration: TimeInterval = 0.20
    static let paginationDuration: TimeInterval = 0.18
    static let panelDuration: TimeInterval = 0.20
    static let hoverDuration: TimeInterval = 0.12
    static let pressDuration: TimeInterval = 0.08
    static let stateDuration: TimeInterval = 0.15
    static let loadDuration: TimeInterval = 0.18
    static let growDuration: TimeInterval = 0.40
    static let lineRevealDuration: TimeInterval = 0.44
    static let hudShowDuration: TimeInterval = 0.16
    static let hudHideDuration: TimeInterval = 0.14

    static let tab = Animation.snappy(duration: 0.22, extraBounce: 0.04)
    static let disclosure = Animation.easeOut(duration: disclosureDuration)
    static let pagination = Animation.easeOut(duration: paginationDuration)
    static let panel = Animation.easeOut(duration: panelDuration)
    static let inlineReveal = Animation.snappy(duration: 0.20, extraBounce: 0)
    static let hover = Animation.easeOut(duration: hoverDuration)
    static let calendarCell = Animation.spring(response: 0.36, dampingFraction: 0.82)
    static let press = Animation.easeOut(duration: pressDuration)
    static let state = Animation.easeOut(duration: stateDuration)
    static let load = Animation.easeOut(duration: loadDuration)
    static let grow = Animation.timingCurve(0.22, 0.72, 0.22, 1, duration: growDuration)
    static let lineReveal = Animation.easeInOut(duration: lineRevealDuration)
    static var rangeTimingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 0.72, 0.22, 1)
    }

    static func animation(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }

    static func inlineRevealTransition(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .move(edge: .top)), removal: .opacity)
    }

    @discardableResult
    static func withAnimation<Result>(
        _ animation: Animation,
        reduceMotion: Bool,
        _ body: () throws -> Result
    ) rethrows -> Result {
        try SwiftUI.withAnimation(self.animation(animation, reduceMotion: reduceMotion), body)
    }
}

struct DashboardPlotPresence: Equatable {
    let range: DashboardDateSpan
    let hasData: Bool

    func growsOnMount(after previous: Self?) -> Bool {
        hasData && previous.map { !$0.hasData && $0.range != range } == true
    }
}

final class DashboardPlotTransition {
    private var previous: DashboardPlotPresence?
    private var entering: DashboardDateSpan?

    func takeEntrance(_ next: DashboardPlotPresence) -> Bool {
        commit(next)
        defer { entering = nil }
        return entering == next.range
    }

    func commit(_ next: DashboardPlotPresence) {
        guard previous != next else { return }
        entering = next.growsOnMount(after: previous) ? next.range : nil
        previous = next
    }
}

struct OdometerPosition: Equatable {
    let whole: Int64
    let fraction: Double

    init(whole: Int64, fraction: Double = 0) {
        self.whole = whole
        self.fraction = fraction
    }

    static func between(from: Int64, to: Int64, progress: Double) -> Self {
        Self(whole: from).moving(toward: to, progress: progress)
    }

    private func moving(toward target: Int64, progress: Double) -> Self {
        if progress <= 0 { return self }
        if progress >= 1 { return Self(whole: target) }
        // Keep the starting integer separate so low digits remain exact above 2^53.
        let distance = Double(target - whole) - fraction
        let offset = fraction + distance * progress
        guard let steps = Int64(exactly: offset.rounded(.down)) else { return Self(whole: target) }
        let (value, overflow) = whole.addingReportingOverflow(steps)
        guard !overflow, value >= 0 else { return Self(whole: target) }
        if (distance > 0 && value >= target) || (distance < 0 && value < target) {
            return Self(whole: target)
        }
        return Self(whole: value, fraction: offset - Double(steps))
    }

    // A higher wheel moves only in the unit interval where all lower places
    // go through their carry. Reversing the same path produces a true borrow.
    func digit(at place: Int64) -> Double {
        Double(whole / place % 10) + carry(at: place)
    }

    func wheel(at place: Int64, relativeTo start: Int64) -> Double {
        let turns = start / place
        return Double(whole / place - turns) + Double(turns % 10) + carry(at: place)
    }

    private func carry(at place: Int64) -> Double {
        whole % place == place - 1 ? fraction : 0
    }
}

struct DashboardOdometer {
    enum Column: Equatable {
        case literal(Character)
        case wheel(place: Int64)
    }

    private struct Reading {
        let prefix: Substring
        let suffix: Substring
        let whole: String
        let fraction: Substring
        let groupsThousands: Bool

        init?(_ text: String) {
            guard let first = text.firstIndex(where: Self.isDigit),
                  let last = text.lastIndex(where: Self.isDigit) else { return nil }
            let parts = text[first...last].split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count <= 2, let integer = parts.first else { return nil }
            let groups = integer.split(separator: ",", omittingEmptySubsequences: false)
            guard groups.allSatisfy({ !$0.isEmpty && $0.allSatisfy(Self.isDigit) }),
                  groups.count == 1 || (groups[0].count <= 3 && groups.dropFirst().allSatisfy { $0.count == 3 })
            else { return nil }
            let fraction = parts.count == 2 ? parts[1] : ""
            guard fraction.allSatisfy(Self.isDigit) else { return nil }
            self.prefix = text[..<first]
            self.suffix = text[text.index(after: last)...]
            self.whole = groups.joined()
            self.fraction = fraction
            self.groupsThousands = groups.count > 1
        }

        func scaled(to precision: Int) -> Int64? {
            Int64(whole + fraction + String(repeating: "0", count: precision - fraction.count))
        }

        static func isDigit(_ character: Character) -> Bool {
            // Chinese compact units such as 万 also have a Unicode numeric value.
            character.asciiValue.map { (48...57).contains($0) } == true
        }
    }

    static let maximumDirectTicks: Int64 = 10
    let start: Int64
    let rollStart: Int64
    let target: Int64
    let startText: String
    let targetText: String
    let columns: [Column]

    var ticks: Int64 { abs(target - rollStart) }

    init?(from: String, to: String) {
        guard let previous = Reading(from), let next = Reading(to),
              previous.prefix == next.prefix, previous.suffix == next.suffix,
              !previous.prefix.contains("-"), !previous.prefix.contains("−") else { return nil }
        let precision = max(previous.fraction.count, next.fraction.count)
        let wholeDigits = max(previous.whole.count, next.whole.count)
        let digitCount = wholeDigits + precision
        guard digitCount <= 19, let start = previous.scaled(to: precision),
              let target = next.scaled(to: precision), start != target else { return nil }

        // Keep long range changes short by rolling only the last eight teeth.
        let rollStart = abs(target - start) <= Self.maximumDirectTicks ? start : target + (target > start ? -8 : 8)
        let grouping = previous.groupsThousands || next.groupsThousands
        func formatted(_ value: Int64) -> String {
            let digits = String(value)
            let padded = String(repeating: "0", count: digitCount - digits.count) + digits
            var result = String(next.prefix)
            for (index, digit) in padded.enumerated() {
                let remaining = wholeDigits - index
                if index > 0 && remaining == 0 { result.append(".") }
                if index > 0 && remaining > 0 && grouping && remaining.isMultiple(of: 3) { result.append(",") }
                result.append(digit)
            }
            return result + next.suffix
        }

        let targetText = formatted(target)
        var place: Int64 = 1
        var columns: [Column] = []
        for character in targetText.dropFirst(next.prefix.count).dropLast(next.suffix.count).reversed() {
            if Reading.isDigit(character) {
                columns.append(.wheel(place: place))
                if place != 1_000_000_000_000_000_000 { place *= 10 }
            } else {
                columns.append(.literal(character))
            }
        }
        self.start = start
        self.rollStart = rollStart
        self.target = target
        self.startText = formatted(rollStart)
        self.targetText = targetText
        self.columns = next.prefix.map(Column.literal) + columns.reversed() + next.suffix.map(Column.literal)
    }

    func position(at progress: Double) -> OdometerPosition {
        .between(from: rollStart, to: target, progress: progress)
    }
}

struct DashboardRollingValue: View {
    enum Style {
        case headline, callout, calloutMedium, caption2, displayNumber(CGFloat)

        @MainActor var font: Font {
            switch self {
            case .headline: .headline
            case .callout: .callout
            case .calloutMedium: .callout.weight(.medium)
            case .caption2: .caption2
            case .displayNumber(let size): DisplayNumberFont.font(size: size)
            }
        }

        @MainActor var drumFont: NSFont {
            switch self {
            case .headline: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold)
            case .callout: .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            case .calloutMedium: .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            case .caption2: .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
            case .displayNumber(let size): DisplayNumberFont.native(size: size)
            }
        }
    }

    let text: String
    let value: Double?
    let range: DashboardDateSpan?
    let style: Style
    var secondary = false
    var themed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    struct Reading: Equatable {
        let text: String
        let value: Double?
        let range: DashboardDateSpan?

        func animates(from old: Self) -> Bool {
            guard let range, let oldRange = old.range, range != oldRange,
                  let value, let oldValue = old.value else { return false }
            return value != oldValue && text != old.text
        }
    }

    private struct Change: Identifiable {
        let id = UUID()
        let previous: String
        let target: Reading
        let odometer: DashboardOdometer?
    }

    @State private var change: Change?

    var body: some View {
        let reading = Reading(text: text, value: value, range: range)
        let active = !reduceMotion && change?.target == reading ? change : nil
        Text(verbatim: text)
            .opacity(active == nil ? 1 : 0)
            .overlay(alignment: .leading) {
                if let active {
                    RollingTransition(change: active) {
                        if change?.id == active.id { change = nil }
                    }
                    .id(active.id)
                    .allowsHitTesting(false)
                }
            }
            .font(style.font)
            .monospacedDigit()
            .foregroundColor(themed ? (secondary ? WorkspaceStyle.subtext : WorkspaceStyle.text) : nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: text))
            .onChange(of: reading) { old, new in
                guard !reduceMotion, new.animates(from: old) else { change = nil; return }
                change = Change(previous: old.text, target: new,
                                odometer: DashboardOdometer(from: old.text, to: new.text))
            }
            .onChange(of: reduceMotion) { _, enabled in
                if enabled { change = nil }
            }
            .onDisappear { change = nil }
    }

    private struct RollingTransition: View {
        let change: Change
        let completed: () -> Void
        @State private var progress = 0.0

        var body: some View {
            Face(change: change, progress: progress)
                .onAppear {
                    let duration = change.odometer == nil ? DashboardMotion.loadDuration : DashboardMotion.growDuration
                    withAnimation(.linear(duration: duration), completionCriteria: .removed) {
                        progress = 1
                    } completion: {
                        completed()
                    }
                }
        }
    }

    private struct Face: View, Animatable {
        let change: Change
        nonisolated var progress: Double
        nonisolated var animatableData: Double {
            get { progress }
            set { progress = newValue }
        }

        var body: some View {
            if let odometer = change.odometer {
                // Jump close to the target only after the original reading fades.
                let leadIn: Double = odometer.rollStart == odometer.start ? 0 : 0.24
                let fade = leadIn == 0 ? 1 : min(1, progress / leadIn)
                let t = max(0, (progress - leadIn) / (1 - leadIn))
                let count = odometer.position(at: 1 - pow(1 - t, 3))
                ZStack(alignment: .leading) {
                    if fade < 1 { Text(verbatim: change.previous).opacity(1 - fade) }
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        ForEach(odometer.columns.indices, id: \.self) { index in
                            switch odometer.columns[index] {
                            case .literal(let character):
                                Text(verbatim: String(character))
                            case .wheel(let place):
                                wheel(count.digit(at: place))
                            }
                        }
                    }
                    .opacity(fade)
                }
            } else {
                ZStack(alignment: .leading) {
                    Text(verbatim: change.previous).opacity(1 - progress)
                    Text(verbatim: change.target.text).opacity(progress)
                }
            }
        }

        private func wheel(_ position: Double) -> some View {
            let digit = Int(position)
            let fraction = position - Double(digit)
            return Text("0").hidden().overlay {
                GeometryReader { box in
                    VStack(spacing: 0) {
                        Text(verbatim: String(digit)).frame(height: box.size.height)
                        Text(verbatim: String((digit + 1) % 10)).frame(height: box.size.height)
                    }
                    .offset(y: -fraction * box.size.height)
                }
            }
            .clipped()
        }
    }
}
