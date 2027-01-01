// [INPUT]: Measured account windows, the provider's capture time and the local ledger revision.
// [OUTPUT]: Account cycles reconciled across idle Codex readings, midnight snapshots, pacing and one warning per cycle.
// [POS]: Account percentages never set a token price. Only a bounded, timed local query supplies estimates.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

extension SubscriptionReading {
    func isFresh(at now: Date) -> Bool {
        !isStale && (-60...2_700).contains(now.timeIntervalSince(updatedAt))
    }

    /// A provider may report only a weekly primary, a weekly secondary or several model pools.
    var featured: SubscriptionWindow? {
        if let blocking = blockingMonthlyQuota(at: updatedAt) { return blocking }
        let measured = windows.filter { $0.usedPercent != nil && ($0.resetsAt ?? .distantFuture) > updatedAt }
        // Qoder may fall back to a shared balance after the personal allowance has run out.
        if provider == "qoder", let available = measured.first(where: { ($0.remaining ?? 0) > 0 }) { return available }
        return rankedRisks(at: updatedAt).first { $0.isWeekly }
            ?? measured.first { $0.week(covering: updatedAt) != nil }
            ?? measured.first { $0.isWeekly }
            ?? measured.first ?? windows.first
    }

    func comparisonWeek(for selected: SubscriptionWindow?) -> SubscriptionWindow? {
        guard let selected else { return nil }
        if selected.week(covering: updatedAt) != nil { return selected }
        guard selected.modelGroup != nil || selected.isGeneralWindow else { return nil }
        let matches = windows.filter {
            $0.modelGroup == selected.modelGroup && ($0.modelGroup != nil || $0.isGeneralWindow)
                && $0.week(covering: updatedAt) != nil && $0.usedPercent != nil
        }
        // An ambiguous short window should not inherit an unrelated model's reset date or usage.
        return matches.count == 1 ? matches.first : nil
    }

    /// A tool-level comparison cannot combine independent model pools or
    /// charge the same tokens to several concurrent quotas.
    var comparisonAllowance: SubscriptionWindow? {
        let measured = windows.filter { $0.isGeneralWindow && $0.modelGroup == nil && $0.usedPercent != nil }
        let weekly = measured.filter(\.isWeekly)
        let candidates = weekly.isEmpty ? measured : weekly
        return candidates.count == 1 ? candidates.first : nil
    }

    func rankedRisks(at now: Date) -> [SubscriptionWindow] {
        if isFresh(at: now), !isEstimated, let blocking = blockingMonthlyQuota(at: now) { return [blocking] }
        let hasFallback = provider == "qoder" && windows.contains {
            ($0.remaining ?? 0) > 0 && ($0.resetsAt ?? .distantFuture) > now
        }
        return windows.filter { window in
            guard let pace = SubscriptionPace(window, reading: self, now: now) else { return false }
            return pace.earlyBy != nil || (pace.exhausted && !hasFallback)
        }.sorted {
            if $0.isWeekly != $1.isWeekly { return $0.isWeekly }
            return ($0.remaining ?? 101) < ($1.remaining ?? 101)
        }
    }
}

extension SubscriptionWindow {
    var remaining: Double? { usedPercent.map { max(0, 100 - $0) } }
    var historyKey: String { modelGroup.map { id + "." + $0.rawValue } ?? id }
    var isGeneralWindow: Bool { !id.hasPrefix("extra:") && id != "tertiary" }
    fileprivate var isCodexMainWindow: Bool { isGeneralWindow && (modelGroup == nil || modelGroup == .codexMain) }

    // A provider can explicitly label a shortened allowance as weekly.
    // A five-day window without that label is not assumed to be a week.
    var isWeekly: Bool {
        if windowMinutes == 10_080 { return true }
        guard let minutes = windowMinutes, (1..<10_080).contains(minutes) else { return false }
        return ["weekly", "week", "weekly quota", "weekly limit", "7-day", "7d"].contains(title?.lowercased() ?? "")
    }

