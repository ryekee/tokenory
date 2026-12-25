// [INPUT]: Sparkle 会话、更新清单、用户选择和应用语言。
// [OUTPUT]: 安装结果、可重试的失败指引、原生更新操作和菜单栏内联检查状态。
// [POS]: 在主线程协调菜单栏、设置和计划更新。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Combine
import Sparkle

@MainActor
final class UpdateChecker: NSObject, ObservableObject, SPUStandardUserDriverDelegate, SPUUpdaterDelegate {
    static let shared = UpdateChecker()
    static let intervalHours = [1, 6, 12, 24, 168]

    enum InlineStatus: Equatable {
        case idle
        case checking
        case upToDate
        case available(version: String)
        case failed(String)
    }

    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecksForUpdates = false
    @Published private(set) var checkIntervalHours = 24
    @Published private(set) var startupError: String?
    @Published private(set) var inlineStatus: InlineStatus = .idle
    @Published private(set) var canCheckInline = false
    let currentVersion: String
    private let baseFeedURL: URL?
    private(set) var updater: SPUUpdater!
    private var offerDriver: TokenoryUpdateDriver?
    private var outcomes: UpdateOutcomeTracker?
    private var reportFailure: ((UpdateOutcome) -> Void)?
    private var inlineResetTask: Task<Void, Never>?

    init(bundle: Bundle = .main, userDriver: (any SPUUserDriver)? = nil) {
        currentVersion = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        baseFeedURL = (bundle.object(forInfoDictionaryKey: "SUFeedURL") as? String).flatMap { URL(string: $0) }
        super.init()
        let driver: any SPUUserDriver
        if let userDriver {
            driver = userDriver
        } else {
            let custom = TokenoryUpdateDriver(hostBundle: bundle, delegate: self)
            offerDriver = custom
            driver = custom
        }
        updater = SPUUpdater(hostBundle: bundle, applicationBundle: bundle, userDriver: driver, delegate: self)
        // Public Release Asset API downloads require this content negotiation header.
        updater.httpHeaders = ["Accept": "application/octet-stream"]
        updater.publisher(for: \.canCheckForUpdates).assign(to: &$canCheckForUpdates)
        // A visible update window can be focused during a session. A silent probe needs its own session.
        $canCheckForUpdates.combineLatest(updater.publisher(for: \.sessionInProgress), $inlineStatus)
            .map { canCheck, inProgress, status in
                guard canCheck else { return false }
                if case .available = status { return true }
                return !inProgress && status != .checking
            }
            .removeDuplicates()
            .assign(to: &$canCheckInline)
        updater.publisher(for: \.automaticallyChecksForUpdates).assign(to: &$automaticallyChecksForUpdates)
        updater.publisher(for: \.updateCheckInterval).map { Int($0 / 3600) }.assign(to: &$checkIntervalHours)
    }

    func startForApplication(preview: Bool = false, reportFailure: @escaping (UpdateOutcome) -> Void) -> UpdateOutcome? {
        self.reportFailure = reportFailure
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let tracker = UpdateOutcomeTracker(defaults: .standard, build: Int(build ?? "") ?? 0)
        outcomes = tracker
        // A local preview must not consume or fabricate a real installation marker.
        let result: UpdateOutcome? = preview ? .success : tracker.launch()
        start()
        return result
    }

    func start() {
        do { try updater.start() }
        catch { startupError = L("recovery.updater") }
    }

    func check() {
        NSApp.activate(ignoringOtherApps: true)
        updater.checkForUpdates()
    }

    func previewOffer() {
        offerDriver?.presentPreview(installed: currentVersion)
    }

    /// Probes the appcast silently without presenting Sparkle's modal checking/up-to-date alerts.
    /// When an update has already been found, triggers the standard Sparkle install flow.
    func checkInline() -> Bool {
        guard canCheckInline else { return false }
        if case .available = inlineStatus {
            check()
            return true
        }
        inlineResetTask?.cancel()
        inlineResetTask = nil
        inlineStatus = .checking
        updater.checkForUpdateInformation()
        return false
    }

    private func scheduleInlineReset(after seconds: Double) {
        inlineResetTask?.cancel()
        inlineResetTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.inlineStatus = .idle
        }
    }

    func updater(_ updater: SPUUpdater, didFindValidUpdate item: SUAppcastItem) {
        inlineResetTask?.cancel()
        inlineResetTask = nil
        inlineStatus = .available(version: item.displayVersionString)
    }

    func updater(_ updater: SPUUpdater, userDidMake choice: SPUUserUpdateChoice, forUpdate item: SUAppcastItem,
                 state: SPUUserUpdateState) {
        outcomes?.requested(choice == .install ? item.displayVersionString : nil)
        if choice == .skip {
            inlineStatus = .idle
        }
    }

    func updater(_ updater: SPUUpdater, willInstallUpdate item: SUAppcastItem) {
        outcomes?.willInstall(build: item.versionString, version: item.displayVersionString)
    }

    func userDidCancelDownload(_ updater: SPUUpdater) {
        outcomes?.requested(nil)
    }

    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: (any Error)?) {
        // Sparkle reports an empty appcast result as an error, then completes the same cycle.
        let failure = error as NSError?
        if let outcome = outcomes?.finish(error: failure) {
            reportFailure?(outcome)
        }
        let noUpdate = failure?.domain == SUSparkleErrorDomain && failure?.code == Int(SUError.noUpdateError.rawValue)
        guard updateCheck == .updateInformation, inlineStatus == .checking else {
            if noUpdate, case .available = inlineStatus { inlineStatus = .idle }
            return
        }
        if noUpdate {
            inlineStatus = .upToDate
            scheduleInlineReset(after: 3.5)
        } else if failure != nil {
            inlineStatus = .failed(L("recovery.update_check"))
            scheduleInlineReset(after: 4)
        } else {
            inlineStatus = .idle
        }
    }

    func setAutomaticChecks(_ enabled: Bool) {
        updater.automaticallyChecksForUpdates = enabled
    }

    func setIntervalHours(_ hours: Int) {
        updater.updateCheckInterval = TimeInterval(hours * 3600)
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        // Sparkle can resolve system languages in the main feed. Explicit Tokenory choices
        // use a feed with only that translation, even when macOS is set to another language.
        let language = Localization.language
        guard language != .system, let baseFeedURL, baseFeedURL.lastPathComponent == "appcast.xml" else {
            return nil
        }
        return baseFeedURL.deletingLastPathComponent()
            .appendingPathComponent("appcast.\(language.rawValue).xml").absoluteString
    }

    // Sparkle presents scheduled updates behind other apps for this menu bar app.
    nonisolated var supportsGentleScheduledUpdateReminders: Bool { true }
}
