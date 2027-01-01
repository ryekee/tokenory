// [INPUT]: 接收导入预览、采集状态和来源覆盖记录。
// [OUTPUT]: 诊断项共用辅助文字样式，按实际字体测量导出范围，扫描中保持刷新箭头原位旋转。自动识别导入格式，在卡片内展示结果和可展开的导入历史。每台设备在列头标明 Tokens，按需展开诊断；导出失败后重新选择位置，导入预览过期后自动重读，写入需再次确认，撤销失败只标记对应批次。
// [POS]: 数据与同步页提供历史导入，采集与来源页按设备展示用量，复用订阅的状态和展开方式。仅支持同步的账本展示远端设备区。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import Observation
import UniformTypeIdentifiers

private func sourceDisplayName(_ source: String) -> String {
    switch source {
    case "local": L("source.local")
    case "cc-switch": "CC Switch"
    case "tokens-ci": "tokens.ci"
    default: source
    }
}

@MainActor
enum FilePanels {
    static func open(types: [UTType] = [.json]) -> URL? {
        let panel = NSOpenPanel(); panel.prompt = L("panel.open"); panel.allowedContentTypes = types; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }
    static func save(name: String) -> URL? {
        let panel = NSSavePanel(); panel.prompt = L("panel.save"); panel.nameFieldStringValue = name
        return panel.runModal() == .OK ? panel.url : nil
    }
}
@MainActor @Observable
final class ImportDraft {
    enum Operation {
        case preview, apply, undo

        var failureTitle: String {
            switch self {
            case .preview: L("import.preview_failed")
            case .apply: L("import.apply_failed")
            case .undo: L("import.undo_failed")
            }
        }
    }

    var preview: ImportPreview?
    var previewFile: URL?
    var refreshedPreview = false
    var failedBatch: String?
    var acceptedDates = false
    var acceptedPartial = false
    var choices: [String: String] = [:]
    var operation: Operation?
    var failure: (operation: Operation, detail: String)?
    var notice: String?

    var busy: Bool { operation != nil }
}

struct LocalSourceGroup: Identifiable {
    let id: String
    let scan: SourceStatus?
    let coverage: [JSONValue]

    var selectedTokens: Int64 { coverage.reduce(0) { $0 + ($1["selectedTokens"].int ?? 0) } }

    static func collect(scan: [SourceStatus], coverage: [JSONValue]) -> [Self] {
        let scans = Dictionary(scan.filter { $0.status != "unavailable" }.map { ($0.client, $0) },
                               uniquingKeysWith: { _, latest in latest })
        let grouped = Dictionary(grouping: coverage, by: { $0["client"].string ?? "" })
        return Set(scans.keys).union(grouped.keys).filter { !$0.isEmpty }.map {
            Self(id: $0, scan: scans[$0], coverage: grouped[$0] ?? [])
        }.sorted {
            if $0.selectedTokens != $1.selectedTokens { return $0.selectedTokens > $1.selectedTokens }
            return clientName($0.id).localizedStandardCompare(clientName($1.id)) == .orderedAscending
        }
    }
}

@MainActor @Observable
final class SourceExportState {
    var inProgress = false
    var notice: String?
    var failure: (format: String, detail: String)?
}

extension JSONValue: Hashable {
    func hash(into hasher: inout Hasher) {
        switch self {
        case .object(let o): hasher.combine(0); for key in o.keys.sorted() { hasher.combine(key); hasher.combine(o[key]) }
        case .array(let a): hasher.combine(1); hasher.combine(a)
        case .string(let s): hasher.combine(2); hasher.combine(s)
        case .integer(let i): hasher.combine(3); hasher.combine(i)
        case .number(let n): hasher.combine(4); hasher.combine(n)
        case .bool(let b): hasher.combine(5); hasher.combine(b)
        case .null: hasher.combine(6)
        }
    }
}

extension PrefSession {
    private var draft: ImportDraft { importDraft }
    private func choose() {
        guard !busy, let file = FilePanels.open() else { return }
        readPreview(file)
    }

