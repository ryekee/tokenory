// [INPUT]: Fixed provider capture times, reset windows and local ledger reports.
// [OUTPUT]: Local day boundaries, missed snapshots, floating Codex deadlines, early resets, account separation, competing risks and warning deduplication.
// [POS]: No sign-in, live clock, notification permissions or personal ledger required.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import XCTest
@testable import Tokenory

final class SubscriptionUsageTests: XCTestCase {
    // Saturday, 2027-01-02 15:47:00.125 UTC. The provider week crosses New Year.
    private let reset = Date(timeIntervalSince1970: 1_798_904_820.125)
    private let day: TimeInterval = 86_400
    private var week: TimeInterval { 7 * day }
    private var now: Date { reset.addingTimeInterval(-3 * day) }

    private func lane(_ used: Double? = 72, minutes: Int? = 10_080, endOffset: TimeInterval? = 0,
                      id: String = "secondary", rolling: Bool = false) -> SubscriptionWindow {
        .init(id: id, title: nil, usedPercent: used, windowMinutes: minutes,
              resetsAt: endOffset.map { reset.addingTimeInterval($0) }, isRolling: rolling)
    }

    private func reading(_ time: Date, _ windows: SubscriptionWindow..., account: String? = "account-a",
                         provider: String = "codex", estimated: Bool = false, stale: Bool = false) -> SubscriptionReading {
        .init(provider: provider, accountKey: account, updatedAt: time, windows: windows,
              metrics: [], isEstimated: estimated, isStale: stale)
    }

    func testFeaturedWeekFollowsTheDurationInEitherSlotAndInNamedPools() {
        let short = lane(22, minutes: 300, endOffset: -3 * day + 60, id: "primary")
        XCTAssertEqual(reading(now, short, lane()).featured, lane())
        let primary = lane(0, id: "primary")
        XCTAssertEqual(reading(now, primary, lane(50, minutes: 300)).featured, primary)
        let named = lane(34, id: "extra:model")
        XCTAssertEqual(reading(now, short, lane(nil), named).featured, named)
        XCTAssertEqual(reading(now, short, lane(endOffset: -3 * day)).featured, short)
        XCTAssertNil(reading(now).featured)
        XCTAssertNil(lane(nil).remaining)
    }

    func testWindowsUseHalfOpenBoundsAndRequireAFixedCredibleDuration() {
        let start = reset.addingTimeInterval(-week)
        let weekly = lane()
        XCTAssertEqual(weekly.week(covering: start), DateInterval(start: start, end: reset))
        XCTAssertNil(weekly.week(covering: start.addingTimeInterval(-0.001)))
        XCTAssertNotNil(weekly.week(covering: reset.addingTimeInterval(-0.001)))
        XCTAssertNil(weekly.week(covering: reset))
        for invalid in [lane(endOffset: nil), lane(rolling: true), lane(minutes: nil),
                        lane(minutes: 0), lane(minutes: -1), lane(minutes: 527_041)] {
            XCTAssertNil(invalid.interval(covering: now))
        }
        let month = lane(minutes: 43_200)
        XCTAssertEqual(month.interval(covering: now)?.duration, 30 * day)
        XCTAssertNil(month.week(covering: now))
    }

    func testPaceUsesActualResetAndOffersOnlyTheRemainingAllowance() throws {
        let current = reading(now, lane())
        let pace = try XCTUnwrap(SubscriptionPace(lane(), reading: current, now: now))
        XCTAssertEqual(pace.elapsedPercent, 400.0 / 7, accuracy: 0.0001)
        XCTAssertEqual(pace.nextDayPercent, 28.0 / 3, accuracy: 0.0001)
        let expectedLead = week - 4 * day / 0.72
        XCTAssertEqual(try XCTUnwrap(pace.earlyBy), expectedLead, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(pace.projectedEnd).timeIntervalSince(reset), -expectedLead, accuracy: 0.001)
        let later = try XCTUnwrap(SubscriptionPace(lane(), reading: current, now: now.addingTimeInterval(900)))
        XCTAssertEqual(later.elapsedPercent, pace.elapsedPercent)
        XCTAssertEqual(later.nextDayPercent, 28 * day / (3 * day - 900), accuracy: 0.0001)

        let almostReset = reset.addingTimeInterval(-300)
        let last = try XCTUnwrap(SubscriptionPace(lane(97), reading: reading(almostReset, lane(97)), now: almostReset))
        XCTAssertEqual(last.nextDayPercent, 3)
        XCTAssertNil(last.earlyBy)
        for used in [100.0, 114.0] {
            let quota = lane(used)
            let empty = try XCTUnwrap(SubscriptionPace(quota, reading: reading(now, quota), now: now))
            XCTAssertTrue(empty.exhausted)
            XCTAssertEqual(quota.remaining, 0)
            XCTAssertEqual(empty.nextDayPercent, 0)
            XCTAssertNil(empty.projectedEnd)
        }
    }

    func testOpeningBurstAndMinorDifferencesStayQuietButRapidConsumptionCanWarn() throws {
        func pace(seconds: TimeInterval, used: Double) throws -> SubscriptionPace {
            let time = reset.addingTimeInterval(seconds - week)
            return try XCTUnwrap(SubscriptionPace(lane(used), reading: reading(time, lane(used)), now: time))
        }
        XCTAssertNil(try pace(seconds: 0, used: 0).earlyBy)
        XCTAssertNil(try pace(seconds: 599, used: 90).earlyBy)
        XCTAssertNil(try pace(seconds: 600, used: 89).earlyBy)
        XCTAssertNotNil(try pace(seconds: 600, used: 90).earlyBy)
        XCTAssertNil(try pace(seconds: 2 * 3600, used: 60).earlyBy)
        XCTAssertNil(try pace(seconds: week / 2, used: 54).earlyBy)
        XCTAssertNotNil(try pace(seconds: week / 2, used: 60).earlyBy)
        let short = lane(80, minutes: 300)
        let mid = reset.addingTimeInterval(-9_000)
        let shortPace = try XCTUnwrap(SubscriptionPace(short, reading: reading(mid, short), now: mid))
        XCTAssertEqual(shortPace.nextDayPercent, 20)
        XCTAssertNotNil(shortPace.earlyBy)
    }

