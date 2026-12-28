// [INPUT]: Visible dashboard scope, tool and session selection, shared menu and speed HUD demand and worker collection notifications.
// [OUTPUT]: Cancellable menu and conversation reads, full-day summaries and independent paging by turn slice, records and timing.
// [POS]: Dashboard eviction drops page data. Navigation can move between dashboard processes independently of menu/HUD demand.
import Foundation
import Observation

@MainActor @Observable
final class ConversationStore {
    typealias Load = @Sendable (ConversationQuery) async throws -> ConversationReport
    @ObservationIgnored private let load: Load
    @ObservationIgnored private var menuTask: Task<Void, Never>?
    @ObservationIgnored private var pageTask: Task<Void, Never>?
    @ObservationIgnored private var menuExpiry: Task<Void, Never>?
    @ObservationIgnored private var pageExpiry: Task<Void, Never>?
    @ObservationIgnored private var lastRevision: Int64?
    @ObservationIgnored private var speedVisible = false
    @ObservationIgnored private var detailsVisible = false
    private var liveRequested: Bool { menuVisible || speedVisible }
    @ObservationIgnored private var menuVisible = false
    @ObservationIgnored private var pageVisible = false
    @ObservationIgnored private var filter = UsageFilter()
    @ObservationIgnored private var listOffset = 0
    @ObservationIgnored private var requestOffset = 0
    @ObservationIgnored private var turnOffset = 0
    @ObservationIgnored private var search = ""
    private(set) var live: [ConversationSummary] = []
    private(set) var report: ConversationReport?
    private(set) var error: String?
    private(set) var threadID: UsageConversation.ID?
    private(set) var showingTimings = false
    private var isCodexHistory: Bool { threadID?.client == "codex" && turnID == nil }
    private(set) var selectedTurn: ConversationTurn.Selection?
    var turnID: String? { selectedTurn?.id }
    private(set) var offset = 0
    var searchText: String { search }

    init(load: @escaping Load) { self.load = load }

    struct Navigation: Codable, Equatable {
        let filter: UsageFilter
        let search: String
        let thread: UsageConversation.ID?
        let turn: ConversationTurn.Selection?
        let timings: Bool
        let listOffset: Int
        let requestOffset: Int
        let turnOffset: Int
    }

    var navigation: Navigation {
        Navigation(filter: filter, search: search, thread: threadID, turn: selectedTurn, timings: showingTimings,
                   listOffset: listOffset, requestOffset: requestOffset, turnOffset: turnOffset)
    }

    // Restore before the view activates. showPage will reconcile the current date
    // and filters and issue a single request for the actual destination.
    func restoreNavigation(_ saved: Navigation) {
        guard !pageVisible else { return }
        filter = saved.filter
        search = saved.search
        threadID = saved.thread
        selectedTurn = saved.turn
        showingTimings = saved.timings
        listOffset = saved.listOffset
        requestOffset = saved.requestOffset
        turnOffset = saved.turnOffset
        navigate()
    }

    func prepareMenu() async {
        setMenuVisible(true)
        await menuTask?.value
    }

    func setMenuVisible(_ visible: Bool) {
        guard menuVisible != visible else { return }
        menuVisible = visible
        updateDemand()
    }

    func setSpeedDemand(_ enabled: Bool, details: Bool = false) {
        guard speedVisible != enabled || detailsVisible != details else { return }
        let needed = liveRequested
        let wasFull = menuVisible || detailsVisible
        speedVisible = enabled
        detailsVisible = enabled && details
        if needed != liveRequested || wasFull != (menuVisible || detailsVisible) { updateDemand() }
    }

    private func updateDemand() {
        menuTask?.cancel()
        menuExpiry?.cancel()
        if liveRequested {
            live.removeAll { ($0.expiresMs ?? 0) <= Int64(Date.now.timeIntervalSince1970 * 1000) }
            refreshMenu()
        }
    }

    func showPage(filter value: UsageFilter) {
        var next = value
        next.conversation = nil
        next.offset = 0
        next.limit = ConversationQuery.pageSize
        let changed = filter != next
        filter = next
        if changed { listOffset = 0 }
        let resume = !pageVisible
        pageVisible = true
        if changed && threadID == nil { navigate() }
        else if resume { refreshPage() }
    }

    func pause() {
        pageVisible = false
        pageTask?.cancel()
        pageExpiry?.cancel()
    }

    func releasePage() {
        guard !pageVisible else { return }
        report = nil
        error = nil
    }

