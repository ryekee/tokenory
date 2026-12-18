// [INPUT]: Live root sessions with worker-folded child rates and screen-relative case frames.
// [OUTPUT]: Exact aggregate, per-session waiting deadlines, independent warming/cooling state and inward speedometer placement.
// [POS]: Pure presentation policy. No lifetime usage or timers.
import Foundation

struct SpeedHUDReading: Equatable {
    let sessions: [ConversationSummary]
    let speed: Double?
    private(set) var waitingSince: [UsageConversation.ID: Int64] = [:]
    private(set) var stalled: [UsageConversation.ID: Int64] = [:]
    private(set) var deadlineMs: Int64?
    var warning: Int { stalled.isEmpty ? (waitingSince.isEmpty ? 0 : 1) : 2 }
    var fast: Bool { sessions.contains { $0.fast == true } }

    init(_ rows: [ConversationSummary], now: Date = .now) {
        let ms = Int64(now.timeIntervalSince1970 * 1000)
        sessions = rows.filter { ($0.expiresMs ?? 0) > ms }
        let rates = sessions.compactMap(\.speed).filter { $0.isFinite && $0 >= 0 }
        speed = rates.isEmpty ? nil : rates.reduce(0, +)
        // The worker folds child activity and measured rates into the root. A zero
        // reading is distinct from "waiting". New activity restarts the quiet period.
        for row in sessions where row.speed == nil && row.lastMs > 0 {
            guard let expiry = row.expiresMs, row.lastMs < expiry else { continue }
            let elapsed = ms - row.lastMs
            if elapsed >= 60_000 { waitingSince[row.conversationID] = row.lastMs }
            if elapsed >= 180_000 {
                stalled[row.conversationID] = row.lastMs
            } else {
                let threshold: Int64 = elapsed < 60_000 ? 60_000 : 180_000
                if expiry - row.lastMs > threshold {
                    deadlineMs = min(deadlineMs ?? .max, row.lastMs + threshold)
                }
            }
        }
    }
}

// A batch of concurrent stalls makes one sound. Changes to the face, layout
// or the detail subscription must never replay an already signalled wait.
struct HUDStallAlerts {
    private var active: [UsageConversation.ID: Int64] = [:]
    private var lastAlert: TimeInterval?
    mutating func consume(_ reading: SpeedHUDReading, uptime: TimeInterval) -> Bool {
        defer { active = reading.stalled }
        guard reading.stalled.contains(where: { active[$0.key] != $0.value }),
              lastAlert.map({ uptime - $0 >= 5 }) ?? true else { return false }
        lastAlert = uptime
        return true
    }
}

struct HUDCooldown {
    private(set) var remaining: TimeInterval = 0
    private var started: TimeInterval?
    mutating func begin() {
        remaining = 3
        started = nil
    }
    mutating func pause(at now: TimeInterval) {
        if let started { remaining = max(0, remaining - (now - started)) }
        started = nil
    }
    mutating func resume(at now: TimeInterval) -> TimeInterval {
        if started == nil { started = now }
        return remaining
    }
}

extension HUDLayoutSolver {
    // Both windows include 5 pt of transparent padding. Keep 8 pt between visible cases.
    static func pairedSpeedOrigin(odometer o: CGRect, speed s: CGSize, anchor: HUDDockAnchor,
                                  mode: HUDPairing, bounds: CGRect) -> CGPoint {
        let top = anchor.edge == .top || (anchor.edge != .bottom && o.midY > bounds.midY)
        let right = anchor.edge == .right || (anchor.edge != .left && o.midX > bounds.midX)
        let gap = 8 - 2 * HUDMotionSpec.casePadding
        let x: CGFloat, y: CGFloat
        if mode == .stacked {
            x = o.midX - s.width / 2
            y = top ? o.minY - gap - s.height : o.maxY + gap
        } else {
            x = right ? o.minX - gap - s.width : o.maxX + gap
            y = top ? o.maxY - s.height : o.minY
        }
        return CGPoint(x: round(max(bounds.minX, min(x, bounds.maxX - s.width))),
                       y: round(max(bounds.minY, min(y, bounds.maxY - s.height))))
    }
}
