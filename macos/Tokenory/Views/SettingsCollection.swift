// [INPUT]: Active client, editable scan paths and read-only worker defaults.
// [OUTPUT]: Keep the save control in place and reflect automatic path cleanup after saving.
// [POS]: Keep the field editor alive while editing and preserve input if saving fails.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation

extension PrefSession {
    func collectionOptions() -> NSView {
        let picker = Pref.dropdown("settings.interval", interval, [30, 60, 120], title: { LF("settings.interval_seconds", $0) }) { [self] seconds in
            interval = seconds
            clearSavedCollectionStatus()
        }
        picker.isEnabled = collectionDraftInitialized && collectionStatus?.isPending != true
        return Pref.card([
            Pref.row([Pref.text(L("settings.interval")), Pref.space(), picker]), Pref.divider(),
            Pref.row([Pref.text(L("settings.timezone")), Pref.space(), Pref.text(store.systemTimeZone.identifier, color: .secondaryLabelColor)]),
            Pref.note(L("settings.timezone_note"), size: 11)
        ])
    }

    func pathCard() -> NSView {
        let tool = PrefRegion { [self] in
            let clients = store.clients.filter(\.supportsExtraPaths)
            let picker = Pref.dropdown("field.tool", selectedClient, clients.map(\.id), width: 156,
                                       title: { id in clients.first { $0.id == id }?.name ?? clientName(id) }) { [self] id in
                selectedClient = id
            }
            picker.icon = { Brand.image($0, kind: .tool) }
            picker.image = Brand.image(selectedClient, kind: .tool)
            picker.imagePosition = .imageLeading
            picker.isEnabled = collectionDraftInitialized && !clients.isEmpty && collectionStatus?.isPending != true
            return Pref.row([Pref.text(L("field.tool")), picker, Pref.space()], gap: 10)
        }
        let paths = PrefRegion { [self] in
            var rows = [defaultPathsView()]
            let editable = defaultPathsLoaded || (collectionDraftInitialized && !scanPaths[selectedClient, default: ""].isEmpty)
            if editable {
                let box = PrefSurface(WorkspaceStyle.canvas, radius: 8)
                rows.append(PrefPathEditor(self))
                Pref.pin(Pref.column(rows, gap: 4), in: box, x: 8, y: 8)
                return Pref.column([box, Pref.note(L("settings.paths_note"), size: 11)], gap: 10)
            }
            return rows[0]
        }
        return Pref.card([tool, paths, PrefRegion { [self] in saveControls() }], gap: 12)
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
        for (index, path) in paths.enumerated() {
            let field = Pref.text(path, color: .secondaryLabelColor, selectable: true)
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
        let save = Pref.button(title, enabled: enabled, prominent: true, saveSettings)
        let titles = ["settings.save", "settings.saving", "settings.saved", "action.retry"].map(L)
        save.widthAnchor.constraint(equalToConstant: Pref.dropdownWidth(titles) + 30).isActive = true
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
