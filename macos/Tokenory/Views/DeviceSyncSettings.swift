// [INPUT]: Private-library state, ledger operations and deliberate user actions.
// [OUTPUT]: iCloud controls, storage, import and backup cards with non-destructive defaults.
// [POS]: Data and sync pane, active only while the user visits the pane.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit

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
        var rows: [NSView] = [Pref.row([Pref.explanation(L("settings.cloud"), L("cloud.scope")), toggle], gap: 16, top: true)]
        if sync.enabled || sync.busy || sync.managing || sync.lastContact != nil {
            var status: [NSView] = []
            if let date = sync.lastContact { status.append(PrefSyncTime(date)) }
            status += [Pref.space(), Pref.activity(sync.busy || sync.managing)]
            if sync.enabled {
                status.append(Pref.button(L("cloud.refresh"), enabled: !sync.busy && !sync.managing) {
                    sync.refresh(localChanged: true)
                })
            }
            rows.append(Pref.row(status))
        }
        if sync.pausing { rows.append(Pref.note(L("cloud.pausing"))) }
        if let message = sync.message { rows.append(Pref.warning(message)) }
        if let notice = sync.compatibilityNotice { rows.append(Pref.note(notice)) }
        return Pref.card(rows)
    }

    private func storageControls(_ sync: DeviceSyncStore) -> NSView {
        let options = [L("cloud.deleteDevice"), L("cloud.deleteAll")]
        let removal = Pref.button(L("cloud.delete_data"), enabled: !sync.managing) { [weak self] in
            guard !sync.managing, let window = self?.window else { return }
            Pref.confirm(window, title: L("cloud.choose_delete_scope"), detail: "", actions: options) { index in
                let all = index == 1
                Pref.confirm(window, title: options[index], detail: L(all ? "cloud.confirmAll" : "cloud.confirmDevice"),
                             actions: [options[index]]) { _ in
                    guard !sync.managing else { return }
                    Task { await sync.delete(all: all) }
                }
            }
        }
        var controls: [NSView] = [removal]
        if sync.hasUnconfirmedDeviceDeletion {
            controls.append(Pref.button(L("cloud.checkDeviceDeletion"), enabled: !sync.managing) {
                Task { await sync.confirmPreviousDeletion(all: false) }
            })
        }
        if sync.hasUnconfirmedAllDeletion {
            controls.append(Pref.button(L("cloud.checkAllDeletion"), enabled: !sync.managing) {
                Task { await sync.confirmPreviousDeletion(all: true) }
            })
        }
        let actions = NSStackView(views: controls)
        actions.orientation = .vertical
        actions.alignment = .trailing
        actions.spacing = 8
        actions.setHuggingPriority(.required, for: .horizontal)
        return Pref.card([Pref.row([Pref.explanation(L("cloud.storage"), L("cloud.pauseNote")), actions], gap: 16, top: true)])
    }

    private func backupCard() -> NSView {
        let menu = Pref.menu(L("data.backup_management"), enabled: !busy, actions: [
            (L("data.backup"), backup), (L("data.restore"), chooseRestore)
        ])
        var rows: [NSView] = [Pref.row([Pref.explanation(L("data.backups"), L("data.backup_note")), menu], gap: 20, top: true)]
        if let status = ledgerStatus {
            switch status.phase {
            case .pending: rows.append(Pref.row([Pref.activity(), Pref.note(status.message), Pref.space()]))
            case .succeeded: rows.append(Pref.success(status.message))
            case .failed(let detail):
                rows.append(Pref.warning(status.message, detail: detail, action: Pref.button(L("action.retry"), enabled: !busy) { [self] in
                    retry(status.operation)
                }))
            }
        }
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
