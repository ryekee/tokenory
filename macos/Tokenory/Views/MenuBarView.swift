// [INPUT]: Today-only usage and weighted turn speed, independent of dashboard filters.
// [OUTPUT]: Today’s scrollable readings retain their opening footprint, with consistent sizes for supporting text and actions.
// [POS]: Menu bar popover; missing speed remains unavailable.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import AppKit
import SwiftUI

struct MenuBarView: View {
    @Environment(UsageStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dayClock = 0
    @State private var retrying = false
    @State private var hud = HUDPreferences.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text(L("range.today")).font(.headline)
                Spacer()
                Text("Tokenory").font(.subheadline).foregroundStyle(.secondary)
            }
            MenuReadingsViewport(report: store.today) {
                if let report = store.today {
                    MenuBarSummary(summary: report.summary, turns: store.todayTurns, speedError: store.todaySpeedError)
                    if !report.clients.isEmpty {
                        Divider()
                        ForEach(report.clients) { group in
                            HStack {
                                BrandLabel(name: group.key, kind: .tool, title: clientName(group.key))
                                Spacer()
                                Text(compactTokens(group.summary.tokens)).monospacedDigit().foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if let error = store.error, !store.connected {
                    WorkspaceErrorMessage(title: L("status.stopped"), detail: error, lineIcon: true) {}
                } else if let error = store.todayUsageError {
                    usageError(error)
                } else {
                    ProgressView(L("usage.loading")).frame(maxWidth: .infinity, minHeight: 60)
                }
            }
            Divider()
            HStack(spacing: 7) {
                Circle().fill(store.connected ? (store.scanInProgress ? Color.orange : Color.green) : Color.red).frame(width: 6, height: 6)
                    .animation(DashboardMotion.animation(DashboardMotion.state, reduceMotion: reduceMotion), value: store.connected)
                    .animation(DashboardMotion.animation(DashboardMotion.state, reduceMotion: reduceMotion), value: store.scanInProgress)
                Text(LF("menu.collection_status", store.connected && store.scanInProgress ? L("status.scanning") : store.statusText))
                    .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                if store.today != nil {
                    if !store.connected, store.error != nil {
                        WorkspaceWarningButton(title: L("status.stopped"), showsTitle: false) { ErrorBanner() }
                    } else if let error = store.todayUsageError {
                        WorkspaceWarningButton(title: L("usage.report_failed"), showsTitle: false) {
                            WorkspacePanel(surface: WorkspaceStyle.warningSurface) { usageError(error) }
                        }
                    }
                }
                if store.connected && store.scanInProgress {
                    ProgressView().controlSize(.small).frame(width: 24, height: 24).accessibilityLabel(L("status.scanning"))
                } else {
                    let title = L(store.connected ? "action.scan" : "action.reconnect")
                    Button { store.connected ? store.scan() : store.start() } label: {
                        DesktopLineSymbol(.refresh, size: 16).frame(width: 24, height: 24).contentShape(Rectangle())
                    }
                    .buttonStyle(WorkspaceHoverStyle()).accessibilityLabel(title)
                }
            }
            Button { hud.enabled.toggle() } label: {
                HStack(spacing: 6) {
                    Text(L("hud.show"))
                    DesktopLineSymbol(.check, size: 14).opacity(hud.enabled ? 1 : 0).frame(width: 14)
                        .animation(DashboardMotion.animation(DashboardMotion.state, reduceMotion: reduceMotion), value: hud.enabled)
                    Spacer()
                }
                .padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
            }
            .buttonStyle(WorkspaceHoverStyle())
            .padding(.horizontal, -6)
            .accessibilityAddTraits(hud.enabled ? .isSelected : [])
            HStack(spacing: 4) {
                Button { openDashboard(using: openWindow) } label: {
                    Text(L("action.open_stats")).padding(.horizontal, 6).padding(.vertical, 4).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceHoverStyle()).keyboardShortcut("o")
                .padding(.leading, -6)
                Spacer()
                SettingsLink {
                    DesktopLineSymbol(.settings, size: 18).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceHoverStyle()).accessibilityLabel(L("settings.title"))
                Button { NSApp.terminate(nil) } label: {
                    DesktopLineSymbol(.power, size: 18).frame(width: 26, height: 26).contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceHoverStyle()).accessibilityLabel(L("action.quit"))
            }
        }
        .font(.body)
        .padding(20).frame(width: 400)
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in dayClock += 1 }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in dayClock += 1 }
        .task(id: dayClock) {
            while !Task.isCancelled {
                let now = Date()
                await store.refreshToday(now: now)
                let midnight = LocalUsageDay(now: now).end
                do { try await Task.sleep(for: .seconds(max(0, midnight.timeIntervalSinceNow))) }
                catch { return }
            }
        }
    }
    private func usageError(_ detail: String) -> some View {
        WorkspaceErrorMessage(title: L("usage.report_failed"), detail: detail, lineIcon: true) {
            Button {
                retrying = true
                Task { await store.refreshToday(); retrying = false }
            } label: {
                Text(L("action.retry")).opacity(retrying ? 0 : 1)
                    .overlay { if retrying { ProgressView().controlSize(.small) } }
            }
            .disabled(retrying)
            .accessibilityLabel(L("action.retry"))
        }
    }
}

// Size once when the popover opens. Later tools and long diagnostics scroll above the stationary actions.
private struct MenuReadingsViewport<Content: View>: View {
    let report: LiveUsage?
    @ViewBuilder let content: Content
    @ScaledMetric(relativeTo: .body) private var summaryHeight = 54.0
    @ScaledMetric(relativeTo: .body) private var toolHeight = 16.0
    @ScaledMetric(relativeTo: .subheadline) private var noteHeight = 14.0
    @State private var openingRows: Int
    @State private var openingNotes: Int

    init(report: LiveUsage?, @ViewBuilder content: () -> Content) {
        self.report = report
        self.content = content()
        _openingRows = State(initialValue: Self.rows(report))
        _openingNotes = State(initialValue: Self.notes(report))
    }

    private static func rows(_ report: LiveUsage?) -> Int { min(6, report?.clients.count ?? 3) }
    private static func notes(_ report: LiveUsage?) -> Int {
        ((report?.summary.partialDays ?? 0) > 0 ? 1 : 0) + ((report?.summary.unpricedTokens ?? 0) > 0 ? 1 : 0)
    }

    var body: some View {
        let listHeight = openingRows == 0 ? 0 : 20 + Double(openingRows) * (18 + toolHeight)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: summaryHeight + Double(openingNotes) * (12 + noteHeight) + listHeight)
        .onAppear {
            openingRows = Self.rows(report)
            openingNotes = Self.notes(report)
        }
    }
}
