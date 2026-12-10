// [INPUT]: 已显示的日期范围、格式化读数及其数值。
// [OUTPUT]: 静止读数使用单个文本；切换日期时临时按共享进位轨迹绘制数字、跨单位淡入；为面板图形提供范围切换曲线。
// [POS]: 统计窗口短时、静音的日期过渡。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import QuartzCore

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

    static func duration(_ value: TimeInterval, reduceMotion: Bool) -> TimeInterval? {
        reduceMotion ? nil : value
    }

    static var rangeTimingFunction: CAMediaTimingFunction {
        CAMediaTimingFunction(controlPoints: 0.22, 0.72, 0.22, 1)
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
                let last = text.lastIndex(where: Self.isDigit)
            else { return nil }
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
            !previous.prefix.contains("-"), !previous.prefix.contains("−")
        else { return nil }
        let precision = max(previous.fraction.count, next.fraction.count)
        let wholeDigits = max(previous.whole.count, next.whole.count)
        let digitCount = wholeDigits + precision
        guard digitCount <= 19, let start = previous.scaled(to: precision),
            let target = next.scaled(to: precision), start != target
        else { return nil }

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

final class DashboardRollingValue: NSView {
    struct Reading: Equatable {
        let text: String
        let value: Double?
        let range: DashboardDateSpan?

        func animates(from old: Self) -> Bool {
            guard let range, let oldRange = old.range, range != oldRange,
                let value, let oldValue = old.value
            else { return false }
            return value != oldValue && text != old.text
        }
    }

    var font: NSFont {
        didSet {
            guard font != oldValue else { return }
            invalidateIntrinsicContentSize()
            needsDisplay = true
        }
    }
    private var text: String
    private var previous = ""
    private var roll: DashboardOdometer?
    private var timer: CADisplayLink?
    private var start = 0.0
    private var progress = 1.0
    var textColor: NSColor = WorkspaceStyle.text { didSet { needsDisplay = true } }

    convenience init(value: String, size: CGFloat) {
        self.init(value: value, font: DisplayNumberFont.native(size: size))
    }

    init(value: String, font: NSFont) {
        self.font = font
        text = value
        super.init(frame: .zero)
        setAccessibilityRole(.staticText)
        setAccessibilityElement(true)
        setAccessibilityValue(value)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    override var intrinsicContentSize: NSSize {
        let s = (text as NSString).size(withAttributes: [.font: font])
        return .init(width: ceil(s.width), height: ceil(s.height))
    }
    override var firstBaselineOffsetFromTop: CGFloat {
        (bounds.height - intrinsicContentSize.height) / 2 + font.ascender
    }
    func setValue(_ value: String, animated: Bool) {
        guard text != value else { return }
        stop()
        previous = text
        text = value
        setAccessibilityValue(value)
        invalidateIntrinsicContentSize()
        needsDisplay = true
        guard animated, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        roll = DashboardOdometer(from: previous, to: value)
        progress = 0
        start = CACurrentMediaTime()
        timer = displayLink(target: self, selector: #selector(advance))
        timer?.add(to: .main, forMode: .common)
    }
    private func stop() {
        timer?.invalidate()
        timer = nil
        progress = 1
        roll = nil
    }
    override func viewWillMove(toWindow window: NSWindow?) {
        if window == nil { stop() }
        super.viewWillMove(toWindow: window)
    }
    @objc private func advance() {
        let t = min(1, (CACurrentMediaTime() - start) / DashboardMotion.growDuration)
        progress = 1 - pow(1 - t, 3)
        if t >= 1 { stop() }
        needsDisplay = true
    }
    override func draw(_ dirtyRect: NSRect) {
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        bounds.clip()
        let y = (bounds.height - intrinsicContentSize.height) / 2
        func paint(_ string: String, _ x: CGFloat, _ offset: CGFloat, _ alpha: CGFloat) {
            (string as NSString).draw(
                at: .init(x: x, y: y + offset),
                withAttributes: [.font: font, .foregroundColor: textColor.withAlphaComponent(alpha)])
        }
        guard let roll else {
            if progress < 1 { paint(previous, 0, 0, 1 - progress) }
            paint(text, 0, 0, progress)
            return
        }
        let position = roll.position(at: progress)
        var x: CGFloat = 0
        for col in roll.columns {
            let ch: String
            switch col {
            case .literal(let literal):
                ch = String(literal)
                paint(ch, x, 0, 1)
            case .wheel(let place):
                let d = position.digit(at: place)
                let n = Int(floor(d))
                let dy = (d - floor(d)) * bounds.height
                ch = String(n % 10)
                paint(ch, x, dy, 1)
                if dy > 0 { paint(String((n + 1) % 10), x, dy - bounds.height, 1) }
            }
            x += (ch as NSString).size(withAttributes: [.font: font]).width
        }
    }
}
