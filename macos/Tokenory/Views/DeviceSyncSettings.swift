// [INPUT]: Private-library state, ledger operations and deliberate user actions.
// [OUTPUT]: Sync and backup feedback in the existing descriptions, read-only checks for pending deletions.
// [POS]: Data and sync pane, active only while the user visits the pane.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

enum CloudStorageAction: Equatable {
    case delete, verifyDevice, verifyAll

    static func available(devicePending: Bool, allPending: Bool) -> [Self] {
        switch (devicePending, allPending) {
        case (false, false): [.delete]
        case (true, false): [.verifyDevice]
        case (false, true): [.verifyAll]
        case (true, true): [.verifyDevice, .verifyAll]
        }
    }
}

extension PrefSession {
    func dataCards() -> [NSView] {
        let cloud = store.cloud
        var cards: [NSView] = []
        if cloud.availableForLedger {
            cards.append(PrefRegion { [self] in syncControls(cloud) })
            cards.append(PrefRegion { [self] in storageControls(cloud) })
        } else {
            cards.append(Pref.card([Pref.row([Pref.symbol("icloud.slash"), Pref.note(L("cloud.default_ledger_only"), size: 13)])]))
        }
        cards.append(PrefRegion { [self] in importCard() })
        cards.append(PrefRegion { [self] in backupCard() })
        let path = store.dataDirectory
        cards.append(Pref.card([Pref.row([
            Pref.explanation(L("data.location"), path.path, selectable: true),
            Pref.button(L("data.finder")) { NSWorkspace.shared.open(path) }
        ], gap: 12, top: true)]))
        return cards
    }

    private func syncControls(_ sync: DeviceSyncStore) -> NSView {
        let toggle = Pref.toggle("settings.cloud", value: sync.enabled, enabled: !sync.managing) { value in
            Task {
                if value { await sync.enable() } else { await sync.stop() }
            }
        }
        let pending = sync.hasUnconfirmedDeviceDeletion || sync.hasUnconfirmedAllDeletion
        let refreshing = sync.busy || sync.managing
        var message = sync.message
        if pending, message == L("sync.issue.pendingDeletion") { message = nil }
        if sync.enabled, sync.managementError == nil, message == L("sync.issue.connection") {
            message = L("sync.automatic_retry")
        }
        var rows: [NSView] = [Pref.row([Pref.explanation(L("settings.cloud"), L("cloud.scope"), feedback: message,
                                                      selectable: true), toggle], gap: 16, top: true)]
        var status: [NSView] = []
        if let date = sync.lastContact { status.append(PrefSyncTime(date)) }
        if refreshing || (sync.enabled && !pending) || !status.isEmpty {
            status += [Pref.space(), Pref.activity(refreshing)]
            if sync.enabled && !pending {
                status.append(Pref.button(L("cloud.refresh"), enabled: !refreshing) { sync.refresh(localChanged: true) })
            }
            rows.append(Pref.row(status))
        }
        if sync.pausing { rows.append(Pref.note(L("cloud.pausing"))) }
        if let notice = sync.compatibilityNotice { rows.append(Pref.note(notice)) }
        return Pref.card(rows)
    }

    private func storageControls(_ sync: DeviceSyncStore) -> NSView {
        let available = CloudStorageAction.available(devicePending: sync.hasUnconfirmedDeviceDeletion,
                                                     allPending: sync.hasUnconfirmedAllDeletion)
        let controls: [NSView] = available.map { action in
            switch action {
            case .delete:
                return Pref.button(L("cloud.delete_data"), enabled: !sync.managing) { [weak self] in
                    self?.confirmCloudRemoval(sync)
                }
            case .verifyDevice, .verifyAll:
                let all = action == .verifyAll
                return Pref.button(L(all ? "cloud.checkAllDeletion" : "cloud.checkDeviceDeletion"), enabled: !sync.managing) {
                    Task { await sync.confirmPreviousDeletion(all: all) }
                }
            }
        }
        let actions = NSStackView(views: controls)
        actions.orientation = .vertical
        actions.alignment = .trailing
        actions.spacing = 8
        actions.setHuggingPriority(.required, for: .horizontal)
        return Pref.card([Pref.row([Pref.explanation(L("cloud.storage"), L("cloud.pauseNote"),
                                                feedback: available == [.delete] ? nil : L("sync.pending_note")), actions], gap: 16, top: true)])
    }

    private func confirmCloudRemoval(_ sync: DeviceSyncStore) {
        guard !sync.managing, !sync.hasUnconfirmedDeviceDeletion, !sync.hasUnconfirmedAllDeletion, let window else { return }
        let options = [L("cloud.deleteDevice"), L("cloud.deleteAll")]
        Pref.confirm(window, title: L("cloud.choose_delete_scope"), detail: "", actions: options) { index in
            let all = index == 1
            Pref.confirm(window, title: options[index], detail: L(all ? "cloud.confirmAll" : "cloud.confirmDevice"),
                         actions: [options[index]]) { _ in
                Task {
                    guard !sync.managing, !sync.hasUnconfirmedDeviceDeletion, !sync.hasUnconfirmedAllDeletion else { return }
                    await sync.delete(all: all)
                }
            }
        }
    }

    func backupCard() -> NSView {
        var note: String?
        var backupTitle = L("data.backup")
        var restoreTitle = L("data.restore")
        if let status = ledgerStatus {
            switch status.phase {
            case .pending, .succeeded: note = status.message
            case .failed(let detail):
                note = status.message + " " + detail
                if status.operation == .restore { restoreTitle = L("data.choose_backup") }
                else { backupTitle = L("export.choose_again") }
            }
        }
        let menu = Pref.menu(L("data.backup_management"), enabled: !busy, actions: [
            (backupTitle, backup), (restoreTitle, chooseRestore)
        ])
        let rows = [Pref.row([Pref.explanation(L("data.backups"), L("data.backup_note"), feedback: note, selectable: true),
                              Pref.activity(ledgerStatus?.isPending == true), menu], gap: 10, top: true)]
        return Pref.card(rows, gap: 12)
    }
}

private final class PrefSyncTime: NSTextField {
    private let date: Date
    private var timer: Task<Void, Never>?

    init(_ date: Date) {
        self.date = date
        super.init(frame: .zero)
        isEditable = false
        isBordered = false
        drawsBackground = false
        textColor = .secondaryLabelColor
        font = .systemFont(ofSize: 12)
        updateTime()
    }

    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.cancel()
        guard window != nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { return }
                guard self?.window != nil else { return }
                self?.updateTime()
            }
        }
    }

    private func updateTime() {
        let now = Date()
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Localization.locale
        let relative = now.timeIntervalSince(date) < 1 ? L("cloud.just_now") : formatter.localizedString(for: date, relativeTo: now)
        stringValue = LF("cloud.last", relative)
    }
}