    func interval(covering measured: Date) -> DateInterval? {
        guard !isRolling, let minutes = windowMinutes, (1...527_040).contains(minutes),
              let end = resetsAt, measured < end else { return nil }
        let start = cycleStart?.date ?? end.addingTimeInterval(-Double(minutes) * 60)
        guard start <= measured, start.timeIntervalSince1970 > 0 else { return nil }
        return DateInterval(start: start, end: end)
    }

    func week(covering measured: Date) -> DateInterval? {
        isWeekly ? interval(covering: measured) : nil
    }
}

/// A measured rate is not a promise about future work. Use a straight-line baseline
/// from the actual provider reset, never token throughput or a cached dollar amount.
struct SubscriptionPace: Equatable, Sendable {
    let elapsedPercent: Double
    let nextDayPercent: Double
    let projectedEnd: Date?
    let earlyBy: TimeInterval?
    let exhausted: Bool

    init?(_ window: SubscriptionWindow, reading: SubscriptionReading, now: Date) {
        if let blocking = reading.blockingMonthlyQuota(at: now), blocking.id != window.id { return nil }
        guard reading.isFresh(at: now), !reading.isEstimated,
              let interval = window.interval(covering: reading.updatedAt), interval.end > now,
              let used = window.usedPercent, used.isFinite, used >= 0 else { return nil }
        // With an inferred cut, use the earliest possible reset for advice.
        // A forecast must still be early under the slowest plausible burn rate.
        let start = window.cycleStart?.after ?? interval.start
        let duration = interval.end.timeIntervalSince(start)
        let elapsed = reading.updatedAt.timeIntervalSince(start)
        guard elapsed >= 0, duration > 0 else { return nil }
        let remaining = max(0, 100 - used)
        elapsedPercent = 100 * elapsed / duration
        nextDayPercent = remaining * min(1, 86_400 / interval.end.timeIntervalSince(now))
        exhausted = remaining == 0
        // Ignore the opening burst and fluctuations within five percentage points.
        // Low remaining quota still warrants attention if it drops unusually fast.
        guard !exhausted, used >= elapsedPercent + 5,
              elapsed >= min(6 * 3600, duration * 0.05) || (used >= 90 && elapsed >= 600)
        else { projectedEnd = nil; earlyBy = nil; return }
        let end = start.addingTimeInterval(elapsed * 100 / used)
        let lead = interval.end.timeIntervalSince(end)
        guard end > now, lead >= min(6 * 3600, duration * 0.05) else {
            projectedEnd = nil; earlyBy = nil; return
        }
        projectedEnd = end
        earlyBy = lead
    }
}

/// An explicit start can shorten a scheduled week. When the only evidence is a
/// discontinuity, the first low reading is the cut and "after" bounds the uncertainty.
struct SubscriptionBoundary: Codable, Equatable, Sendable {
    let date: Date
    var after: Date?
}

struct SubscriptionObservation: Codable, Equatable, Sendable {
    let at: Date
    let used: Double
    // Only a midnight baseline can use a reading from another instant. Retain
    // its real capture time so carrying yesterday forward is always visible.
    var sampledAt: Date?
}

struct SubscriptionCycle: Codable, Equatable, Sendable {
    let lane: String
    var end: Date
    var observedAt: Date?
    var usedPercent: Double?
    // Optional for archives written before irregular resets were recorded.
    var start: SubscriptionBoundary?
    var baseline: SubscriptionObservation?

    var boundary: SubscriptionBoundary { start ?? .init(date: end.addingTimeInterval(-604_800)) }

