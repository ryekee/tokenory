// [INPUT]: 接收统计报告、筛选状态和记录详情。
// [OUTPUT]: 按设备范围加载统计报告，远端日期随窗口恢复更新，工具栏显示扫描进度。
// [POS]: 可拖宽的侧栏与统计页共享窗口材质，工具栏跟随两列交界处对齐。
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI

private enum DashboardSection: String, CaseIterable {
    case overview, details, turns
    var title: String { L("nav." + rawValue) }
    var icon: DesktopGlyph { switch self { case .overview: .overview; case .details: .records; case .turns: .speed } }
}
struct DashboardView: View {
    private struct ReportProgress {
        let firstLoad: Bool
        let shownAt: ContinuousClock.Instant
    }

    @Environment(UsageStore.self) private var store
    @State private var section: DashboardSection = .overview
    @AppStorage("overviewDeviceScope") private var savedScope: OverviewDeviceScope =
        UserDefaults.standard.bool(forKey: "overviewLocalOnly") ? .local : .all
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @SceneStorage("dashboard.sidebarWidth") private var sidebarWidth: Double = 200
    private var clampedSidebarWidth: Double { min(240, max(145, sidebarWidth)) }
    @State private var datePickerDraft: DateRangeDraft?
    @State private var visited: Set<DashboardSection> = [.overview]
    @State private var progress: ReportProgress?
    private var overviewScope: OverviewDeviceScope { store.cloud.resolvedScope(savedScope) }
    private var scopeBinding: Binding<OverviewDeviceScope> {
        Binding(get: { overviewScope }, set: { savedScope = $0 })
    }
    private var remoteProjectionFilter: UsageFilter? {
        guard section == .overview, case .remote = overviewScope else { return nil }
        return store.filter
    }
    private var visibleRemoteProjectionFilter: UsageFilter? {
        store.dashboardIsVisible ? remoteProjectionFilter : nil
    }
    private var allowsOverviewPreview: Bool { overviewScope == .all && store.combinedOverview != nil }
    private var hasVisibleReport: Bool {
        displayReport(allowConversation: section == .details,
                      allowProvisional: section == .overview && allowsOverviewPreview) != nil
    }
    private var activeReportError: String? {
        displayError(overview: section == .overview, allowProvisional: section == .overview && allowsOverviewPreview)
    }
    private var dashboardSelection: UsageFilter? {
        section == .overview || section == .details ? store.reportSelection : nil
    }
    private var reportIsPending: Bool {
        dashboardSelection != nil && activeReportError == nil && (!hasVisibleReport || (remoteProjectionFilter == nil && store.loading))
    }
    private var showsScanProgress: Bool { store.scanRequested || showsReportProgress }

