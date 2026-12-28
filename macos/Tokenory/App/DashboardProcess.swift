// [INPUT]: Statistics requests from the menu app and its one resident worker.
// [OUTPUT]: At most one disposable dashboard, with short-lived reuse and correlated navigation results.
// [POS]: The host owns launch, navigation and idle expiry. No shared files or second ledger.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Darwin

@MainActor
final class DashboardProcess {
    private var link: DashboardConnection?
    private var navigation: Data?
    private var hover: Task<Void, Never>?
    private var idle: Task<Void, Never>?
    private var presentation: DashboardCommand?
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

    // A nil request is speculative. A fast reopen must reuse the same window.
    func open(_ request: DashboardCommand?) -> Bool {
        hover?.cancel()
        let store = UsageStore.shared
        guard store.connected, !store.cloud.enabled else {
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
                host.send(.prepare(navigation: navigation, page: store.dashboardPage))
                scheduleExpiry()
            } catch { return false }
        }
        if let request {
            idle?.cancel()
            presentation = request
            link?.send(request)
        }
        return true
    }

    private func connect(_ host: DashboardConnection, engine: EngineClient) {
        let attached = Task { await engine.attachDashboard(host) }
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
            presentation = .show
        case .closed(let data):
            navigation = data
            presentation = nil
            scheduleExpiry()
        case .navigationResult(let id, let result):
            delegate?.finishLink(id, result)
        case .settings: delegate?.showSettings()
        case .recap(let year): delegate?.showAnnualRecap(year: year)
        case .update: UpdateChecker.shared.check()
        case .quit: NSApp.terminate(nil)
        default: host.disconnect()
        }
    }

    private func scheduleExpiry() {
        idle?.cancel()
        idle = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            guard let self, presentation == nil else { return }
            stop()
        }
    }

    private func disconnected(_ host: DashboardConnection) {
        // The last worker reply and the framing buffer have now left the socket.
        DispatchQueue.global(qos: .utility).async { _ = malloc_zone_pressure_relief(nil, 0) }
        guard link === host else { return }
        let interrupted = presentation
        stop()
        if let interrupted { delegate?.presentLocally(interrupted) }
    }

    func stop() {
        hover?.cancel()
        idle?.cancel()
        presentation = nil
        link?.disconnect()
        link = nil
    }
}
