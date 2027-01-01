// [INPUT]: Statistics requests from the menu app and its one resident worker.
// [OUTPUT]: At most one disposable dashboard. A disconnect replays unconfirmed navigation. Enabling sync or subscriptions hands the page back to the host.
// [POS]: The host owns launch, account data, navigation and idle expiry. No second ledger.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Darwin
import Observation

/// A visible window has not necessarily reached the requested destination.
/// Keep commands received during handoff separate from replies still in flight.
struct DashboardPresentation {
    private(set) var current: DashboardCommand?
    private(set) var deferred: DashboardCommand?
    private(set) var navigation: Data?

    mutating func request(_ command: DashboardCommand, duringHandoff: Bool) {
        if case .show = command, case .navigate = deferred ?? current { return }
        if duringHandoff { deferred = command } else { current = command }
    }

    mutating func visible() {
        if case .navigate = current { return }
        current = .show
    }

    mutating func finished(_ id: UUID, cancelled: Bool = false) {
        if case .navigate(id, _) = current { current = cancelled ? nil : .show }
        if case .navigate(id, _) = deferred { deferred = .show }
    }

    mutating func snapshot(_ data: Data?, visible: Bool) {
        navigation = data ?? navigation
        // The child reports cancellation before closing. A navigation still
        // pending here belongs to a newer request than this snapshot.
        if case .navigate = current { return }
        if !visible { current = nil }
    }

    mutating func takeNavigation() -> Data? {
        defer { navigation = nil }
        return navigation
    }

    mutating func reset() {
        current = nil
        deferred = nil
    }
}

@MainActor
final class DashboardProcess {
    private var link: DashboardConnection?
    private var attachmentGeneration: UInt64 = 0
    private var observingHostFeatures = false
    private var handoffTimeout: Task<Void, Never>?
    private var hover: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var presentation = DashboardPresentation()
    private weak var delegate: AppDelegate?

    init(delegate: AppDelegate) { self.delegate = delegate }

    func hoverChanged(_ inside: Bool) {
        hover?.cancel()
        guard inside, link == nil else { return }
        // Crossing the HUD on the way to some other control should be free.
        hover = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(75)) } catch { return }
            _ = self?.open(nil)
        }
    }

    func languageChanged() { link?.send(.languageChanged) }
    func takeNavigation() -> Data? { presentation.takeNavigation() }
    func finishedNavigation(_ id: UUID) { presentation.finished(id) }

    // A nil request is speculative. A fast reopen must reuse the same window.
    func open(_ request: DashboardCommand?) -> Bool {
        hover?.cancel()
        let store = UsageStore.shared
        if let link, !store.connected || store.cloud.enabled || !store.subscriptions.selected.isEmpty || handoffTimeout != nil {
            if let request { presentation.request(request, duringHandoff: true) }
            requestHandoff(from: link)
            return true
        }
        guard store.connected, !store.cloud.enabled, store.subscriptions.selected.isEmpty else {
            stop()
            return false
        }
        if link == nil {
            guard let executable = Bundle.main.executableURL else { return false }
            do {
                let (host, child) = try DashboardConnection.pair()
                defer { try? child.close() }
                let process = Process()
                process.executableURL = executable
                process.environment = EngineClient.childEnvironment()
                process.qualityOfService = .userInitiated
                var arguments = [DashboardConnection.childArgument]
                for key in ["-AppleLanguages", "-AppleInterfaceStyle", "-AppleLocale"] {
                    if let i = CommandLine.arguments.firstIndex(of: key), i + 1 < CommandLine.arguments.count {
                        arguments += [key, CommandLine.arguments[i + 1]]
                    }
                }
                process.arguments = arguments
                process.standardInput = child
                try process.run()
                link = host
                connect(host, engine: store.engine)
                host.send(.prepare(navigation: presentation.navigation, page: store.dashboardPage))
                scheduleExpiry()
                if !observingHostFeatures { observeHostFeatures() }
            } catch { return false }
        }
        if let request {
            idle?.cancel()
            presentation.request(request, duringHandoff: false)
            link?.send(request)
        }
        return true
    }

    private func connect(_ host: DashboardConnection, engine: EngineClient) {
        attachmentGeneration += 1
        let attached = Task { [attachmentGeneration] in
            await engine.attachDashboard(host, generation: attachmentGeneration)
        }
        host.read({ [weak self] frame in
            await attached.value
            if frame.first == 33 {
                guard let message = try? JSONDecoder().decode(DashboardCommand.self, from: frame.dropFirst()) else {
                    host.disconnect()
                    return
                }
                await self?.handle(message, from: host)
            } else {
                await engine.forwardDashboardRequest(frame, from: host)
            }
        }, ended: { [weak self] in
            await attached.value
            await engine.detachDashboard(host)
            await self?.disconnected(host)
        })
    }

    private func handle(_ message: DashboardCommand, from host: DashboardConnection) {
        guard link === host else { return }
        switch message {
        case .visible:
            idle?.cancel()
            presentation.visible()
        case .closed(let data):
            presentation.snapshot(data, visible: false)
            if handoffTimeout == nil { scheduleExpiry() }
        case .handoff(let data, let visible) where handoffTimeout != nil:
            presentation.snapshot(data, visible: visible)
            resumeLocally()
        case .navigationResult(let id, let result):
            presentation.finished(id, cancelled: result == .cancelled)
            delegate?.finishLink(id, result)
        case .settings: delegate?.showSettings()
        case .subscriptions: delegate?.showSubscriptionSettings()
        case .recap(let year): delegate?.showAnnualRecap(year: year)
        case .update: UpdateChecker.shared.check()
        case .quit: NSApp.terminate(nil)
        default: host.disconnect()
        }
    }

    private func observeHostFeatures() {
        observingHostFeatures = true
        let enabled = withObservationTracking {
            UsageStore.shared.cloud.enabled || !UsageStore.shared.subscriptions.selected.isEmpty
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeHostFeatures() }
        }
        if enabled, let link { requestHandoff(from: link) }
    }

    private func requestHandoff(from host: DashboardConnection) {
        guard handoffTimeout == nil else { return }
        idle?.cancel()
        host.send(.requestHandoff)
        // A stalled or exiting child must not prevent opening the local window.
        handoffTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard let self, link === host else { return }
            resumeLocally()
        }
    }

    private func scheduleExpiry() {
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, presentation.current == nil, handoffTimeout == nil else { return }
            stop()
        }
    }

    private func disconnected(_ host: DashboardConnection) {
        // The last worker reply and the framing buffer have now left the socket.
        DispatchQueue.global(qos: .utility).async { _ = malloc_zone_pressure_relief(nil, 0) }
        guard link === host else { return }
        resumeLocally()
    }

    private func resumeLocally() {
        let interrupted = presentation.deferred ?? presentation.current
        let migrating = handoffTimeout != nil && presentation.deferred == nil
        stop()
        guard let interrupted else { return }
        // A transfer initiated from Settings must leave Settings in front.
        if migrating, case .show = interrupted {
            delegate?.presentLocally(interrupted, activate: false)
        } else {
            delegate?.presentLocally(interrupted)
        }
    }

    func stop() {
        hover?.cancel()
        idle?.cancel()
        handoffTimeout?.cancel()
        handoffTimeout = nil
        presentation.reset()
        link?.disconnect()
        link = nil
    }
}