    private var showsReportProgress: Bool {
        dashboardSelection != nil && progress?.firstLoad == false && activeReportError == nil
    }
    var body: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: clampedSidebarWidth)
                .workspaceColumnBackground(.sidebar)
                .overlay(alignment: .trailing) { SidebarResizeHandle(width: $sidebarWidth).offset(x: 4) }
                .zIndex(1)
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .workspaceColumnBackground(.detail)
        }
        .workspaceWindowBackground()
        .navigationTitle(section.title)
        .toolbar { dashboardToolbar }
        .tint(WorkspaceStyle.selection)
        .frame(minWidth: 800, minHeight: 560)
        .task(id: reportIsPending) {
            let clock = ContinuousClock()
            do {
                if reportIsPending {
                    guard progress == nil else { return }
                    try await clock.sleep(for: .milliseconds(300))
                    progress = ReportProgress(firstLoad: !hasVisibleReport, shownAt: clock.now)
                } else if let progress {
                    try await clock.sleep(until: progress.shownAt.advanced(by: .milliseconds(500)))
                    self.progress = nil
                }
            } catch { /* A new loading state replaced this timer. */ }
        }
        .task(id: visibleRemoteProjectionFilter) {
            guard let filter = visibleRemoteProjectionFilter, case .remote(let id) = overviewScope,
                  store.cloud.remote(for: filter)[id] == nil else { return }
            let year = UsageStore.reportingYear(ending: .now)
            await store.cloud.select(filter, from: year.from, to: year.to, whileCurrent: {
                !Task.isCancelled && visibleRemoteProjectionFilter == filter
            })
        }
        .onChange(of: section, initial: true) { _, next in
            store.recordsAreActive = next == .details
            visited.insert(next)
            if next == .details, store.reportIsProvisional || store.reportFilter != store.reportSelection {
                refreshSelection(store.reportSelection)
            }
        }
        .onChange(of: overviewScope) { _, scope in
            if section == .overview, store.reportFilter != store.reportSelection || (scope == .local && store.reportIsProvisional) {
                refreshSelection(store.reportSelection)
            }
        }
        .onChange(of: dashboardSelection) { _, selection in
            if let selection { refreshSelection(selection) }
        }
    }

    private var sidebar: some View {
        VStack(spacing: 0) {
            WorkspaceTabs(items: DashboardSection.allCases.map { WorkspaceTab(id: $0, title: $0.title, icon: $0.icon) }, selection: $section)
            Spacer()
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 7) {
                Circle().fill(store.connected ? Color.green : Color.orange).frame(width: 5, height: 5)
                    .animation(DashboardMotion.animation(DashboardMotion.state, reduceMotion: reduceMotion), value: store.connected)
                Text(store.statusText).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                SettingsLink {
                    DesktopSymbol(.globalSettings, size: 18)
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceHoverStyle())
                .accessibilityLabel(L("settings.title"))
            }.padding(16)
        }
    }

    private var detail: some View {
        VStack(spacing: 0) {
            let showsErrorBanner = store.error != nil && (dashboardSelection == nil || store.connected || activeReportError == nil)
            if showsErrorBanner {
                ErrorBanner().padding(.horizontal, 22).padding(.top, 12)
                    .transition(.opacity)
            }
            ZStack {
                // Keep the overview mounted so navigation reuses chart layouts and scroll state.
                VStack(spacing: 0) {
                    usageReport(allowConversationReport: false, allowProvisional: allowsOverviewPreview) { report in
                        OverviewView(report: report, scope: overviewScope, isActive: section == .overview, openDatePicker: openDatePicker)
                            #if CLOUD_DEVELOPMENT
                            .onAppear {
                                if ProcessInfo.processInfo.arguments.contains("--cloud-sync-receipt") {
                                    FileHandle.standardError.write(Data("TOKENORY_OVERVIEW_READY \(Date().timeIntervalSince1970)\n".utf8))
                                }
                            }
                            #endif
                    }
                }
                .opacity(section == .overview ? 1 : 0)
                .offset(y: section == .overview || reduceMotion ? 0 : 4)
                .allowsHitTesting(section == .overview)
                .disabled(section != .overview)
                .accessibilityHidden(section != .overview)
                if section == .turns || visited.contains(.turns) {
                    TurnsView(isActive: section == .turns, openDatePicker: openDatePicker)
                        .opacity(section == .turns ? 1 : 0)
                        .offset(y: section == .turns || reduceMotion ? 0 : 4)
                        .allowsHitTesting(section == .turns)
                        .disabled(section != .turns)
                        .accessibilityHidden(section != .turns)
                }
                if section == .details || visited.contains(.details) {
                    VStack(spacing: 0) {
                        usageReport { report in
                            RecordWorkspace(report: report, isActive: section == .details, openDatePicker: openDatePicker)
                        }
                    }
                    .opacity(section == .details ? 1 : 0)
                    .offset(y: section == .details || reduceMotion ? 0 : 4)
                    .allowsHitTesting(section == .details)
                    .disabled(section != .details)
                    .accessibilityHidden(section != .details)
                }
            }
            .animation(DashboardMotion.animation(DashboardMotion.load, reduceMotion: reduceMotion), value: section)
        }
        .animation(DashboardMotion.animation(DashboardMotion.panel, reduceMotion: reduceMotion),
                   value: store.error != nil && (dashboardSelection == nil || store.connected || activeReportError == nil))
    }

    private var toolbarSidebarSpace: some View {
        Color.clear.frame(width: max(0, clampedSidebarWidth - 84), height: 1)
            .accessibilityHidden(true)
    }

    @ToolbarContentBuilder
    private var dashboardToolbar: some ToolbarContent {
        // The traffic lights occupy the leading part of the sidebar's toolbar space.
        if #available(macOS 26, *) {
            ToolbarItem(placement: .navigation) { toolbarSidebarSpace }
                .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) { toolbarSidebarSpace }
        }
        ToolbarItem(placement: .navigation) {
            DashboardFilterButton(sectionKey: section.rawValue, isSpeed: section == .turns, deviceScope: section == .overview ? scopeBinding : nil)
        }
        if section == .details {
            if #available(macOS 26, *) {
                ToolbarSpacer(.fixed, placement: .navigation)
            }
            ToolbarItem(placement: .navigation) { ConversationPicker() }
        }
        if #available(macOS 26, *) {
            ToolbarSpacer(.flexible, placement: .primaryAction)
        } else {
            ToolbarItem(placement: .primaryAction) { Spacer() }
        }
        ToolbarItemGroup(placement: .primaryAction) {
            UsageDatePicker(presentation: $datePickerDraft)
            Button { store.scan() } label: {
                Label {
                    Text(L("action.scan"))
                } icon: {
                    DesktopLineSymbol(.refresh, size: 16)
                        .opacity(showsScanProgress ? 0 : 1)
                        .overlay {
                            if showsScanProgress { ProgressView().controlSize(.small).accessibilityHidden(true) }
                        }
                }
            }
            .accessibilityValue(store.scanInProgress ? L("status.scanning") : (showsReportProgress ? L("usage.loading_stats") : ""))
            .disabled(store.scanInProgress || !store.connected)
            if !store.connected && store.errorAction != .reconnect && (dashboardSelection == nil || activeReportError == nil) {
                Button(L("action.reconnect")) { store.start() }
            }
        }
    }

    private func refreshSelection(_ selection: UsageFilter) {
        guard remoteProjectionFilter == nil else { return }
        let allowsProvisional = section == .overview && overviewScope == .all
        Task { await store.refreshSelection(selection, allowsProvisional: allowsProvisional) }
    }

    private func openDatePicker() {
        datePickerDraft = DateRangeDraft(filter: store.filter, selectedRange: store.dateRange)
    }

    private enum ReportPhase: Equatable {
        case loading, content, error, empty
    }

    private func displayReport(allowConversation: Bool, allowProvisional: Bool) -> UsageReport? {
        if !allowConversation, case .remote(let id) = overviewScope {
            return store.cloud.remote(for: store.filter)[id]
        }
        guard allowProvisional || !store.reportIsProvisional,
              allowConversation || store.reportFilter?.conversation == nil else { return nil }
        return store.report
    }

    private func displayError(overview: Bool, allowProvisional: Bool) -> String? {
        if overview, case .remote = overviewScope { return nil }
        return allowProvisional && store.reportIsProvisional && store.reportFilter == store.reportSelection
            ? nil : store.reportLoadError
    }

    private func reportPhase(report: UsageReport?, error: String?) -> ReportPhase {
        if progress?.firstLoad == true, error == nil { return .loading }
        if report != nil { return .content }
        if error != nil { return .error }
        return .empty
    }

    @ViewBuilder
    private func usageReport<Content: View>(
        allowConversationReport: Bool = true,
        allowProvisional: Bool = false,
        @ViewBuilder content: (UsageReport) -> Content
    ) -> some View {
        let report = displayReport(allowConversation: allowConversationReport, allowProvisional: allowProvisional)
        let error = displayError(overview: !allowConversationReport, allowProvisional: allowProvisional)
        let phase = reportPhase(report: report, error: error)
        VStack(spacing: 0) {
            if phase == .loading {
                if allowConversationReport {
                    ProgressView(L("usage.loading_stats")).frame(maxWidth: .infinity, maxHeight: .infinity)
                        .transition(.opacity)
                } else {
                    OverviewLoadingPlaceholder()
                        .transition(.opacity)
                }
            } else if let report {
                if let error {
                    let note = store.reportFilter.map { filter in
                        let range = filter.from.flatMap { from in filter.to.map { Localization.dateRange(from, $0) } }
                        return LF("usage.previous_report", range ?? L("range.all"))
                    }
                    WorkspacePanel(surface: WorkspaceStyle.warningSurface) {
                        WorkspaceErrorMessage(title: L("usage.report_failed"), note: note, detail: error) {
                            reportRetryButton
                        }
                    }
                    .padding(.horizontal, 22).padding(.bottom, 12)
                    .transition(.opacity)
                }
                content(report)
                    .transition(.opacity)
            } else if let error {
                ScrollView {
                    WorkspacePanel(surface: WorkspaceStyle.warningSurface) {
                        WorkspaceErrorMessage(title: L("usage.report_failed"), detail: error) {
                            reportRetryButton
                        }
                    }
                    .padding(.horizontal, 22).padding(.bottom, 22)
                }
                .transition(.opacity)
            } else {
                Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .animation(DashboardMotion.animation(DashboardMotion.load, reduceMotion: reduceMotion), value: phase)
        .animation(DashboardMotion.animation(DashboardMotion.panel, reduceMotion: reduceMotion), value: error != nil)
    }

    private var reportRetryButton: some View {
        Button(L("action.retry")) { Task { await store.retryReport() } }
    }
}

private struct SidebarResizeHandle: View {
    @Binding var width: Double
    @State private var startingWidth: Double?
    @Environment(\.layoutDirection) private var direction
    private let limits = 145.0...240.0

    var body: some View {
        Color.clear
            .frame(width: 8)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .pointerStyle(.columnResize)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .global)
                .onChanged { value in
                    let clamped = min(limits.upperBound, max(limits.lowerBound, width))
                    let start = startingWidth ?? clamped
                    startingWidth = start
                    let delta = direction == .leftToRight ? value.translation.width : -value.translation.width
                    width = min(limits.upperBound, max(limits.lowerBound, start + delta))
                }
                .onEnded { _ in startingWidth = nil })
            .accessibilityRepresentation {
                Slider(value: $width, in: limits, step: 1) { Text(L("nav.sidebar_width")) }
                    .accessibilityValue(Text(width.formatted(.number.precision(.fractionLength(0)))))
            }
    }
}