    mutating func measure(at time: Date, used: Double, calendar: Calendar = .current) {
        let today = calendar.startOfDay(for: time)
        let last = observedAt.flatMap { at in usedPercent.map { SubscriptionObservation(at: at, used: $0) } }
        let first = baseline ?? last
        if boundary.date >= today, boundary.after == nil {
            // A confirmed reset starts its own ledger span, even in the middle of a day.
            baseline = .init(at: boundary.date, used: 0)
        } else if let first, first.at >= max(boundary.date, today), first.at <= time, used >= first.used,
                  first.sampledAt == nil || first.at == today {
            baseline = first
        } else if time.timeIntervalSince(today) < 60, boundary.date <= today {
            // Use the first provider sample in the midnight minute. Network and
            // queue latency must not move the beginning of the local ledger day.
            baseline = .init(at: today, used: used, sampledAt: time)
        } else if let last, last.at < today, last.at >= boundary.date, used >= last.used,
                  last.at >= calendar.startOfDay(for: today.addingTimeInterval(-1)) {
            // Use only the immediately preceding civil day and this cycle's last
            // actual reading, never its baseline or a previous day's estimate.
            baseline = .init(at: today, used: last.used, sampledAt: last.at)
        } else {
            // A first installation, missed full day or correction has no midnight value.
            baseline = .init(at: time, used: used)
        }
        observedAt = time
        usedPercent = used
    }
}

struct SubscriptionHistory: Codable, Equatable, Sendable {
    private struct Account: Codable, Equatable, Sendable {
        let seen: Date
        let weeks: [SubscriptionCycle]
        let notified: [String: Date]
    }

    private(set) var latest: SubscriptionReading
    private(set) var weeks: [SubscriptionCycle] = []
    private var notified: [String: Date] = [:]
    private var otherAccounts: [String: Account]?
    // A lone fixed day/month can also appear in a tool cell. Keep just its
    // active baseline, apart from the historical rows for weekly allowances.
    private var otherMeter: SubscriptionCycle?

    init(_ reading: SubscriptionReading) {
        latest = reading
        captureCycles()
    }

    /// While a Codex allowance is idle, the service can return "now + 7 days"
    /// on every read. The timestamps are in whole seconds and sampled separately.
    /// Such a deadline can move even though there has been no new reset.
    private static func idleCodexWeek(used: Double?, sampled: Date?, start: Date) -> Bool {
        guard used == 0, let sampled else { return false }
        return (0...2).contains(sampled.timeIntervalSince(start))
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        latest = try values.decode(SubscriptionReading.self, forKey: .latest)
        weeks = try values.decode([SubscriptionCycle].self, forKey: .weeks)
        notified = try values.decode([String: Date].self, forKey: .notified)
        otherAccounts = try values.decodeIfPresent([String: Account].self, forKey: .otherAccounts)
        otherMeter = try values.decodeIfPresent(SubscriptionCycle.self, forKey: .otherMeter)
        restoreIdleWeeks()
    }

    /// Older builds cut the week at every idle poll. Only join a chain of
    /// contiguous zero samples pegged to their own start, never a real gap,
    /// a measured short week, a reset receipt or another account/model pool.
    private mutating func restoreIdleWeeks() {
        guard latest.provider == "codex", latest.accountKey != nil, weeks.count >= 2 else { return }
        var removed = IndexSet()
        let receipts = latest.redeemedResets ?? []
        for slot in latest.windows.indices {
            let window = latest.windows[slot]
            guard window.isCodexMainWindow, window.windowMinutes == 10_080, !window.isRolling else { continue }
            let indices = weeks.indices.filter { weeks[$0].lane == window.historyKey }
            var pending: [Int] = []
            for (offset, index) in indices.enumerated() {
                let row = weeks[index]
                let idle = Self.idleCodexWeek(used: row.usedPercent, sampled: row.observedAt, start: row.boundary.date)
                if idle, let start = row.start, start.after == nil, let observed = row.observedAt,
                   row.end > observed, offset + 1 < indices.count,
                   weeks[indices[offset + 1]].start == .init(date: row.end),
                   let next = weeks[indices[offset + 1]].observedAt, next >= row.end,
                   next < start.date.addingTimeInterval(604_800),
                   !receipts.contains(where: { $0 >= start.date && $0 <= row.end }) {
                    pending.append(index)
                    continue
                }
                defer { pending.removeAll(keepingCapacity: true) }
                // Require two independent clock-following samples, even if
                // the app was closed before the first nonzero reading.
                guard pending.count >= 2 || idle, let first = pending.first, let zero = weeks[first].observedAt,
                      let at = row.observedAt, at >= row.boundary.date, at < row.end,
                      let used = row.usedPercent else { continue }
                var anchor = weeks[first].boundary
                if offset > pending.count {
                    let prior = indices[offset - pending.count - 1]
                    if weeks[prior].end == anchor.date, let high = weeks[prior].observedAt, high < zero,
                       let old = weeks[prior].usedPercent, Self.hasResetSignal(from: old, to: 0) {
                        weeks[prior].start = weeks[prior].boundary
                        weeks[prior].end = zero
                        anchor = .init(date: zero, after: high)
                    }
                }
                var joined = SubscriptionCycle(lane: row.lane, end: row.end, start: anchor)
                for part in pending {
                    if let time = weeks[part].observedAt { joined.measure(at: time, used: 0) }
                    removed.insert(part)
                }
                joined.measure(at: at, used: used)
                // Preserve a real midnight sample (or an earlier valid reading)
                // from the active row. Its first post-midnight poll is only a
                // fallback when the preceding zero can supply the midnight value.
                if let original = row.baseline, original.at > row.boundary.date,
                   let replayed = joined.baseline, original.at <= replayed.at {
                    joined.baseline = original
                }
                weeks[index] = joined
                if window.resetsAt == row.end { latest.windows[slot].cycleStart = anchor }
            }
        }
        if !removed.isEmpty { weeks = weeks.indices.compactMap { removed.contains($0) ? nil : weeks[$0] } }
    }