    func ledgerChanged(revision: Int64?) {
        if let revision, lastRevision == revision { return }
        changed(revision: revision)
    }

    func changed(revision: Int64? = nil) {
        lastRevision = revision
        if liveRequested { refreshMenu() }
        if pageVisible { refreshPage() }
    }

    func reset() {
        menuTask?.cancel()
        pageTask?.cancel()
        pageExpiry?.cancel()
        menuExpiry?.cancel()
        live = []
        report = nil
        error = L("status.stopped")
    }

    func find(_ text: String) {
        guard text != search else { return }
        search = text
        listOffset = 0
        navigate(debounce: true)
    }

    func open(_ id: UsageConversation.ID?) {
        threadID = id
        selectedTurn = nil
        showingTimings = false
        requestOffset = 0
        turnOffset = 0
        navigate()
    }

    func selectTurn(_ selection: ConversationTurn.Selection?) {
        selectedTurn = selection
        requestOffset = 0
        navigate()
    }

    func showTimings(_ enabled: Bool) {
        showingTimings = enabled
        turnOffset = 0
        navigate()
    }

    func page(to value: Int) {
        guard value >= 0 else { return }
        if threadID == nil { listOffset = value }
        else if isCodexHistory || showingTimings { turnOffset = value }
        else { requestOffset = value }
        if isCodexHistory { offset = turnOffset }
        else { navigate() }
    }

    private func navigate(debounce: Bool = false) {
        if threadID == nil { offset = listOffset }
        else if isCodexHistory || showingTimings { offset = turnOffset }
        else { offset = requestOffset }
        error = nil
        report = nil
        refreshPage(debounce: debounce)
    }

    private func expire(_ summaries: [ConversationSummary], menu: Bool) -> Task<Void, Never>? {
        guard let deadline = summaries.compactMap(\.expiresMs).min() else { return nil }
        let delay = max(0.1, Double(deadline) / 1000 - Date.now.timeIntervalSince1970)
        return Task { [weak self] in
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            if menu { self?.refreshMenu() } else { self?.refreshPage() }
        }
    }

    private func refreshMenu() {
        guard liveRequested else { return }
        let light = !menuVisible && !detailsVisible
        menuTask?.cancel()
        menuTask = Task { [weak self, load] in
            guard !Task.isCancelled else { return }
            let response = try? await load(ConversationQuery(activeOnly: true, speedOnly: light))
            guard let self, !Task.isCancelled, liveRequested else { return }
            let now = Int64(Date.now.timeIntervalSince1970 * 1000)
            let next = (response?.sessions ?? live).filter { ($0.expiresMs ?? 0) > now }
            if next != live { live = next }
            menuExpiry?.cancel()
            menuExpiry = expire(next, menu: true)
        }
    }

    func refreshPage(debounce: Bool = false) {
        guard pageVisible else { return }
        pageTask?.cancel()
        pageExpiry?.cancel()
        let query = ConversationQuery(filter: filter, search: threadID == nil ? search : "",
                                      threadId: threadID?.sessionId, threadClient: threadID?.client,
                                      timingsOnly: showingTimings, turnId: turnID, turnDate: selectedTurn?.date, offset: offset)
        pageTask = Task { [weak self, load] in
            do {
                if debounce { try await Task.sleep(for: .milliseconds(180)) }
                try Task.checkCancellation()
                let response = try await load(query)
                guard let self, !Task.isCancelled, pageVisible else { return }
                if showingTimings && response.timings.isEmpty && offset == 0 {
                    showTimings(false)
                    return
                }
                let count: Int
                if let selectedTurn { count = response.turns.first(where: { $0.selection == selectedTurn })?.records ?? 0 }
                else if threadID == nil { count = response.total }
                else if isCodexHistory { count = response.turns.count }
                else if showingTimings { count = response.sessions.first?.turnCount ?? 0 }
                else { count = response.sessions.first?.records ?? 0 }
                if offset > 0 && offset >= count {
                    page(to: max(0, (count - 1) / ConversationQuery.pageSize) * ConversationQuery.pageSize)
                    if !isCodexHistory { return }
                }
                if report?.sessions != response.sessions || report?.turns != response.turns || report?.days != response.days ||
                    report?.details != response.details || report?.timings != response.timings || report?.total != response.total {
                    report = response
                }
                if error != nil { error = nil }
                pageExpiry = expire(response.sessions, menu: false)
            } catch {
                guard !Task.isCancelled else { return }
                self?.error = UserFacingError.message(error)
            }
        }
    }
}