private struct OverviewLoadingPlaceholder: View {
    var body: some View {
        VStack(spacing: 0) {
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 20) {
                    HStack(alignment: .top, spacing: 16) {
                        metric("Tokens", value: "000.00", primary: true)
                        metric(L("cost.estimate"), value: "$0,000.00", primary: true)
                        metric(L("overview.models"), value: "00", primary: false)
                    }
                    Capsule().fill(.quaternary).frame(height: 5)
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        Text(L("usage.trend")).font(.headline)
                        RoundedRectangle(cornerRadius: 5).fill(.quaternary).frame(height: 210)
                    }
                }
                .redacted(reason: .placeholder)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 22).padding(.top, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("usage.loading_stats"))
    }

    private func metric(_ label: String, value: String, primary: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(label).font(.caption)
            Text(value).font(DisplayNumberFont.font(size: primary ? 32 : 23))
        }.frame(maxWidth: primary ? .infinity : nil, alignment: .leading)
    }
}

private struct RecordWorkspace: View {
    let report: UsageReport
    let isActive: Bool
    let openDatePicker: () -> Void
    @Environment(UsageStore.self) private var store
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selectedRecordID: UsageDetail.ID?

    var body: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 936
            let selected = selectedRecordID.flatMap { id in report.details.first { $0.id == id } }
            HStack(spacing: 16) {
                RecordsView(
                    report: report,
                    isActive: isActive,
                    selectedID: selected?.id,
                    compactColumns: wide && selected != nil,
                    openDetail: { detail in
                        let next = wide && selectedRecordID == detail.id ? nil : detail.id
                        if wide && (selected == nil || next == nil) {
                            DashboardMotion.withAnimation(DashboardMotion.panel, reduceMotion: reduceMotion) {
                                selectedRecordID = next
                            }
                        } else {
                            selectedRecordID = next
                        }
                    },
                    openDatePicker: openDatePicker
                )
                if wide, let selected {
                    RecordDetailContent(detail: selected, closeInspector: {
                        DashboardMotion.withAnimation(DashboardMotion.panel, reduceMotion: reduceMotion) {
                            selectedRecordID = nil
                        }
                    })
                        .frame(width: min(352, geometry.size.width - 632))
                        .frame(maxHeight: .infinity, alignment: .top)
                        .background(WorkspaceStyle.surface(scheme), in: RoundedRectangle(cornerRadius: WorkspaceStyle.panelRadius))
                        .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
                }
            }
            .clipped()
            .sheet(item: Binding(get: { wide ? nil : selected }, set: { if $0 == nil && !wide { selectedRecordID = nil } })) { detail in
                RecordDetailSheet(detail: detail)
            }
        }
        .padding(.horizontal, 22).padding(.bottom, 22)
        .onChange(of: isActive) { _, active in
            if !active { selectedRecordID = nil }
        }
        .onChange(of: store.reportFilter) { _, _ in
            if let id = selectedRecordID, store.report?.details.contains(where: { $0.id == id }) != true {
                selectedRecordID = nil
            }
        }
    }
}