    func testStaleEstimatedUndatedAndUnmeasuredReadingsDoNotPredict() {
        let current = reading(now, lane())
        XCTAssertTrue(current.isFresh(at: now.addingTimeInterval(2_700)))
        XCTAssertTrue(current.isFresh(at: now.addingTimeInterval(-60)))
        for time in [now.addingTimeInterval(2_701), now.addingTimeInterval(-61)] {
            XCTAssertNil(SubscriptionPace(lane(), reading: current, now: time))
        }
        let justBefore = reset.addingTimeInterval(-1)
        XCTAssertNil(SubscriptionPace(lane(), reading: reading(justBefore, lane()), now: reset))
        for sample in [reading(now, lane(), estimated: true), reading(now, lane(), stale: true)] {
            XCTAssertNil(SubscriptionPace(lane(), reading: sample, now: now))
            XCTAssertTrue(SubscriptionHistory(sample).weeks.isEmpty)
        }
        for pool in [lane(nil), lane(.infinity), lane(-1), lane(endOffset: nil), lane(rolling: true), lane(minutes: nil)] {
            XCTAssertNil(SubscriptionPace(pool, reading: reading(now, pool), now: now))
        }
    }

    func testWarningNeedsTwoFreshObservationsAndSurvivesRelaunchUntilReset() throws {
        var history = SubscriptionHistory(reading(now, lane()))
        XCTAssertNil(history.accept(reading(now, lane()), at: now, canNotify: true))
        let first = now.addingTimeInterval(30)
        XCTAssertNil(history.accept(reading(first, lane(73)), at: first, canNotify: true))
        XCTAssertNil(history.accept(reading(now, lane(99)), at: first, canNotify: true))
        XCTAssertEqual(history.latest.updatedAt, first)
        let next = first.addingTimeInterval(60)
        XCTAssertEqual(history.accept(reading(next, lane(74)), at: next, canNotify: true), lane(74))
        XCTAssertEqual(history.weeks.count, 1)
        XCTAssertEqual(history.weeks.first?.usedPercent, 74)

        let data = try JSONEncoder().encode(history)
        var restored = try JSONDecoder().decode(SubscriptionHistory.self, from: data)
        let later = next.addingTimeInterval(300)
        XCTAssertNil(restored.accept(reading(later, lane(75)), at: later, canNotify: true))
        let newTime = now.addingTimeInterval(week)
        let newPool = lane(76, endOffset: week)
        XCTAssertNil(restored.accept(reading(newTime, newPool), at: newTime, canNotify: true))
        let confirm = newTime.addingTimeInterval(300)
        XCTAssertEqual(restored.accept(reading(confirm, newPool), at: confirm, canNotify: true), newPool)
        XCTAssertEqual(restored.weeks.map(\.usedPercent), [75, 76])
    }

    func testAlertRequiresMatchingLanesOwnerCadenceAndNondecreasingEvidence() {
        let later = now.addingTimeInterval(300)
        let start = reading(now, lane())
        for previous in [reading(now, lane(22)), reading(now, lane(85)), reading(now, lane(id: "primary")),
                         reading(now, lane(rolling: true)), reading(now, lane(minutes: 43_200)),
                         reading(now, lane(endOffset: 3600)), reading(now, lane(), stale: true),
                         reading(now, lane(), estimated: true), reading(now.addingTimeInterval(-3_000), lane()),
                         reading(now, lane(), account: "other"), reading(now, lane(), provider: "other")] {
            var history = SubscriptionHistory(previous)
            XCTAssertNil(history.accept(reading(later, lane(78)), at: later, canNotify: true))
        }
        var history = SubscriptionHistory(start)
        XCTAssertNil(history.accept(reading(later, lane(78)), at: later, canNotify: false))
        let retry = later.addingTimeInterval(300)
        XCTAssertEqual(history.accept(reading(retry, lane(80)), at: retry, canNotify: true), lane(80))
    }

    func testSimultaneousRisksPrioritizeTheWeekWithoutSuppressingTheSeparateShortWindow() {
        let short = lane(80, minutes: 300, endOffset: -3 * day + 9_000, id: "primary")
        var history = SubscriptionHistory(reading(now, short, lane()))
        func refresh(_ seconds: TimeInterval) -> SubscriptionWindow? {
            let at = now.addingTimeInterval(seconds)
            return history.accept(reading(at, short, lane()), at: at, canNotify: true)
        }
        XCTAssertEqual(refresh(300), lane())
        XCTAssertEqual(refresh(600), short)
        XCTAssertNil(refresh(900))
        XCTAssertEqual(history.weeks.map(\.lane), ["secondary"])
    }

    func testAnonymousReadingsKeepTheCurrentRiskWithoutLinkingAccountsOrWeeks() {
        var history = SubscriptionHistory(reading(now, lane(), account: nil))
        let later = now.addingTimeInterval(120)
        let second = reading(later, lane(80), account: nil)
        XCTAssertNil(history.accept(second, at: later, canNotify: true))
        XCTAssertNotNil(SubscriptionPace(lane(80), reading: second, now: later)?.earlyBy)
        XCTAssertTrue(history.weeks.isEmpty)
        let comparison = SubscriptionPeriods(history: history, window: second.featured)
        XCTAssertEqual(comparison.periods.first?.usedPercent, 80)
        XCTAssertTrue(comparison.periods.dropFirst().allSatisfy { $0.usedPercent == nil })

        let earlier = reading(now.addingTimeInterval(-week), lane(88, endOffset: -week))
        for changed in [reading(now, lane(), account: nil), reading(now, lane(), account: "account-b"),
                        reading(now, lane(), provider: "claude")] {
            var owned = SubscriptionHistory(earlier)
            XCTAssertNil(owned.accept(changed, at: now, canNotify: true))
            XCTAssertEqual(owned.latest, changed)
            XCTAssertEqual(owned.weeks, SubscriptionHistory(changed).weeks)
        }
    }