    private mutating func captureCycles() {
        let sampled = latest.updatedAt
        let oldest = sampled.addingTimeInterval(-12 * 604_800)
        weeks.removeAll { $0.end < oldest }
        otherAccounts = otherAccounts?.compactMapValues { record in
            let weeks = record.weeks.filter { $0.end >= oldest }
            let notified = record.notified.filter { $0.value > sampled }
            guard !weeks.isEmpty || !notified.isEmpty else { return nil }
            return Account(seen: record.seen, weeks: weeks, notified: notified)
        }
        guard !latest.isEstimated, !latest.isStale else { return }
        let previousMeter = otherMeter
        otherMeter = nil
        let comparison = latest.comparisonAllowance
        for index in latest.windows.indices {
            let lane = latest.windows[index]
            guard let used = lane.usedPercent, used.isFinite, used >= 0,
                  let scheduled = lane.interval(covering: sampled) else { continue }
            let mainCodex = latest.provider == "codex" && lane.isCodexMainWindow
            let redeemed = mainCodex ? latest.redeemedResets ?? [] : []
            // The reset deadline can be rounded to seconds while redeemed_at
            // retains fractions. Treat those as one cut, using the dated receipt.
            let precise = redeemed.first { abs($0.timeIntervalSince(scheduled.start)) < 1 && $0 <= sampled }
            let aligned = DateInterval(start: precise ?? scheduled.start, end: scheduled.end)
            let start: SubscriptionBoundary
            if latest.accountKey != nil, lane.isWeekly {
                start = record(lane: lane.historyKey, used: used, at: sampled, scheduled: aligned,
                               codexWeek: mainCodex && lane.windowMinutes == 10_080, resets: redeemed)
            } else {
                let last = redeemed.last { $0 > aligned.start && $0 <= sampled }
                start = .init(date: last ?? aligned.start)
            }
            if start.date != scheduled.start || start.after != nil { latest.windows[index].cycleStart = start }
            if latest.accountKey != nil, lane == comparison, !lane.isWeekly, (lane.windowMinutes ?? 0) >= 1_440 {
                var meter = SubscriptionCycle(lane: lane.historyKey, end: scheduled.end, start: start)
                if let previousMeter, previousMeter.lane == meter.lane, previousMeter.end == meter.end,
                   previousMeter.boundary == start { meter = previousMeter }
                meter.measure(at: sampled, used: used)
                otherMeter = meter
            }
        }
    }