    private func readPreview(_ file: URL, refreshed: Bool = false) {
        guard !busy else { return }
        draft.refreshedPreview = refreshed
        draft.operation = .preview; draft.notice = nil; draft.failure = nil; draft.failedBatch = nil
        draft.preview = nil; draft.previewFile = nil
        draft.choices = [:]; draft.acceptedDates = false; draft.acceptedPartial = false
        Task {
            defer { draft.operation = nil }
            do {
                let preview = try await store.perform("importPreview", payload: .object(["source": .string("auto"), "path": .string(file.path)])).decode(ImportPreview.self)
                draft.preview = preview
                draft.previewFile = file
                draft.choices = Dictionary(uniqueKeysWithValues: preview.conflicts.map { ($0.id, "existing") })
            } catch {
                draft.failure = (.preview, file.lastPathComponent + "\n" + UserFacingError.message(error))
            }
        }
    }
    private func apply(_ p: ImportPreview) {
        guard !busy, draft.preview?.id == p.id, draft.failure?.operation != .apply else { return }
        draft.operation = .apply; draft.notice = nil; draft.failure = nil
        Task {
            defer { if draft.operation == .apply { draft.operation = nil } }
            do {
                let result = try await store.perform("importApply", payload: .object(["id": .string(p.id), "options": .object([
                    "acceptOriginalDates": .bool(draft.acceptedDates), "acceptPartialDates": .bool(draft.acceptedPartial),
                    "resolutions": .object(draft.choices.mapValues(JSONValue.string))
                ])]))
                await store.loadManagement(.data, notifyOnFailure: false)
                await store.refresh()
                draft.notice = result["alreadyImported"].bool == true ? L("import.duplicate") : L("import.complete")
                draft.preview = nil; draft.previewFile = nil
            } catch {
                if let file = draft.previewFile, UserFacingError.previewChanged(error) {
                    draft.operation = nil
                    readPreview(file, refreshed: true)
                } else {
                    draft.failure = (.apply, UserFacingError.message(error))
                }
            }
        }
    }
    private func undo(_ id: String) {
        guard !busy, draft.preview == nil else { return }
        draft.operation = .undo; draft.notice = nil; draft.failure = nil; draft.failedBatch = nil
        Task {
            defer { draft.operation = nil }
            do {
                _ = try await store.perform("importUndo", payload: .object(["id": .string(id)]))
                await store.loadManagement(.data, notifyOnFailure: false)
                await store.refresh()
                draft.notice = L("import.undo_complete")
            } catch {
                draft.failedBatch = id
                showBatches = true
                draft.failure = (.undo, UserFacingError.message(error))
            }
        }
    }
    private var exportDateRange: String {
        switch (store.filter.from, store.filter.to) {
        case let (from?, to?): return Localization.dateRange(from, to)
        case let (from?, nil): return LF("export.date_from", Localization.day(from))
        case let (nil, to?): return LF("export.date_to", Localization.day(to))
        case (nil, nil): return L("range.all")
        }
    }