    func testRevisitingAnAccountRestoresOnlyItsWeeksAndDoesNotRepeatItsWarning() throws {
        let lastWeek = now.addingTimeInterval(-week)
        var history = SubscriptionHistory(reading(lastWeek, lane(56, endOffset: -week)))
        func accept(_ offset: Double, percent: Double, owner: String?) -> SubscriptionWindow? {
            let time = now.addingTimeInterval(offset)
            return history.accept(reading(time, lane(percent), account: owner), at: time, canNotify: true)
        }
        XCTAssertNil(accept(0, percent: 75, owner: "account-a"))
        XCTAssertEqual(accept(120, percent: 76, owner: "account-a"), lane(76))
        XCTAssertNil(accept(240, percent: 82, owner: "account-b"))
        XCTAssertEqual(history.weeks.map(\.usedPercent), [82])
        XCTAssertEqual(accept(360, percent: 84, owner: "account-b"), lane(84))
        XCTAssertNil(accept(480, percent: 91, owner: nil))
        XCTAssertTrue(history.weeks.isEmpty)
        history = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(history))
        XCTAssertNil(accept(600, percent: 77, owner: "account-a"))
        XCTAssertNil(accept(720, percent: 78, owner: "account-a"))
        XCTAssertEqual(history.weeks.map(\.usedPercent), [56, 78])
        XCTAssertNil(accept(840, percent: 85, owner: "account-b"))
        XCTAssertNil(accept(960, percent: 86, owner: "account-b"))
        XCTAssertEqual(history.weeks.map(\.usedPercent), [86])
    }

    func testTiedWeeklyCadenceSurfacesTheMostConstrainedPoolFirst() {
        let main = lane(72)
        let model = lane(95, id: "extra:model")
        let short = lane(97, minutes: 300, endOffset: -3 * day + 9_000, id: "primary")
        let sample = reading(now, main, short, model)
        XCTAssertEqual(sample.featured, model)
        XCTAssertEqual(sample.rankedRisks(at: now), [model, main, short])
        var history = SubscriptionHistory(sample)
        let next = now.addingTimeInterval(120)
        XCTAssertEqual(history.accept(reading(next, main, short, model), at: next, canNotify: true), model)
        let later = next.addingTimeInterval(120)
        XCTAssertEqual(history.accept(reading(later, main, short, model), at: later, canNotify: true), main)
    }

    func testChangingModelFamilyInAPositionalSlotBreaksContinuity() {
        var first = lane(76, id: "tertiary")
        first.modelGroup = .opus
        var second = first
        second.modelGroup = .sonnet
        var history = SubscriptionHistory(reading(now, first, provider: "claude"))
        let next = now.addingTimeInterval(300)
        XCTAssertNil(history.accept(reading(next, second, provider: "claude"), at: next, canNotify: true))
        let after = now.addingTimeInterval(week)
        var following = lane(80, endOffset: week, id: "tertiary")
        following.modelGroup = .fable
        _ = history.accept(reading(after, following, provider: "claude"), at: after, canNotify: true)
        XCTAssertNil(SubscriptionPeriods(history: history, window: following).periods[1].usedPercent)
    }

    func testHistoricalComparisonUsesTheLastObservationPerWeekAndLeavesGaps() {
        let old = now.addingTimeInterval(-2 * week)
        var history = SubscriptionHistory(reading(old, lane(40, endOffset: -2 * week)))
        let last = old.addingTimeInterval(day)
        _ = history.accept(reading(last, lane(66, endOffset: -2 * week),
                                   lane(91, endOffset: -2 * week, id: "extra:review")), at: last, canNotify: false)
        _ = history.accept(reading(now, lane()), at: now, canNotify: false)
        let comparison = SubscriptionPeriods(history: history, window: lane())
        XCTAssertTrue(comparison.resetAligned)
        XCTAssertEqual(comparison.periods.map(\.usedPercent), [72, nil, 66, nil, nil])
        XCTAssertEqual(comparison.periods.map(\.observedAt), [now, nil, last, nil, nil])
        XCTAssertEqual(comparison.periods[2].end, reset.addingTimeInterval(-2 * week))
    }

    func testExplicitlyShortenedWeekUsesReportedDurationWithoutRelabelingOtherQuotas() throws {
        let start = now.addingTimeInterval(-day)
        let before = start.addingTimeInterval(-60)
        var history = SubscriptionHistory(reading(before, lane(87)))
        let shortened = SubscriptionWindow(id: "secondary", title: "Weekly", usedPercent: 25,
                                           windowMinutes: 4 * 1_440, resetsAt: reset, isRolling: false)
        _ = history.accept(reading(now, shortened), at: now, canNotify: false)
        let current = try XCTUnwrap(history.latest.featured)
        XCTAssertEqual(current.week(covering: now)?.duration, 4 * day)
        let periods = SubscriptionPeriods(history: history, window: current)
        XCTAssertTrue(periods.resetAligned)
        XCTAssertEqual(periods.periods[0].start, start)
        XCTAssertEqual(periods.periods[1].end, start)
        XCTAssertEqual(periods.periods[1].usedPercent, 87)
        XCTAssertNil(lane(minutes: 4 * 1440).week(covering: now))
        XCTAssertEqual(SubscriptionPace(current, reading: history.latest, now: now)?.elapsedPercent, 25)
    }

    func testShiftedResetKeepsTheShortenedCycleAndTheRealIdleGap() throws {
        for shift: TimeInterval in [-3_600, 3_600] {
            let then = now.addingTimeInterval(-week)
            let deadline = reset.addingTimeInterval(-week + shift)
            var history = SubscriptionHistory(reading(then, lane(34, endOffset: -week + shift)))
            _ = history.accept(reading(now, lane()), at: now, canNotify: false)
            let comparison = SubscriptionPeriods(history: history, window: lane())
            let previous = comparison.periods[1]
            XCTAssertEqual(previous.usedPercent, 34)
            XCTAssertEqual(previous.observedAt, then)
            XCTAssertEqual(previous.start, deadline.addingTimeInterval(-week))
            XCTAssertEqual(previous.end, min(deadline, reset.addingTimeInterval(-week)))
            XCTAssertLessThanOrEqual(previous.end, comparison.periods[0].start)
            let query = try XCTUnwrap(comparison.query(for: .init(clients: ["codex"], providers: [])))
            XCTAssertLessThanOrEqual(query.windows[1].toMs, query.windows[0].fromMs)
        }
    }

    private func codexWeek(_ used: Double, starting start: Date) -> SubscriptionWindow {
        lane(used, endOffset: start.timeIntervalSince(reset) + week)
    }

    func testIdleCodexDeadlineFollowsTheClockWithoutStartingAWeekOnEveryPoll() throws {
        let high = Calendar.current.startOfDay(for: now).addingTimeInterval(8 * 3600)
        let firstZero = high.addingTimeInterval(905)
        var history = SubscriptionHistory(reading(high, lane(100)))
        for index in 0..<14 {
            let at = firstZero.addingTimeInterval(Double(index * 905))
            let idle = codexWeek(0, starting: at.addingTimeInterval(-Double(index % 2)))
            _ = history.accept(reading(at, idle), at: at, canNotify: true)
        }
        XCTAssertEqual(history.weeks.count, 2)
        history = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(history))
        let activated = firstZero.addingTimeInterval(12_600)
        let latest = activated.addingTimeInterval(3600)
        let active = codexWeek(3, starting: activated)
        _ = history.accept(reading(latest, active), at: latest, canNotify: true)
        let window = try XCTUnwrap(history.latest.featured)
        let comparison = SubscriptionPeriods(history: history, window: window)
        XCTAssertEqual(comparison.periods.map(\.usedPercent), [3, 100, nil, nil, nil])
        XCTAssertEqual(window.cycleStart, .init(date: firstZero, after: high))
        XCTAssertEqual(window.resetsAt, activated.addingTimeInterval(week))
        XCTAssertEqual(comparison.periods[1].endAfter, high)
        let query = try XCTUnwrap(comparison.query(for: .init(clients: ["codex"], providers: [])))
        XCTAssertEqual(query.windows.first, .init(from: firstZero, to: latest))
        XCTAssertEqual(query.windows[1].toMs, query.windows[0].fromMs)
        let today = try XCTUnwrap(history.consumption(for: window, now: latest))
        XCTAssertEqual(today.points, 3)
        XCTAssertEqual(today.ranges, [.init(from: firstZero, to: latest)])
    }

    private func restoreSplitHistory(_ reading: SubscriptionReading, _ rows: [SubscriptionCycle]) throws -> SubscriptionHistory {
        struct Legacy: Encodable {
            let latest: SubscriptionReading
            let weeks: [SubscriptionCycle]
            let notified: [String: Date] = [:]
        }
        let bytes = try JSONEncoder().encode(Legacy(latest: reading, weeks: rows))
        return try JSONDecoder().decode(SubscriptionHistory.self, from: bytes)
    }

    func testLegacyIdleCodexFragmentsAreJoinedBeforeRefreshAndStayJoined() throws {
        let high = Calendar.current.startOfDay(for: now).addingTimeInterval(8 * 3600)
        let first = high.addingTimeInterval(900)
        let second = first.addingTimeInterval(300)
        let start = second.addingTimeInterval(84)
        let latest = start.addingTimeInterval(600)
        let fragments = [
            SubscriptionCycle(lane: "secondary", end: first, observedAt: high, usedPercent: 100,
                              start: .init(date: reset.addingTimeInterval(-week))),
            SubscriptionCycle(lane: "secondary", end: second, observedAt: first.addingTimeInterval(1),
                              usedPercent: 0, start: .init(date: first), baseline: .init(at: first, used: 0)),
            SubscriptionCycle(lane: "secondary", end: start, observedAt: second, usedPercent: 0,
                              start: .init(date: second), baseline: .init(at: second, used: 0)),
            SubscriptionCycle(lane: "secondary", end: start.addingTimeInterval(week), observedAt: latest,
                              usedPercent: 3, start: .init(date: start), baseline: .init(at: start, used: 0))
        ]
        let sample = reading(latest, codexWeek(3, starting: start))
        let restored = try restoreSplitHistory(sample, fragments)
        let anchor = first.addingTimeInterval(1)
        XCTAssertEqual(restored.weeks.map(\.usedPercent), [100, 3])
        XCTAssertEqual(restored.weeks.first?.end, anchor)
        XCTAssertEqual(restored.latest.featured?.cycleStart, .init(date: anchor, after: high))
        XCTAssertEqual(restored.weeks.last?.baseline, .init(at: anchor, used: 0))
        let reloaded = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(restored))
        XCTAssertEqual(reloaded, restored)

        var waiting = Array(fragments.prefix(3))
        waiting[2].end = second.addingTimeInterval(week)
        let idle = try restoreSplitHistory(reading(second, codexWeek(0, starting: second)), waiting)
        XCTAssertEqual(idle.weeks.map(\.usedPercent), [100, 0])
        XCTAssertEqual(idle.latest.featured?.cycleStart, .init(date: anchor, after: high))

        var redeemed = sample
        redeemed.redeemedResets = [second]
        XCTAssertEqual(try restoreSplitHistory(redeemed, fragments).weeks, fragments)
        let unrelated = reading(latest, codexWeek(3, starting: start), provider: "claude")
        XCTAssertEqual(try restoreSplitHistory(unrelated, fragments).weeks, fragments)
        var gap = fragments
        gap[1].end = second.addingTimeInterval(-30)
        XCTAssertEqual(try restoreSplitHistory(sample, gap).weeks, gap)

        // A wake after the old deadline must match live collection, even
        // when the next week's start was rounded just before that deadline.
        let shifted = second.addingTimeInterval(week - 1)
        let wake = reading(shifted.addingTimeInterval(60), codexWeek(3, starting: shifted))
        waiting[2].end = shifted
        waiting.append(try XCTUnwrap(SubscriptionHistory(wake).weeks.first))
        let expired = try restoreSplitHistory(wake, waiting)
        XCTAssertEqual(expired.weeks.map(\.usedPercent), [100, 0, 3])
        XCTAssertEqual(expired.weeks.last?.boundary.date, shifted)
    }

    func testCodexIdlePollsKeepLateCardReceiptsAndRealExpiry() throws {
        let zero = now.addingTimeInterval(120)
        let next = zero.addingTimeInterval(300)
        let firstCard = now.addingTimeInterval(45)
        let secondCard = zero.addingTimeInterval(90)
        var history = SubscriptionHistory(reading(now, lane(100)))
        for at in [zero, next] {
            _ = history.accept(reading(at, codexWeek(0, starting: at)), at: at, canNotify: false)
        }
        let active = next.addingTimeInterval(325)
        var sample = reading(active, codexWeek(2, starting: active.addingTimeInterval(-125)))
        sample.redeemedResets = [firstCard, secondCard]
        _ = history.accept(sample, at: active, canNotify: false)
        XCTAssertEqual(history.weeks.map(\.usedPercent), [100, nil, 2])
        XCTAssertEqual(history.weeks.map(\.end), [firstCard, secondCard, active.addingTimeInterval(week - 125)])
        XCTAssertEqual(history.latest.featured?.cycleStart, .init(date: secondCard))
        let reloaded = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(reloaded, history)

        var expired = SubscriptionHistory(reading(zero, codexWeek(0, starting: zero)))
        let later = zero.addingTimeInterval(week + 300)
        _ = expired.accept(reading(later, codexWeek(1, starting: later)), at: later, canNotify: false)
        XCTAssertEqual(expired.weeks.map(\.usedPercent), [0, 1])
        XCTAssertEqual(expired.weeks.first?.end, zero.addingTimeInterval(week))
        XCTAssertEqual(expired.weeks.last?.boundary.date, later)
    }

    func testFirstUseAfterIdleMidnightKeepsTheLastRealZeroAsDailyBaseline() throws {
        let midnight = Calendar.current.startOfDay(for: now)
        let high = midnight.addingTimeInterval(-1800)
        let lastZero = midnight.addingTimeInterval(-300)
        let at = midnight.addingTimeInterval(1800)
        for start in [midnight.addingTimeInterval(-60), midnight.addingTimeInterval(600)] {
            var history = SubscriptionHistory(reading(high, lane(100)))
            var oldRows = history.weeks
            let first = midnight.addingTimeInterval(-900)
            let samples = [reading(first, codexWeek(0, starting: first)),
                           reading(lastZero, codexWeek(0, starting: lastZero)),
                           reading(at, codexWeek(2, starting: start))]
            for sample in samples {
                // Legacy history clipped each row to the next proposed start.
                let row = try XCTUnwrap(SubscriptionHistory(sample).weeks.first)
                oldRows[oldRows.count - 1].end = row.boundary.date
                oldRows.append(row)
                _ = history.accept(sample, at: sample.updatedAt, canNotify: false)
            }
            let window = try XCTUnwrap(history.latest.featured)
            let today = try XCTUnwrap(history.consumption(for: window, now: at))
            XCTAssertEqual(history.weeks.count, 2)
            XCTAssertEqual(today.period, .day)
            XCTAssertEqual(today.points, 2)
            XCTAssertEqual(today.previousDaySample, lastZero)
            XCTAssertEqual(today.ranges, [.init(from: midnight, to: at)])
            let restored = try restoreSplitHistory(try XCTUnwrap(samples.last), oldRows)
            XCTAssertEqual(restored, history)
        }
    }

    func testEarlyNewDeadlineRetainsPriorUseAndDoesNotMoveOlderCycles() throws {
        let t = now.addingTimeInterval(-week)
        var history = SubscriptionHistory(reading(t, lane(41, endOffset: -week)))
        _ = history.accept(reading(now, lane(86)), at: now, canNotify: false)
        let early = now.addingTimeInterval(123.875)
        let newLane = lane(2, endOffset: early.timeIntervalSince(reset) + week)
        let measured = early.addingTimeInterval(300)
        XCTAssertNil(history.accept(reading(measured, newLane), at: measured, canNotify: true))
        let periods = SubscriptionPeriods(history: history, window: newLane).periods
        XCTAssertEqual(periods.map(\.usedPercent), [2, 86, 41, nil, nil])
        XCTAssertEqual(periods[0].start, early)
        XCTAssertEqual(periods[1].end, early)
        XCTAssertEqual(periods[1].start, reset.addingTimeInterval(-week))
        XCTAssertEqual(periods[2].end, periods[1].start)
        XCTAssertEqual(periods[1].observedAt, now)
        XCTAssertNil(periods[0].startAfter)
    }

    func testRedeemedCardsSplitOneScheduledWeekExactlyOnceAcrossLaunchAndRearmWarning() throws {
        var history = SubscriptionHistory(reading(now, lane(82)))
        let warning = now.addingTimeInterval(60)
        XCTAssertNotNil(history.accept(reading(warning, lane(83)), at: warning, canNotify: true))
        let first = warning.addingTimeInterval(20.875)
        let second = first.addingTimeInterval(8_000)
        let next = second.addingTimeInterval(300)
        var sample = reading(next, lane(6), lane(16, id: "extra:reviews"))
        sample.redeemedResets = [first, second]
        XCTAssertNil(history.accept(sample, at: next, canNotify: true))
        XCTAssertNil(history.accept(sample, at: next, canNotify: true))
        XCTAssertEqual(history.latest.windows.first?.cycleStart?.date, second)
        XCTAssertNil(history.latest.windows.last?.cycleStart)
        history = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(history))
        let late = second.addingTimeInterval(30_000)
        XCTAssertNil(history.accept(reading(late, lane(74)), at: late, canNotify: true))
        let confirm = late.addingTimeInterval(300)
        XCTAssertNotNil(history.accept(reading(confirm, lane(75)), at: confirm, canNotify: true))
        let selected = try XCTUnwrap(history.latest.featured)
        let pace = try XCTUnwrap(SubscriptionPace(selected, reading: history.latest, now: confirm))
        XCTAssertEqual(pace.elapsedPercent, 100 * confirm.timeIntervalSince(second) / reset.timeIntervalSince(second), accuracy: 0.0001)
        let comparison = SubscriptionPeriods(history: history, window: selected)
        let records = comparison.periods
        XCTAssertEqual(records.map(\.usedPercent), [75, nil, 83, nil, nil])
        XCTAssertEqual(records[0].start, second)
        XCTAssertEqual(records[1].start, first)
        XCTAssertEqual(records[2].start, reset.addingTimeInterval(-week))
        let query = try XCTUnwrap(comparison.query(for: .init(clients: ["codex"], providers: [])))
        for (recent, earlier) in zip(query.windows, query.windows.dropFirst()) {
            XCTAssertEqual(earlier.toMs, recent.fromMs)
        }
        XCTAssertEqual(query.windows[1].fromMs, Int64((first.timeIntervalSince1970 * 1000).rounded()))
    }

    func testCardAndRoundedNewDeadlineShareTheExactMillisecondBoundaryEvenWhenTheReceiptIsLate() throws {
        for fraction: Double in [-0.375, 0.625] {
            for delayed in [true, false] {
                let cut = now.addingTimeInterval(120)
                let receipt = cut.addingTimeInterval(fraction)
                let measured = cut.addingTimeInterval(90)
                let deadline = cut.timeIntervalSince(reset) + week
                var history = SubscriptionHistory(reading(now, lane(84)))
                if delayed {
                    _ = history.accept(reading(measured, lane(1, endOffset: deadline)), at: measured, canNotify: false)
                }
                let later = measured.addingTimeInterval(300)
                var sample = reading(later, lane(3, endOffset: deadline))
                sample.redeemedResets = [receipt]
                _ = history.accept(sample, at: later, canNotify: true)
                _ = history.accept(sample, at: later, canNotify: true)
                let selected = try XCTUnwrap(history.latest.featured)
                let periods = SubscriptionPeriods(history: history, window: selected).periods
                XCTAssertEqual(history.weeks.count, 2)
                XCTAssertEqual(periods.map(\.usedPercent), [3, 84, nil, nil, nil])
                XCTAssertEqual(periods[0].start, receipt)
                XCTAssertEqual(periods[1].end, receipt)
                XCTAssertEqual(selected.interval(covering: later)?.start, receipt)
            }
        }
    }

    func testMultipleLateReceiptsPreserveTheUnmeasuredCycleBetweenCards() throws {
        var history = SubscriptionHistory(reading(now, lane(87)))
        let observed = now.addingTimeInterval(900)
        _ = history.accept(reading(observed, lane(0)), at: observed, canNotify: false)
        let next = observed.addingTimeInterval(150)
        let first = now.addingTimeInterval(120)
        let second = now.addingTimeInterval(720)
        var sample = reading(next, lane(3))
        sample.redeemedResets = [first, second]
        _ = history.accept(sample, at: next, canNotify: false)
        _ = history.accept(sample, at: next, canNotify: false)
        let rows = SubscriptionPeriods(history: history, window: history.latest.featured).periods
        XCTAssertEqual(history.weeks.count, 3)
        XCTAssertEqual(rows.map(\.usedPercent), [3, nil, 87, nil, nil])
        XCTAssertEqual(rows[0].start, second)
        XCTAssertEqual(rows[1].start, first)
        XCTAssertEqual(rows[1].end, second)
        XCTAssertEqual(rows[2].end, first)
        XCTAssertNil(rows[0].startAfter)
    }

    func testSameDeadlineRollbackIsBoundedAndLateRedemptionRefinesItWithoutAnotherSplit() throws {
        var history = SubscriptionHistory(reading(now, lane(72)))
        let prior = now.addingTimeInterval(120)
        _ = history.accept(reading(prior, lane(71)), at: prior, canNotify: true)
        XCTAssertEqual(history.weeks.count, 1, "A small correction is not a reset")
        let observed = now.addingTimeInterval(480)
        _ = history.accept(reading(observed, lane(1)), at: observed, canNotify: true)
        var rows = SubscriptionPeriods(history: history, window: history.latest.featured).periods
        XCTAssertEqual(rows[0].start, observed)
        XCTAssertEqual(rows[0].startAfter, prior)
        XCTAssertEqual(rows[1].end, observed)
        XCTAssertEqual(rows[1].endAfter, prior)
        XCTAssertEqual(rows[1].usedPercent, 71)
        XCTAssertEqual(rows[1].observedAt, prior)
        let later = observed.addingTimeInterval(300)
        var refined = reading(later, lane(4))
        let actual = prior.addingTimeInterval(90)
        refined.redeemedResets = [actual]
        _ = history.accept(refined, at: later, canNotify: true)
        rows = SubscriptionPeriods(history: history, window: history.latest.featured).periods
        XCTAssertEqual(rows[0].start, actual)
        XCTAssertNil(rows[0].startAfter)
        XCTAssertEqual(rows[1].end, actual)
        XCTAssertNil(rows[1].endAfter)
        XCTAssertEqual(rows.map(\.usedPercent), [4, 71, nil, nil, nil])
        XCTAssertEqual(history.weeks.count, 2)
    }

    func testLastObservationOnlyArchiveUpgradesWithoutLosingTheOldBoundary() throws {
        let original = SubscriptionHistory(reading(now, lane(88)))
        let bytes = try JSONEncoder().encode(original)
        var old = try XCTUnwrap(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        var record = try XCTUnwrap((old["weeks"] as? [[String: Any]])?.first)
        record["start"] = nil
        record["baseline"] = nil
        old["weeks"] = [record]
        var history = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONSerialization.data(withJSONObject: old))
        let next = now.addingTimeInterval(600)
        _ = history.accept(reading(next, lane(0)), at: next, canNotify: false)
        let periods = SubscriptionPeriods(history: history, window: history.latest.featured).periods
        XCTAssertEqual(periods[1].start, reset.addingTimeInterval(-week))
        XCTAssertEqual(periods[1].usedPercent, 88)
        XCTAssertEqual(periods[1].end, next)
    }

    func testFirstReadingInMidnightMinuteWinsOverYesterdayAndSurvivesRestart() throws {
        let day = Calendar.current.startOfDay(for: now)
        let midnightSample = day.addingTimeInterval(7)
        let followUp = day.addingTimeInterval(34)
        let current = day.addingTimeInterval(3_600)
        var history = SubscriptionHistory(reading(day.addingTimeInterval(-80), lane(60)))
        _ = history.accept(reading(midnightSample, lane(62)), at: midnightSample, canNotify: false)
        _ = history.accept(reading(followUp, lane(63)), at: followUp, canNotify: false)
        history = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(history))
        XCTAssertEqual(history.weeks.last?.baseline, .init(at: day, used: 62, sampledAt: midnightSample))
        _ = history.accept(reading(current, lane(70)), at: current, canNotify: false)
        let delta = try XCTUnwrap(history.consumption(for: lane(70), now: current))
        XCTAssertEqual(delta.period, .day)
        XCTAssertNil(delta.previousDaySample)
        XCTAssertEqual(delta.points, 8)
        XCTAssertEqual(delta.ranges, [.init(from: day, to: current)])
        XCTAssertNil(history.consumption(for: lane(70), now: current.addingTimeInterval(2_701)))
    }

    func testWakeUsesYesterdaysLastRealSampleButQueriesOnlyToday() throws {
        let calendar = Calendar.current
        let day = calendar.startOfDay(for: now)
        let evening = day.addingTimeInterval(-5_400)
        let wake = day.addingTimeInterval(7_200)
        var history = SubscriptionHistory(reading(evening.addingTimeInterval(-300), lane(48)))
        _ = history.accept(reading(evening, lane(60)), at: evening, canNotify: false)
        _ = history.accept(reading(day.addingTimeInterval(-100), lane(65), stale: true), at: day, canNotify: false)
        history = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(history))
        _ = history.accept(reading(wake, lane(66)), at: wake, canNotify: false)
        let initial = try XCTUnwrap(history.consumption(for: lane(66), now: wake))
        XCTAssertEqual(initial.period, .day)
        XCTAssertEqual(initial.previousDaySample, evening)
        XCTAssertEqual(initial.points, 6)
        XCTAssertEqual(initial.ranges, [.init(from: day, to: wake)])
        history = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(history))
        let later = wake.addingTimeInterval(120)
        _ = history.accept(reading(later, lane(70)), at: later, canNotify: false)
        let delta = try XCTUnwrap(history.consumption(for: lane(70), now: later))
        XCTAssertEqual(delta.points, 10)
        XCTAssertEqual(delta.previousDaySample, evening)
        XCTAssertEqual(delta.ranges, [.init(from: day, to: later)])
        let tomorrow = try XCTUnwrap(calendar.date(byAdding: .day, value: 1, to: day))
        let next = tomorrow.addingTimeInterval(3_600)
        _ = history.accept(reading(next, lane(71)), at: next, canNotify: false)
        let following = try XCTUnwrap(history.consumption(for: lane(71), now: next))
        XCTAssertEqual(following.points, 1, "Carry the latest measured value, never the previous baseline")
        XCTAssertEqual(following.previousDaySample, later)
        XCTAssertEqual(following.ranges, [.init(from: tomorrow, to: next)])
    }

    func testYesterdayEvenWhenFreshCannotLabelTodayBeforeWakeRefresh() {
        let day = Calendar.current.startOfDay(for: now)
        let history = SubscriptionHistory(reading(day.addingTimeInterval(-12), lane(64)))
        XCTAssertNil(history.consumption(for: lane(64), now: day.addingTimeInterval(3)))
    }

    func testMonthlyCarryUsesTheLastRealReadingAfterAnEstimatedResponse() throws {
        let day = Calendar.current.startOfDay(for: now)
        let midnight = day.addingTimeInterval(5)
        let previous = day.addingTimeInterval(-700)
        let morning = day.addingTimeInterval(5_400)
        let final = lane(48, minutes: 43_200)
        var history = SubscriptionHistory(reading(previous, lane(44, minutes: 43_200), provider: "copilot"))
        let estimate = reading(midnight, lane(46, minutes: 43_200), provider: "copilot", estimated: true)
        _ = history.accept(estimate, at: midnight, canNotify: false)
        _ = history.accept(reading(morning, final, provider: "copilot"), at: morning, canNotify: false)
        let value = try XCTUnwrap(history.consumption(for: final, now: morning))
        XCTAssertEqual(value.period, .day)
        XCTAssertEqual(value.previousDaySample, previous)
        XCTAssertEqual(value.points, 4)
        XCTAssertEqual(value.ranges, [.init(from: day, to: morning)])
        XCTAssertTrue(history.weeks.isEmpty)
    }

    func testNoDailyBadgeFromSkippedDayChangedAccountOrCorrection() throws {
        let day = Calendar.current.startOfDay(for: now)
        let missed = Calendar.current.startOfDay(for: day.addingTimeInterval(-1)).addingTimeInterval(-1)
        let wake = day.addingTimeInterval(2_000)
        let now = wake.addingTimeInterval(120)
        for old in [reading(missed, lane(44)), reading(day.addingTimeInterval(-1), lane(52), account: "different"),
                    reading(day.addingTimeInterval(-1), lane(73)), reading(day.addingTimeInterval(-1), lane(44), estimated: true)] {
            var history = SubscriptionHistory(old)
            _ = history.accept(reading(wake, lane(72)), at: wake, canNotify: false)
            XCTAssertEqual(history.consumption(for: lane(72), now: wake)?.period, .cycle)
            _ = history.accept(reading(now, lane(74)), at: now, canNotify: false)
            let delta = try XCTUnwrap(history.consumption(for: lane(74), now: now))
            XCTAssertEqual(delta.period, .partialDay)
            XCTAssertEqual(delta.ranges, [.init(from: wake, to: now)])
            XCTAssertEqual(delta.points, 2)
            XCTAssertNil(delta.previousDaySample)
        }
    }

    func testOvernightRedemptionCutsOffYesterdayAndPreservesLocalDayBounds() throws {
        let day = Calendar.current.startOfDay(for: now)
        let wake = day.addingTimeInterval(7_200)
        for offset: TimeInterval in [-600, 0, 600] {
            let reset = day.addingTimeInterval(offset)
            var history = SubscriptionHistory(reading(day.addingTimeInterval(-3_600), lane(75)))
            var current = reading(wake, lane(3))
            current.redeemedResets = [reset]
            _ = history.accept(current, at: wake, canNotify: false)
            let active = try XCTUnwrap(history.latest.featured)
            let value = try XCTUnwrap(history.consumption(for: active, now: wake))
            XCTAssertNil(value.previousDaySample)
            XCTAssertEqual(value.period, offset < 0 ? .cycle : offset == 0 ? .day : .partialDay)
            XCTAssertEqual(value.ranges, [.init(from: reset, to: wake)])
            XCTAssertEqual(value.points, 3)
        }
    }

    func testMidnightDoesNotSubstituteTheWholeWeekForZeroChange() throws {
        let day = Calendar.current.startOfDay(for: now)
        let later = day.addingTimeInterval(2_700)
        var history = SubscriptionHistory(reading(day, lane(72)))
        _ = history.accept(reading(later, lane(72)), at: later, canNotify: false)
        let daily = try XCTUnwrap(history.consumption(for: lane(72), now: later))
        XCTAssertEqual(daily.period, .day)
        XCTAssertEqual(daily.points, 0)
        XCTAssertEqual(daily.ranges, [.init(from: day, to: later)])
    }

    func testYesterdayUsesCalendarDatesAcrossBothDaylightSavingChanges() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        for (month, date, hours) in [(3, 9, 23), (11, 2, 25)] {
            let today = try XCTUnwrap(calendar.date(from: .init(year: 2026, month: month, day: date)))
            let yesterday = try XCTUnwrap(calendar.date(byAdding: .day, value: -1, to: today))
            XCTAssertEqual(today.timeIntervalSince(yesterday), Double(hours * 3_600))
            for offset: TimeInterval in [-1, 1] {
                let sample = yesterday.addingTimeInterval(offset)
                var cycle = SubscriptionCycle(lane: "weekly", end: today.addingTimeInterval(3 * day))
                cycle.measure(at: sample, used: 42, calendar: calendar)
                let wake = today.addingTimeInterval(3_600)
                cycle.measure(at: wake, used: 50, calendar: calendar)
                XCTAssertEqual(cycle.baseline?.at, offset > 0 ? today : wake)
                XCTAssertEqual(cycle.baseline?.sampledAt, offset > 0 ? sample : nil)
            }
        }
    }

    func testDailyConsumptionDoesNotBridgeTheUnmeasuredGapAroundACard() throws {
        let base = Calendar.current.startOfDay(for: now).addingTimeInterval(600)
        let last = base.addingTimeInterval(1_800)
        let resetCard = last.addingTimeInterval(300)
        let end = resetCard.addingTimeInterval(900)
        var history = SubscriptionHistory(reading(base, lane(74)))
        _ = history.accept(reading(last, lane(78)), at: last, canNotify: false)
        var redeemed = reading(end, lane(3))
        redeemed.redeemedResets = [resetCard]
        _ = history.accept(redeemed, at: end, canNotify: false)
        let active = try XCTUnwrap(history.latest.featured)
        let movement = try XCTUnwrap(history.consumption(for: active, now: end))
        XCTAssertEqual(movement.period, .partialDay)
        XCTAssertEqual(movement.points, 7)
        XCTAssertEqual(movement.ranges, [.init(from: base, to: last), .init(from: resetCard, to: end)])
        XCTAssertTrue(movement.isToday)
        let later = end.addingTimeInterval(45)
        _ = history.accept(reading(later, lane(86), account: "different"), at: later, canNotify: false)
        XCTAssertFalse(try XCTUnwrap(history.consumption(for: lane(86), now: later)).isToday)
    }

    func testMonthlyMeterSupportsDailyComparisonWithoutCreatingWeekRecords() throws {
        let first = Calendar.current.startOfDay(for: now).addingTimeInterval(3_600)
        let second = first.addingTimeInterval(900)
        var history = SubscriptionHistory(reading(first, lane(44, minutes: 43_200), provider: "copilot"))
        history = try JSONDecoder().decode(SubscriptionHistory.self, from: JSONEncoder().encode(history))
        let selected = lane(46, minutes: 43_200)
        _ = history.accept(reading(second, selected, provider: "copilot"), at: second, canNotify: false)
        let delta = try XCTUnwrap(history.consumption(for: selected, now: second))
        XCTAssertTrue(history.weeks.isEmpty)
        XCTAssertTrue(delta.isToday)
        XCTAssertEqual(delta.ranges, [.init(from: first, to: second)])
        XCTAssertEqual(delta.points, 2)
        let third = second.addingTimeInterval(900)
        _ = history.accept(reading(third, selected, account: "b", provider: "copilot"), at: third, canNotify: false)
        XCTAssertFalse(try XCTUnwrap(history.consumption(for: selected, now: third)).isToday)
        let fourth = third.addingTimeInterval(60)
        let revised = lane(47, minutes: 43_200, endOffset: 1_800)
        _ = history.accept(reading(fourth, revised, account: "b", provider: "copilot"), at: fourth, canNotify: false)
        XCTAssertFalse(try XCTUnwrap(history.consumption(for: revised, now: fourth)).isToday)
    }

    func testCorrectionsUnknownOwnersAndEstimatesCannotSupplyDailyDeltas() throws {
        let time = Calendar.current.startOfDay(for: now).addingTimeInterval(2_000)
        let later = time.addingTimeInterval(120)
        for sample in [reading(later, lane(76), estimated: true), reading(later, lane(76), stale: true),
                       reading(later, lane(76), account: nil), reading(later, lane(71))] {
            var history = SubscriptionHistory(reading(time, lane(72)))
            _ = history.accept(sample, at: later, canNotify: false)
            let selected = try XCTUnwrap(history.latest.featured)
            XCTAssertNotEqual(history.consumption(for: selected, now: later)?.isToday, true)
        }
    }

    func testRepeatedWeeklyRefreshesKeepABoundedHistory() {
        var history = SubscriptionHistory(reading(now, lane()))
        for index in 1...18 {
            let offset = Double(index) * week
            let date = now.addingTimeInterval(offset)
            let sample = reading(date, lane(Double(index), endOffset: offset))
            _ = history.accept(sample, at: date, canNotify: false)
            _ = history.accept(sample, at: date, canNotify: false)
        }
        XCTAssertTrue(history.weeks.allSatisfy { $0.end >= history.latest.updatedAt.addingTimeInterval(-12 * week) })
        XCTAssertEqual(Set(history.weeks.map(\.end)).count, history.weeks.count)
        let visible = SubscriptionPeriods(history: history, window: history.latest.featured)
        XCTAssertEqual(visible.periods.map(\.usedPercent), [18, 17, 16, 15, 14])
    }

    func testNoWeeklyQuotaUsesConsecutiveSevenDayRangesEvenAfterChangingCadence() {
        let earlier = now.addingTimeInterval(-2 * week)
        var history = SubscriptionHistory(reading(earlier, lane(endOffset: -2 * week)))
        let short = lane(minutes: 300, endOffset: -3 * day + 120)
        _ = history.accept(reading(now, short), at: now, canNotify: false)
        for pool in [short, lane(endOffset: nil), lane(rolling: true), nil] {
            let comparison = SubscriptionPeriods(history: history, window: pool)
            XCTAssertFalse(comparison.resetAligned)
            for (index, period) in comparison.periods.enumerated() {
                XCTAssertEqual(period.end, now.addingTimeInterval(-Double(index) * week))
                XCTAssertEqual(period.end.timeIntervalSince(period.start), week)
                XCTAssertNil(period.usedPercent)
                XCTAssertNil(period.observedAt)
            }
        }
    }

    func testQueryRespectsTheCaptureCutoffAndKeepsPastWeeksAtTheExactReset() throws {
        let scope = try XCTUnwrap(SubscriptionScope.local(for: "codex"))
        let periods = SubscriptionPeriods(history: .init(reading(now, lane())), window: lane())
        let query = try XCTUnwrap(periods.query(for: scope))
        XCTAssertEqual(query.clients, scope.clients)
        XCTAssertEqual(query.providers, scope.providers)
        XCTAssertEqual(query.windows.count, 5)
        XCTAssertEqual(query.windows[0].fromMs, 1_798_300_020_125)
        XCTAssertEqual(query.windows[0].toMs, 1_798_645_620_125)
        for (recent, prior) in zip(query.windows, query.windows.dropFirst()) {
            XCTAssertEqual(prior.toMs, recent.fromMs)
        }
        let newWindow = lane(0, endOffset: week)
        let justReset = SubscriptionPeriods(history: .init(reading(reset, newWindow)), window: newWindow)
        let past = try XCTUnwrap(justReset.query(for: scope))
        XCTAssertEqual(past.windows.count, 4)
        XCTAssertEqual(past.windows.first?.toMs, 1_798_904_820_125)
        XCTAssertTrue(past.windows.allSatisfy { $0.fromMs < $0.toMs })
    }

    func testLedgerReportKeepsMissingAndPartialEstimatesDistinctAndRejectsWrongBounds() throws {
        let data = Data(#"""
        {"ledgerRevision":17,"windows":[
          {"fromMs":2000,"toMs":3000,"tokens":30,"knownEstimatedCostUsd":0.24,
           "unpricedTokens":12,"recordCount":2,"sourceRecordCount":1},
          {"fromMs":1000,"toMs":2000,"tokens":8,"knownEstimatedCostUsd":null,
           "unpricedTokens":8,"recordCount":1,"sourceRecordCount":0}
        ]}
        """#.utf8)
        let report = try JSONDecoder().decode(SubscriptionUsageReport.self, from: data)
        XCTAssertEqual(report.ledgerRevision, 17)
        XCTAssertEqual(report.windows[0].knownEstimatedCostUsd, 0.24)
        XCTAssertEqual(report.windows[0].unpricedTokens, 12)
        XCTAssertEqual(report.windows[0].sourceRecordCount, 1)
        XCTAssertNil(report.windows[1].knownEstimatedCostUsd)
        let ranges = [2, 1].map {
            SubscriptionRange(from: Date(timeIntervalSince1970: Double($0)), to: Date(timeIntervalSince1970: Double($0 + 1)))
        }
        func matches(_ windows: [SubscriptionRange]) -> Bool {
            report.matches(.init(clients: ["codex"], providers: [], windows: windows))
        }
        XCTAssertTrue(matches(ranges))
        XCTAssertFalse(matches(ranges.reversed()))
        XCTAssertFalse(matches([ranges[0]]))
        let shifted = SubscriptionRange(from: Date(timeIntervalSince1970: 2), to: Date(timeIntervalSince1970: 3.001))
        XCTAssertFalse(matches([shifted, ranges[1]]))
    }
}