    /// Keep the observed part of a shortened cycle. A revised deadline with
    /// overlapping observations alone is not evidence of a second allowance.
    private mutating func record(lane: String, used: Double, at now: Date, scheduled: DateInterval,
                                 codexWeek: Bool, resets: [Date]) -> SubscriptionBoundary {
        var current = SubscriptionCycle(lane: lane, end: scheduled.end, start: .init(date: scheduled.start))
        if let index = weeks.lastIndex(where: { $0.lane == lane }), weeks[index].end > scheduled.start {
            var last = weeks.remove(at: index)
            last.start = last.boundary
            // A floating deadline on either side of the first real use is
            // provisional. Keep the original observation and let an actual
            // drop or a dated receipt below establish the boundary.
            let floating = codexWeek && last.end > now && (
                Self.idleCodexWeek(used: used, sampled: now, start: scheduled.start) ||
                Self.idleCodexWeek(used: last.usedPercent, sampled: last.observedAt,
                                   start: last.end.addingTimeInterval(-604_800))
            )
            if let observed = last.observedAt, observed >= scheduled.start || floating {
                if last.end <= now {
                    current.start = .init(date: last.end)
                    weeks.append(last)
                } else {
                    current = last
                    current.end = scheduled.end
                }
            } else {
                // The new reset minus its duration falls between two readings.
                // The deadline changed early, so the previous period really was shorter.
                last.end = scheduled.start
                notified[lane] = nil
                if last.boundary.date < last.end { weeks.append(last) }
            }
        }
        // A late receipt can refine an approximate cut or the second-precision
        // deadline. Preserve every confirmed intervening cycle without inventing usage.
        let boundary = current.boundary
        let matches = resets.filter { time in
            if let after = boundary.after { return time > after && time <= boundary.date }
            return time == scheduled.start && abs(time.timeIntervalSince(boundary.date)) < 1
        }
        if let first = matches.first, let exact = matches.last {
            if let prior = weeks.lastIndex(where: { $0.lane == lane && $0.end == boundary.date }) {
                weeks[prior].end = first
            }
            for (from, to) in zip(matches, matches.dropFirst()) {
                weeks.append(.init(lane: lane, end: to, start: .init(date: from)))
            }
            current.start = .init(date: exact)
        }
        for time in resets where time > current.boundary.date && time <= now {
            var closed = current
            closed.end = time
            if let measured = closed.observedAt, measured >= time {
                closed.observedAt = nil
                closed.usedPercent = nil
                closed.baseline = nil
            }
            weeks.append(closed)
            current = .init(lane: lane, end: scheduled.end, start: .init(date: time))
            notified[lane] = nil
        }
        if let observed = current.observedAt, observed < now, let prior = current.usedPercent,
           Self.hasResetSignal(from: prior, to: used) {
            var closed = current
            closed.end = now
            weeks.append(closed)
            current = .init(lane: lane, end: scheduled.end, start: .init(date: now, after: observed))
            notified[lane] = nil
        }
        current.measure(at: now, used: used)
        weeks.append(current)
        return current.boundary
    }

    private static func hasResetSignal(from old: Double, to new: Double) -> Bool {
        // Fixed quotas can receive small corrections. Only a return to zero or
        // a large rollback towards zero warrants a provisional boundary.
        (new == 0 && old >= 1) || (old - new >= 5 && new <= min(10, old / 4))
    }

    /// Store only the weekly readings and alert state of known, inactive accounts.
    /// A switch always breaks the pair of samples required to trigger a new alert.
    private mutating func changeAccount(to next: SubscriptionReading, at now: Date) {
        var accounts = otherAccounts ?? [:]
        if let key = latest.accountKey, !weeks.isEmpty || !notified.isEmpty {
            accounts[key] = Account(seen: latest.updatedAt, weeks: weeks, notified: notified)
        }
        let restored = next.accountKey.flatMap { accounts.removeValue(forKey: $0) }
        weeks = restored?.weeks ?? []
        otherMeter = nil
        notified = restored?.notified.filter { $0.value > now } ?? [:]
        otherAccounts = Dictionary(uniqueKeysWithValues: accounts.sorted { $0.value.seen > $1.value.seen }
            .prefix(7).map { ($0.key, $0.value) })
        latest = next
        restoreIdleWeeks()
        captureCycles()
    }