    private func exportTime(_ milliseconds: Int64) -> String {
        Date(timeIntervalSince1970: Double(milliseconds) / 1000)
            .formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Localization.locale,
                                        calendar: Localization.reportingCalendar, timeZone: Localization.reportingCalendar.timeZone))
    }

    private func loadSources() async {
        sourceLoading = true
        await store.loadSources()
        sourceLoading = false
    }

    private func export(_ format: String) {
        guard !busy, store.connected else { return }
        let filter = store.filter
        guard let file = FilePanels.save(name: "Tokenory-\(UsageStore.day(Date())).\(format)") else { return }
        exportState.inProgress = true; exportState.notice = nil; exportState.failure = nil
        Task {
            defer { exportState.inProgress = false }
            do {
                _ = try await store.perform("export", payload: .object([
                    "path": .string(file.path), "format": .string(format), "filter": try .encode(filter)
                ]))
                exportState.notice = L("export.done")
            } catch {
                exportState.failure = (format, UserFacingError.message(error))
            }
        }
    }

    func importCard() -> NSView {
        let headerAction: NSView
        if draft.preview != nil {
            let cancel = Pref.cancelRecovery { [draft] in
                draft.preview = nil; draft.previewFile = nil; draft.failure = nil; draft.refreshedPreview = false
            }
            cancel.isEnabled = !busy
            headerAction = cancel
        } else {
            headerAction = Pref.button(L("import.choose"), enabled: !busy, choose)
        }
        var header: [NSView] = [Pref.text(L("nav.imports"), weight: .semibold)]
        if let failure = draft.failure, failure.operation == .preview {
            header += [Pref.note(failure.operation.failureTitle), Pref.issueInfo(failure.detail)]
        } else if draft.refreshedPreview, draft.preview != nil, draft.failure == nil {
            header.append(Pref.note(L("preview.updated")))
        }
        header += [Pref.space(), Pref.activity(draft.operation == .preview || draft.operation == .undo), headerAction]
        var rows: [NSView] = [Pref.row(header)]
        if let notice = draft.notice { rows.append(Pref.success(notice)) }
        if let failure = draft.failure, failure.operation == .apply {
            let retry = Pref.button(L("import.preview_again"), enabled: !busy) { [self] in
                if let file = draft.previewFile { readPreview(file) } else { choose() }
            }
            rows.append(Pref.row([Pref.note(failure.operation.failureTitle + " · " + failure.detail), retry]))
        } else if let preview = draft.preview {
            rows.append(previewDetails(preview))
        } else if let issue = sourceWarning() { rows.append(issue) }
        let batches = store.sources["batches"].array
        if !batches.isEmpty, draft.preview == nil {
            rows.append(Pref.disclosure(L("import.batches"), open: showBatches) { [self] in
                showBatches.toggle()
            })
            if showBatches {
                for batch in batches {
                    let source = sourceDisplayName(batch["preview"]["source"].string ?? "")
                    let dates = Localization.dateRange(batch["preview"]["start"].string ?? "", batch["preview"]["end"].string ?? "")
                    let active = batch["active"].bool == true
                    let status = LF("import.batch_status", compactTokens(batch["preview"]["tokens"].int ?? 0),
                                    L(active ? "import.active" : "import.undone"))
                    let failed = draft.failure?.operation == .undo && draft.failedBatch != nil && batch["id"].string == draft.failedBatch
                    let statusLine = Pref.note(failed ? L("import.undo_failed") : status, size: 11)
                    if failed { statusLine.toolTip = draft.failure?.detail; statusLine.setAccessibilityHelp(draft.failure?.detail) }
                    var elements: [NSView] = [Pref.column([Pref.text(source), Pref.note(dates, size: 11), statusLine], gap: WorkspaceLayout.captionGap)]
                    if active, let id = batch["id"].string {
                        elements.append(Pref.button(L(failed ? "import.retry_undo" : "import.undo"), enabled: !busy) { [self] in
                            Pref.confirm(window, title: L("import.confirm_undo"), detail: LF("import.undo_scope", source, dates),
                                         actions: [L("import.undo")]) { [self] _ in undo(id) }
                        })
                    }
                    rows.append(Pref.row(elements))
                }
            }
        }
        return Pref.options(rows)
    }

    private func previewDetails(_ preview: ImportPreview) -> NSView {
        var rows: [NSView] = [Pref.note(sourceDisplayName(preview.source), size: 11)]
        if let file = draft.previewFile { rows.append(Pref.text(file.lastPathComponent, size: 12, color: .secondaryLabelColor)) }
        let total = Pref.text(preview.tokens.formatted(.number.locale(Localization.locale)))
        total.font = DisplayNumberFont.native(size: 17)
        rows.append(Pref.row([total, Pref.text("tokens", size: 17), Pref.space()], gap: WorkspaceLayout.captionGap))
        rows.append(Pref.note(LF("import.summary", Localization.dateRange(preview.start, preview.end), preview.dayCount, preview.rowCount)))
        func check(_ title: String, _ keyPath: ReferenceWritableKeyPath<ImportDraft, Bool>) -> NSView {
            let control = PrefButton(title) { [draft] button in draft[keyPath: keyPath] = button.state == .on }
            control.setButtonType(.switch)
            control.controlSize = .small
            control.alignment = .left
            control.state = draft[keyPath: keyPath] ? .on : .off
            control.isEnabled = !busy
            control.cell?.wraps = true
            control.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            control.setContentHuggingPriority(.init(1), for: .horizontal)
            return control
        }
        if preview.sourceTimezone == nil { rows.append(check(L("import.keep_dates"), \.acceptedDates)) }
        if !preview.partialDates.isEmpty {
            let dates = preview.partialDates.map(Localization.day).formatted(.list(type: .and).locale(Localization.locale))
            rows.append(check(LF("import.partial_dates", dates), \.acceptedPartial))
        }
        if !preview.conflicts.isEmpty {
            rows += [Pref.divider(), Pref.text(L("import.conflicts"), wrap: true)]
            if preview.conflicts.count > 1 {
                let choices = [("import.keep_all", "existing"), ("import.replace_all", "imported")].map { key, value in
                    Pref.button(L(key), enabled: !busy) { [draft] in
                        draft.choices = Dictionary(uniqueKeysWithValues: preview.conflicts.map { ($0.id, value) })
                    }
                }
                rows.append(Pref.row(choices + [Pref.space()]))
            }
            for conflict in preview.conflicts {
                let identity = Pref.column([
                    Pref.text(clientName(conflict.client), weight: .medium),
                    Pref.note(Localization.day(conflict.date), size: 11),
                    Pref.note(LF("import.compare", compactTokens(conflict.existingTokens), compactTokens(conflict.incomingTokens)), size: 11)
                ], gap: WorkspaceLayout.captionGap)
                let options = [(LF("import.existing", sourceDisplayName(conflict.existingSource)), "existing"), (L("import.incoming"), "imported")]
                let radios = options.map { title, value in
                    let radio = PrefButton(title) { [draft] _ in draft.choices[conflict.id] = value }
                    radio.setButtonType(.radio)
                    radio.isEnabled = !busy
                    radio.alignment = .left
                    radio.state = draft.choices[conflict.id] == value ? .on : .off
                    radio.font = .systemFont(ofSize: 12)
                    if radio.state == .on { radio.contentTintColor = WorkspaceStyle.selection }
                    return radio
                }
                let buttons = Pref.column(radios, gap: WorkspaceLayout.captionGap)
                buttons.setHuggingPriority(.required, for: .horizontal)
                rows.append(Pref.row([BrandIcon(name: conflict.client, kind: .tool, size: 14).sized(14, 14), identity, buttons]))
            }
        }
        let accepted = (draft.acceptedDates || preview.sourceTimezone != nil) && (draft.acceptedPartial || preview.partialDates.isEmpty)
        rows.append(Pref.row([
            Pref.space(),
            Pref.activity(draft.operation == .apply),
            Pref.button(L("import.apply"), enabled: accepted && !busy, prominent: true) { [self] in apply(preview) }
        ]))
        return Pref.column(rows)
    }

    func collectionCards() -> [NSView] {
        var cards: [NSView] = [
            PrefRegion { [self] in collectionOptions() },
            pathCard(),
            PrefRegion { [self] in localDevice() }
        ]
        if store.cloud.availableForLedger { cards.append(PrefRegion { [self] in remoteDevices() }) }
        cards.append(PrefRegion { [self] in supportedAndExport() })
        return cards
    }

    private func deviceLabel(_ name: String, detail: String) -> NSView {
        Pref.row([DesktopSymbol(.device, size: 18).sized(18, 18), Pref.text(name, weight: .semibold),
                  Pref.note(detail, size: 11), Pref.space()])
    }

    private func sourceWarning() -> NSView? {
        guard let error = store.sourcesError else { return nil }
        let retry = Pref.button(L("action.retry"), enabled: !sourceLoading && !busy) { [self] in
            Task { await loadSources() }
        }
        retry.toolTip = error
        retry.setAccessibilityHelp(error)
        return Pref.row([Pref.note(L(store.sources == .null ? "source.load_failed" : "source.refresh_failed")), retry])
    }

    private func localDevice() -> NSView {
        let scan = PrefButton("") { [store] _ in store.scan() }
        scan.hover = true
        scan.isBordered = false
        scan.isEnabled = store.connected && !store.scanInProgress
        scan.widthAnchor.constraint(equalToConstant: 28).isActive = true
        scan.heightAnchor.constraint(equalToConstant: 28).isActive = true
        scan.toolTip = L("action.scan")
        scan.setAccessibilityLabel(L("action.scan"))
        scan.setAccessibilityValue(store.scanInProgress ? L("status.scanning") : "")
        if store.scanInProgress {
            let host = TopView(frame: .init(x: 0, y: 0, width: 16, height: 16))
            host.wantsLayer = true
            let icon = CenteredSpinIconLayer()
            icon.setIcon(UI.line(.refresh), size: 16, scale: NSScreen.main?.backingScaleFactor ?? 2)
            icon.position = CGPoint(x: 8, y: 8)
            icon.setTint(WorkspaceStyle.selection)
            host.layer?.addSublayer(icon)
            icon.setSpinning(true, key: "tokenory.refresh.spin", reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            Pref.pin(host, in: scan, x: 6, y: 6)
        } else {
            let image = DesktopLineSymbol(.refresh)
            image.contentTintColor = scan.isEnabled ? WorkspaceStyle.selection : .disabledControlTextColor
            Pref.pin(image, in: scan, x: 6, y: 6)
        }
        let device = deviceLabel(store.localDeviceName, detail: L("cloud.overview.local"))
        let header: NSView
        if let warning = sourceWarning() {
            header = Pref.row([device, warning])
        } else {
            // Center the 28 pt scan target over the 12 pt disclosure glyphs.
            // The numeric column then shares its trailing edge with the heading.
            let column = Pref.text(L("usage.tokens"), size: 12, color: WorkspaceStyle.subtext)
            column.setAccessibilityIdentifier("settings-source-tokens")
            column.isHidden = store.sources["coverage"].array.isEmpty
            let line = Pref.row([Pref.row([device, column]), scan], gap: 0)
            line.edgeInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: -8)
            header = line
        }
        var rows: [NSView] = [header]
        if store.sources == .null, store.sourcesError == nil {
            rows.append(Pref.row([Pref.activity(), Pref.note(L("usage.loading")), Pref.space()]))
        }
        if store.sources != .null {
            let groups = LocalSourceGroup.collect(scan: store.status?.lastScan?.sources ?? [], coverage: store.sources["coverage"].array)
            let pending = store.status?.lastScan == nil && !store.scanInProgress
            if groups.isEmpty {
                rows.append(Pref.note(L(pending ? "source.scan_pending" : "source.empty"), size: 12))
            } else {
                for group in groups { rows.append(localTool(group)) }
                if pending { rows.append(Pref.note(L("source.scan_pending"), size: 12)) }
            }
        }
        return Pref.options(rows)
    }

    private func localTool(_ group: LocalSourceGroup) -> NSView {
        let name = clientName(group.id)
        let badge = PrefServiceIcon(group.id, kind: .tool)
        var summary: [NSView] = [badge, Pref.text(name, weight: .medium)]
        var description: [String] = []
        if let scan = group.scan {
            let needsAttention = scan.status == "partial" || !scan.errors.isEmpty
            if needsAttention {
                summary.append(Pref.text(L("status.partial_short"), size: 12, weight: .medium, color: WorkspaceStyle.warning))
                description.append(L("status.partial"))
            } else {
                badge.showStatus(current: scan.status == "ok")
                description.append(L(scan.status == "ok" ? "source.ok" : "source.empty"))
            }
        }
        summary.append(Pref.space())
        if !group.coverage.isEmpty {
            let amount = compactTokens(group.selectedTokens)
            let value = Pref.text(amount, size: 12.5, color: WorkspaceStyle.subtext)
            value.setAccessibilityIdentifier("settings-source-tokens-" + group.id)
            summary.append(value)
            description.append(LF("source.counted", amount))
        } else if group.scan?.status != "ok", group.scan?.errors.isEmpty != false, group.scan?.status != "partial" {
            summary.append(Pref.text(L("source.empty"), size: 12.5, color: WorkspaceStyle.subtext))
        }
        let open = expandedTools.contains(group.id)
        let header = PrefDisclosure(name, label: Pref.row(summary), open: open) { [self] in
            if !expandedTools.insert(group.id).inserted { expandedTools.remove(group.id) }
        }
        let help = description.joined(separator: " · ")
        header.button.setAccessibilityIdentifier("settings-local-source-" + group.id)
        header.button.setAccessibilityHelp(help)
        header.button.toolTip = help
        guard open else { return header }
        var details: [NSView] = []
        if let scan = group.scan {
            details.append(Pref.note(LF("source.files", scan.files, scan.records), size: 11))
            if !scan.errors.isEmpty {
                let expanded = expandedDiagnostics.contains(group.id)
                details.append(Pref.disclosure(L("source.diagnostics"), open: expanded) { [self] in
                    if !expandedDiagnostics.insert(group.id).inserted { expandedDiagnostics.remove(group.id) }
                })
                if expanded {
                    details.append(Pref.note(L("source.check_files")))
                    for error in scan.errors { details.append(Pref.note(error, size: 11, selectable: true)) }
                }
            }
        }
        if group.coverage.isEmpty, group.scan?.errors.isEmpty != false { details.append(Pref.note(L("source.empty"), size: 11)) }
        for source in group.coverage {
            let name = sourceDisplayName(source["source"].string ?? "")
            let dates = Localization.dateRange(source["from"].string ?? "", source["to"].string ?? "")
            let selected = Pref.text(LF("source.counted", compactTokens(source["selectedTokens"].int ?? 0)), size: 11)
            let saved = Pref.text(LF("source.saved", compactTokens(source["tokens"].int ?? 0)), size: 11, color: .secondaryLabelColor)
            selected.alignment = .right
            saved.alignment = .right
            selected.setContentCompressionResistancePriority(.required, for: .horizontal)
            saved.setContentCompressionResistancePriority(.required, for: .horizontal)
            let counts = Pref.column([selected, saved], gap: WorkspaceLayout.captionGap)
            counts.setHuggingPriority(.required, for: .horizontal)
            details.append(Pref.row([Pref.column([Pref.text(name, size: 12), Pref.note(dates, size: 11)], gap: WorkspaceLayout.captionGap), counts]))
        }
        header.setEditor(Pref.column(details, gap: Pref.controlGap), indent: 21 + Pref.controlGap)
        return header
    }

    private func remoteDevices() -> NSView {
        var cards: [NSView] = []
        for device in store.cloud.sources {
            let date = device.updatedAt.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Localization.locale))
            let label = deviceLabel(device.name, detail: LF("source.updated", date))
            let column = Pref.text(L("usage.tokens"), size: 12, color: WorkspaceStyle.subtext)
            column.isHidden = device.clients.isEmpty
            var rows: [NSView] = [Pref.row([label, column])]
            if device.clients.isEmpty { rows.append(Pref.note(L("source.empty"), size: 13)) }
            for client in device.clients {
                let value = Pref.text(compactTokens(client.summary.tokens), size: 12.5, color: WorkspaceStyle.subtext)
                value.toolTip = LF("source.counted", client.summary.tokens.formatted(.number.locale(Localization.locale)))
                value.setAccessibilityHelp(value.toolTip)
                rows.append(Pref.row([Pref.brand(client.key, .tool, title: clientName(client.key)), Pref.space(), value]))
            }
            cards.append(Pref.options(rows))
        }
        if cards.isEmpty {
            if let message = store.cloud.message { cards.append(Pref.options([Pref.note(message, selectable: true)])) }
            else if store.cloud.busy && store.cloud.enabled {
                cards.append(Pref.options([Pref.row([Pref.activity(), Pref.note(L("source.syncing")), Pref.space()])]))
            } else {
                cards.append(Pref.options([Pref.note(L(store.cloud.enabled ? "source.no_remote_devices" : "source.sync_off"))]))
            }
        } else if !store.cloud.enabled { cards.append(Pref.options([Pref.note(L("source.sync_paused"))])) }
        return Pref.column(cards, gap: Pref.cardGap)
    }

    private func supportedAndExport() -> NSView {
        var cards: [NSView] = []
        if store.sources != .null {
            var rows: [NSView] = [Pref.disclosure(LF("source.supported_clients", store.clients.count), open: showSupportedClients) { [self] in
                showSupportedClients.toggle()
            }]
            if showSupportedClients {
                rows.append(Pref.column([Pref.note(L("source.local_inputs")), PrefClientGrid(clients: store.clients),
                                         Pref.note(L("source.wrapper_clients"), size: 11)]))
            }
            cards.append(Pref.options(rows))
        }
        var info: [NSView] = [Pref.note(L("export.scope_note"), size: 11)]
        var filters: [(String, String)] = [("field.date", exportDateRange)]
        if let client = store.filter.client { filters.append(("field.tool", clientName(client))) }
        if let provider = store.filter.provider { filters.append(("field.provider", provider)) }
        if let model = store.filter.model { filters.append(("field.model", model)) }
        if let source = store.filter.source { filters.append(("field.source", sourceDisplayName(source))) }
        if let start = store.filter.timestampFromMs { filters.append(("export.time_from", exportTime(start))) }
        if let end = store.filter.timestampToMs { filters.append(("export.time_to", exportTime(end))) }
        let width = filters.map { WorkspaceType.width(L($0.0), font: WorkspaceType.annotation) }.max() ?? 0
        let rows = filters.map { key, title -> NSView in
            let label = Pref.text(L(key), font: WorkspaceType.annotation, color: .secondaryLabelColor, selectable: true)
            label.widthAnchor.constraint(equalToConstant: width + 2 * WorkspaceLayout.fieldInset).isActive = true
            return Pref.row([label, Pref.text(title, size: 11, wrap: true, selectable: true)], gap: WorkspaceLayout.section, top: true)
        }
        let note = exportState.failure.map { $0.format.uppercased() + " " + L("export.failed") + " · " + $0.detail } ?? exportState.notice ?? L("export.note")
        info += [Pref.column(rows, gap: WorkspaceLayout.captionGap), Pref.note(note, size: 11, selectable: true)]
        let menu = Pref.menu(L("export.action"), enabled: !busy && store.connected,
                             actions: [("JSON", { [self] in export("json") }), ("CSV", { [self] in export("csv") })])
        cards.append(Pref.options([Pref.row([Pref.column(info, gap: Pref.controlGap), Pref.activity(exportState.inProgress), menu])]))
        return Pref.column(cards, gap: Pref.cardGap)
    }
}

private final class PrefClientGrid: NSView {
    private var columns = 2
    override var isFlipped: Bool { true }

    init(clients: [ClientInfo]) {
        super.init(frame: .zero)
        for client in clients { addSubview(Pref.brand(client.id, .tool, title: client.name)) }
    }
    required init?(coder: NSCoder) { fatalError() }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: CGFloat((subviews.count + columns - 1) / columns) * 28)
    }

    override func layout() {
        super.layout()
        let count = max(1, Int((bounds.width + 12) / 182))
        if count != columns { columns = count; invalidateIntrinsicContentSize() }
        let stride = (bounds.width + 12) / CGFloat(count)
        for (index, item) in subviews.enumerated() {
            item.frame = NSRect(x: CGFloat(index % count) * stride, y: CGFloat(index / count) * 28, width: max(0, stride - 12), height: 16)
        }
    }
}