private struct RecordDetailSheet: View {
    @Environment(\.dismiss) private var dismiss
    let detail: UsageDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            RecordDetailContent(detail: detail).frame(maxHeight: 480)
            HStack { Spacer(); Button(L("action.done")) { dismiss() }.keyboardShortcut(.defaultAction) }
                .padding(.horizontal, 24).padding(.bottom, 24)
        }.frame(width: 600)
    }
}

private struct RecordDetailContent: View {
    let detail: UsageDetail
    var closeInspector: (() -> Void)? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top) {
                BrandLabel(name: detail.model, kind: .model, size: 22)
                    .font(.title2).lineLimit(1).truncationMode(.middle)
                    .textSelection(.enabled)
                if let mode = detail.inferenceSpeed, mode.isFast {
                    FastModeMark(title: L("fast.title"), helpText: mode.fastHelp)
                        .padding(.top, 4)
                }
                if let closeInspector {
                    Spacer(minLength: 8)
                    Button(action: closeInspector) {
                        Image(systemName: "xmark").frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceHoverStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibilityLabel(L("record.close_details"))
                }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 10) {
                        row(L("field.date"), Localization.day(detail.date))
                        GridRow {
                            Text(L("field.tool_provider")).foregroundStyle(.secondary)
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 8) {
                                    toolLabel
                                    Text("/").foregroundStyle(.tertiary)
                                    providerLabel
                                }.fixedSize(horizontal: true, vertical: false)
                                VStack(alignment: .leading, spacing: 4) {
                                    toolLabel
                                    providerLabel
                                }
                            }
                        }
                        row(L("field.source"), detail.source)
                        tokenRow("token.input", detail.tokens.input)
                        tokenRow("token.output", detail.tokens.output)
                        tokenRow("token.cache_read", detail.tokens.cacheRead)
                        tokenRow("token.cache_write", detail.tokens.cacheWrite)
                        tokenRow("token.reasoning", detail.tokens.reasoning)
                        row(L("cost.estimate"), usd(detail.estimatedCostUsd))
                        row(L("field.source_cost"), detail.sourceCostUsd.map { usd($0) } ?? L("value.unavailable"))
                        if let session = detail.sessionId { row(L("field.session"), session) }
                        row(L("field.date_basis"), detail.timezone ?? L("value.unknown_timezone"))
                    }
                    if let basis = detail.costBasis { DisclosureGroup(L("cost.calculation")) { Text(basis).font(.caption).textSelection(.enabled).foregroundStyle(.secondary) } }
                    if let snapshotID = detail.priceSnapshotId {
                        RecordPriceSnapshot(id: snapshotID)
                            .id(snapshotID)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(closeInspector == nil ? 24 : 16)
        .disclosureGroupStyle(WorkspaceDisclosureStyle())
        .id(detail.id)
    }

    private var toolLabel: some View {
        BrandLabel(name: detail.client, kind: .tool, title: clientName(detail.client))
    }

    private var providerLabel: some View {
        BrandLabel(name: detail.provider, kind: .provider)
    }

    private func tokenRow(_ key: String, _ count: Int64) -> some View {
        row(L(key), count.formatted(.number.locale(Localization.locale)))
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct RecordPriceSnapshot: View {
    let id: String
    @Environment(UsageStore.self) private var store
    @State private var expanded = false
    @State private var price: String?
    @State private var error: String?

    var body: some View {
        DisclosureGroup(L("price.snapshot"), isExpanded: $expanded) {
            if let price {
                ScrollView { Text(price).font(.system(.caption, design: .monospaced)).textSelection(.enabled) }
                    .frame(maxHeight: 180)
            } else if let error {
                WorkspaceErrorMessage(title: L("record.snapshot_failed"), detail: error) {}
            } else {
                ProgressView().controlSize(.small).accessibilityLabel(L("usage.loading"))
            }
        }
        .task(id: expanded) {
            guard expanded, price == nil else { return }
            error = nil
            do {
                let value = try await store.perform("priceSnapshot", payload: .object(["id": .string(id)]))
                let formatted = try await Self.format(value)
                try Task.checkCancellation()
                price = formatted
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    nonisolated private static func format(_ value: JSONValue) async throws -> String {
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
}