    /// Two distinct, timely readings must agree. A failed, repeated or late fetch cannot confirm an alert.
    mutating func accept(_ next: SubscriptionReading, at now: Date, canNotify: Bool) -> SubscriptionWindow? {
        guard latest.provider == next.provider else { self = Self(next); return nil }
        guard let key = latest.accountKey, key == next.accountKey else {
            changeAccount(to: next, at: now)
            return nil
        }
        guard next.updatedAt >= latest.updatedAt else { return nil }
        let previous = latest
        latest = next
        captureCycles()
        notified = notified.filter { $0.value > now }
        guard canNotify, next.updatedAt.timeIntervalSince(previous.updatedAt) >= 60,
              previous.isFresh(at: now), next.isFresh(at: now) else { return nil }
        for window in latest.rankedRisks(at: now) {
            guard let reset = window.resetsAt, notified[window.historyKey] != reset,
                  let old = previous.windows.first(where: { $0.historyKey == window.historyKey && $0.resetsAt == reset }),
                  old.windowMinutes == window.windowMinutes, old.cycleStart == window.cycleStart,
                  let used = window.usedPercent, used >= (old.usedPercent ?? .infinity),
                  SubscriptionPace(old, reading: previous, now: previous.updatedAt)?.earlyBy != nil,
                  SubscriptionPace(window, reading: latest, now: now)?.earlyBy != nil else { continue }
            notified[window.historyKey] = reset
            return window
        }
        return nil
    }
}

struct SubscriptionRange: Codable, Hashable, Sendable {
    let fromMs: Int64
    let toMs: Int64

    init(from: Date, to: Date) {
        fromMs = Int64((from.timeIntervalSince1970 * 1000).rounded())
        toMs = Int64((to.timeIntervalSince1970 * 1000).rounded())
    }
}

/// An account movement and the disjoint ledger spans over which it was
/// observed. Neither today's token share nor a price can supply a percentage.
struct SubscriptionConsumption: Equatable, Sendable {
    let points: Double
    let ranges: [SubscriptionRange]
    enum Period: Equatable, Sendable {
        case day, partialDay, cycle
    }

    let period: Period
    var previousDaySample: Date?

    var isToday: Bool { period != .cycle }
}

extension SubscriptionHistory {
    func consumption(for window: SubscriptionWindow, now: Date, calendar: Calendar = .current) -> SubscriptionConsumption? {
        guard latest.isFresh(at: now), !latest.isEstimated, latest.windows.contains(window),
              calendar.isDate(latest.updatedAt, inSameDayAs: now),
              let interval = window.interval(covering: latest.updatedAt), interval.end > now,
              let used = window.usedPercent, used.isFinite, used >= 0 else { return nil }
        let today = calendar.startOfDay(for: now)
        if latest.accountKey != nil {
            var ranges: [SubscriptionRange] = []
            var previousDaySample: Date?
            var points: Double = 0
            let cycles = window.isWeekly ? weeks : otherMeter.map { [$0] } ?? []
            for cycle in cycles where cycle.lane == window.historyKey {
                guard let first = cycle.baseline, first.at >= max(cycle.boundary.date, today),
                      let last = cycle.observedAt, first.at < last, last <= latest.updatedAt,
                      let final = cycle.usedPercent, final >= first.used else { continue }
                // Do not interpolate through an unobserved reset. A completed cycle
                // contributes only through its last actual sample, not its deadline.
                let range = SubscriptionRange(from: first.at, to: last)
                guard range.fromMs < range.toMs else { continue }
                if first.at == today, let measured = first.sampledAt, measured < today {
                    previousDaySample = measured
                }
                points += final - first.used
                ranges.append(range)
            }
            if !ranges.isEmpty, points.isFinite, ranges.count <= 16 {
                let fullDay = SubscriptionRange(from: today, to: latest.updatedAt)
                let complete = ranges.first?.fromMs == fullDay.fromMs && ranges.last?.toMs == fullDay.toMs
                    && zip(ranges, ranges.dropFirst()).allSatisfy { $0.toMs == $1.fromMs }
                if complete || points > 0 {
                    return .init(points: points, ranges: ranges, period: complete ? .day : .partialDay,
                                 previousDaySample: previousDaySample)
                }
            }
        }
        // On the first reading there is no daily delta. An intact cycle can
        // still provide a comparison on demand, never a badge for today.
        guard used > 0, window.cycleStart?.after == nil else { return nil }
        let range = SubscriptionRange(from: interval.start, to: latest.updatedAt)
        guard range.fromMs < range.toMs else { return nil }
        return .init(points: used, ranges: [range], period: .cycle)
    }
}

