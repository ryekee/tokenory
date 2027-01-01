// [INPUT]: Active client, editable scan paths and read-only worker defaults.
// [OUTPUT]: One-click scan intervals, stable save states and paths with full values available on hover.
// [POS]: Keep the field editor alive while editing and preserve input if saving fails.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

extension PrefSession {
    func collectionOptions() -> NSView {
        let intervals = [30, 60, 120]
        let apply = { [self] (seconds: Int) in
            interval = seconds
            clearSavedCollectionStatus()
        }
        let title: (Int) -> String = { LF("settings.interval_seconds", $0) }
        let picker: NSControl
        if let index = intervals.firstIndex(of: interval) {
            picker = WorkspaceSegments(intervals.map(title), selected: index, label: L("settings.interval")) { apply(intervals[$0]) }
        } else {
            // Keep a previously saved non-standard interval until a preset has been chosen.
            picker = Pref.dropdown("settings.interval", interval, intervals, title: title, change: apply)
        }
        picker.isEnabled = collectionDraftInitialized && collectionStatus?.isPending != true
        return Pref.options([
            Pref.valueRow("settings.interval", picker),
            Pref.column([
                Pref.valueRow("settings.timezone", Pref.text(store.systemTimeZone.identifier, color: WorkspaceStyle.subtext)),
                Pref.note(L("settings.timezone_note"))
            ], gap: WorkspaceLayout.captionGap)
        ])
    }

    func pathCard() -> NSView {
        let tool = PrefRegion { [self] in
            let clients = store.clients.filter(\.supportsExtraPaths)
            let picker = Pref.dropdown("field.tool", selectedClient, clients.map(\.id),
                                       preview: { Brand.image($0, kind: .tool) },
                                       title: { id in clients.first { $0.id == id }?.name ?? clientName(id) }) { [self] id in
                selectedClient = id
            }
            picker.isEnabled = collectionDraftInitialized && !clients.isEmpty && collectionStatus?.isPending != true
            return Pref.valueRow("field.tool", picker)
        }
        let paths = PrefRegion { [self] in
            var rows = [defaultPathsView()]
            let editable = defaultPathsLoaded || (collectionDraftInitialized && !scanPaths[selectedClient, default: ""].isEmpty)
            if editable {
                let box = PrefSurface(WorkspaceStyle.canvas, radius: 8)
                rows.append(PrefPathEditor(self))
                Pref.pin(Pref.column(rows, gap: WorkspaceLayout.captionGap), in: box, x: 8, y: 8)
                return Pref.column([box, Pref.note(L("settings.paths_note"), size: 11)], gap: 10)
            }
            return rows[0]
        }
        return Pref.card([tool, paths, PrefRegion { [self] in saveControls() }])
    }

    private func defaultPathsView() -> NSView {
        if defaultPathsFailed {
            return Pref.retryRow(L("settings.default_paths_failed"), action: Pref.button(L("action.retry")) { [self] in
                Task { await loadDefaultScanPaths() }
            })
        }
        guard defaultPathsLoaded else { return Pref.row([Pref.activity(), Pref.space()]) }
        let paths = defaultScanPaths[selectedClient] ?? []
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        let lines = PrefSurface(.clear)
        lines.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = lines
        let height = CGFloat(max(1, paths.count)) * 19
        NSLayoutConstraint.activate([
            lines.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            lines.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            lines.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            lines.heightAnchor.constraint(equalToConstant: height),
            scroll.heightAnchor.constraint(equalToConstant: min(94, height))
        ])
        // Use the same home directory as the worker and the editable paths below.
        let home = store.settings?.homeDir
        for (index, path) in paths.enumerated() {
            let displayPath: String
            if let home, !home.isEmpty, path.hasPrefix(home + "/") {
                displayPath = "~" + String(path.dropFirst(home.count))
            } else {
                displayPath = path
            }
            let field = Pref.text(displayPath, color: .secondaryLabelColor, selectable: true)
            field.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
            field.toolTip = path
            let line = Pref.row([Pref.symbol("lock.fill", size: 10), field])
            line.translatesAutoresizingMaskIntoConstraints = false
            lines.addSubview(line)
            NSLayoutConstraint.activate([
                line.topAnchor.constraint(equalTo: lines.topAnchor, constant: CGFloat(index * 19)),
                line.leadingAnchor.constraint(equalTo: lines.leadingAnchor),
                line.trailingAnchor.constraint(equalTo: lines.trailingAnchor)
            ])
        }
        return Pref.column([scroll, Pref.divider()], gap: 6)
    }

    private func saveControls() -> NSView {
        guard defaultPathsLoaded else { return Pref.space() }
        let title: String
        if let status = collectionStatus {
            switch status.phase {
            case .pending: title = status.message
            case .succeeded: title = "✓ " + status.message
            case .failed: title = L("action.retry")
            }
        } else { title = L("settings.save") }
        let enabled = !busy && collectionStatus?.isSucceeded != true && hasCollectionEdits
        let save = Pref.button(title, enabled: enabled, prominent: true, states: [
            L("settings.save"), L("settings.saving"), "✓ " + L("settings.saved"), L("action.retry")
        ], saveSettings)
        if case .failed(let detail)? = collectionStatus?.phase {
            return Pref.row([Pref.note(detail), Pref.space(), save])
        }
        return Pref.row([Pref.space(), Pref.activity(collectionStatus?.isPending == true), save])
    }
}

private final class PrefPathEditor: NSScrollView, NSTextViewDelegate {
    private let prefs: PrefSession
    private let editor = NSTextView()
    private var loadedClient: String?

    init(_ prefs: PrefSession) {
        self.prefs = prefs
        super.init(frame: .zero)
        hasVerticalScroller = true
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        heightAnchor.constraint(equalToConstant: 54).isActive = true
        editor.isRichText = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isAutomaticTextReplacementEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.drawsBackground = false
        editor.allowsUndo = true
        editor.font = .monospacedSystemFont(ofSize: 12, weight: .regular)
        editor.isVerticallyResizable = true
        editor.isHorizontallyResizable = false
        editor.textContainer?.widthTracksTextView = true
        editor.textContainer?.lineFragmentPadding = 0
        editor.autoresizingMask = [.width]
        editor.setAccessibilityLabel(L("settings.extra_paths"))
        editor.delegate = self
        documentView = editor
        updateEditor()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateEditor() {
        let (client, ready, status) = withObservationTracking {
            (prefs.selectedClient, prefs.collectionDraftInitialized, prefs.collectionStatus)
        } onChange: { [weak self] in
            Task { @MainActor in self?.updateEditor() }
        }
        editor.isEditable = ready && status?.isPending != true
        guard ready else { return }
        let text = prefs.scanPaths[client] ?? ""
        guard loadedClient != client || (status?.isSucceeded == true && editor.string != text) else { return }
        loadedClient = client
        editor.string = text
        editor.setSelectedRange(NSRange(location: 0, length: 0))
        editor.scrollRangeToVisible(editor.selectedRange())
    }

    func textDidChange(_ notification: Notification) {
        guard let client = loadedClient else { return }
        prefs.scanPaths[client] = editor.string
        prefs.clearSavedCollectionStatus()
    }
}