struct SubscriptionUsageQuery: Encodable, Hashable, Sendable {
    let clients: [String]
    let providers: [String]
    let windows: [SubscriptionRange]
    var modelGroup: SubscriptionModelGroup?
}

struct SubscriptionUsageReport: Decodable, Equatable, Sendable {
    struct Total: Decodable, Equatable, Sendable {
        let fromMs: Int64
        let toMs: Int64
        let tokens: Int64
        let knownEstimatedCostUsd: Double?
        let unpricedTokens: Int64
        let recordCount: Int64
        let sourceRecordCount: Int64
    }
    let ledgerRevision: Int64
    let windows: [Total]

    func matches(_ query: SubscriptionUsageQuery) -> Bool {
        windows.count == query.windows.count && zip(windows, query.windows).allSatisfy {
            $0.fromMs == $1.fromMs && $0.toMs == $1.toMs
        }
    }
}

/// Historical percentages are last observations, never back-calculated from Tokens.
/// If the service has no dated weekly quota, the ledger comparison uses consecutive
/// seven-day intervals ending at the reading and does not imply any weekly allowance.
struct SubscriptionPeriods: Equatable, Sendable {
    struct Period: Equatable, Sendable {
        let start: Date
        let end: Date
        let usedPercent: Double?
        let observedAt: Date?
        var startAfter: Date?
        var endAfter: Date?
    }
    let resetAligned: Bool
    let periods: [Period]

    init(localAt now: Date) {
        // A failed sign-in or a service without an account endpoint must not hide the local ledger.
        self.init(history: nil, window: nil, cutoff: Date(timeIntervalSince1970: floor(now.timeIntervalSince1970 / 60) * 60))
    }

    init(history: SubscriptionHistory, window: SubscriptionWindow?) {
        self.init(history: history, window: window, cutoff: history.latest.updatedAt)
    }

    private init(history: SubscriptionHistory?, window: SubscriptionWindow?, cutoff: Date) {
        let week = window?.week(covering: cutoff)
        resetAligned = week != nil
        let observed = week == nil ? [] : (history?.weeks ?? []).filter { $0.lane == window?.historyKey }
        var result: [Period] = []
        var end = week?.end ?? cutoff
        var endAfter: Date?
        for index in 0..<5 {
            let current = index == 0 && week != nil
            let fallback = end.addingTimeInterval(-604_800)
            let recorded = observed.last { $0.end <= end && $0.end > fallback && $0.boundary.date < $0.end }
            // Missing weeks retain their calendar position. An observed short
            // cycle has its own start, not an extrapolated seven-day duration.
            let matched = current && recorded?.end != end ? nil : recorded
            let start = matched?.boundary.date ?? (current ? week?.start : nil) ?? fallback
            let until = index == 0 ? cutoff : (matched?.end ?? end)
            let startAfter = matched?.boundary.after
            result.append(.init(start: start, end: until,
                                usedPercent: current ? window?.usedPercent : matched?.usedPercent,
                                observedAt: current ? cutoff : matched?.observedAt,
                                startAfter: startAfter, endAfter: until == end ? endAfter : nil))
            end = start
            endAfter = startAfter
        }
        periods = result
    }

    func query(for scope: SubscriptionScope) -> SubscriptionUsageQuery? {
        let windows = periods.map { SubscriptionRange(from: $0.start, to: $0.end) }.filter { $0.toMs != $0.fromMs }
        guard !windows.isEmpty, windows.allSatisfy({ $0.fromMs > 0 && $0.toMs > $0.fromMs }) else { return nil }
        return .init(clients: scope.clients, providers: scope.providers, windows: windows, modelGroup: scope.modelGroup)
    }
}
