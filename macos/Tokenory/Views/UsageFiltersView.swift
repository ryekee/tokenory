// [INPUT]: Shared usage filters, named device catalogs and the Records conversation selection.
// [OUTPUT]: Grouped filters with stable toolbar geometry across busy and counted states, and conversation selection.
// [POS]: Filter toolbar; the conversation lookup runs only while its popover is open.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI

struct DashboardFilterButton: View {
    @Environment(UsageStore.self) private var store
    @State private var showing = false
    let sectionKey: String
    let isSpeed: Bool
    let deviceScope: Binding<OverviewDeviceScope>?

    private var filterCount: Int {
        if isSpeed { return [store.turnClient, store.turnModel].compactMap { $0 }.count }
        return [store.filter.client, store.filter.provider, store.filter.model].compactMap { $0 }.count
            + ((deviceScope?.wrappedValue ?? .all) == .all ? 0 : 1)
    }

    var body: some View {
        Button { showing.toggle() } label: {
            HStack(spacing: 4) {
                ZStack {
                    if isSpeed && store.turnsLoading && store.turnAnalytics != nil {
                        ProgressView().controlSize(.small)
                    } else {
                        DesktopLineSymbol(.filter, size: 16)
                    }
                }
                .frame(width: 16, height: 16)
                Text(L("filter.title"))
                Text(verbatim: String(filterCount)).monospacedDigit()
                    .opacity(filterCount == 0 ? 0 : 1).accessibilityHidden(true)
            }
        }
        .accessibilityIdentifier("dashboard-filters")
        .accessibilityLabel(L("filter.title"))
        .accessibilityValue(String(filterCount))
        .onChange(of: sectionKey) { _, _ in showing = false }
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                if isSpeed {
                    speedFilters
                } else {
                    UsageFiltersView(scope: deviceScope?.wrappedValue ?? .local)
                    if let deviceScope {
                        LabeledContent(L("filter.device_source")) {
                            WorkspaceDropdown(
                                label: L("filter.device_source"), selection: deviceScope,
                                options: store.cloud.deviceScopes, width: 180,
                                title: store.cloud.scopeTitle
                            )
                        }
                    }
                }
            }
            .labeledContentStyle(FilterRowStyle())
            .padding(16)
            .frame(width: 328)
        }
    }

    @ViewBuilder
    private var speedFilters: some View {
        LabeledContent {
            WorkspaceDropdown(
                label: L("field.tool"),
                selection: Binding(
                    get: { store.turnClient ?? "" },
                    set: { store.turnClient = $0.isEmpty ? nil : $0; store.turnModel = nil }
                ),
                options: [""] + (store.turnAnalytics?.capabilities.filter(\.supported).map(\.client) ?? ["codex"]),
                width: 180,
                title: { $0.isEmpty ? L("filter.tools") : clientName($0) },
                brand: { $0.isEmpty ? nil : ($0, .tool) }
            )
        } label: {
            HStack(spacing: 4) {
                Text(L("field.tool"))
                if let capabilities = store.turnAnalytics?.capabilities, !capabilities.isEmpty {
                    WorkspaceInfoPopover(title: L("turns.support")) {
                        AgentCoveragePopover(capabilities: capabilities)
                    }
                }
            }
        }
        LabeledContent(L("field.model")) {
            WorkspaceModelDropdown(
                selection: Binding(
                    get: { store.turnModel ?? "" },
                    set: { store.turnModel = $0.isEmpty ? nil : $0 }
                ),
                models: Array(Set((store.turnAnalytics?.models ?? []) + [store.turnModel].compactMap { $0 }))
            )
        }
    }
}

private struct FilterRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer(minLength: 8)
            configuration.content
        }
    }
}

struct UsageFiltersView: View {
    @Environment(UsageStore.self) private var store
    let scope: OverviewDeviceScope

    var body: some View {
        let catalogs = store.cloud.filterCatalogs(for: scope, local: store.catalog)
        LabeledContent(L("field.tool")) {
            WorkspaceDropdown(
                label: L("field.tool"), selection: dimension(\.client),
                options: [""] + Self.rankedFilterKeys(catalogs.flatMap(\.clients)),
                width: 180, title: { $0.isEmpty ? L("filter.tools") : clientName($0) },
                brand: { $0.isEmpty ? nil : ($0, .tool) }
            )
        }
        LabeledContent(L("field.provider")) {
            WorkspaceDropdown(
                label: L("field.provider"), selection: dimension(\.provider),
                options: [""] + Self.rankedFilterKeys(catalogs.flatMap(\.providers)),
                width: 180, title: { $0.isEmpty ? L("filter.providers") : $0 },
                brand: { $0.isEmpty ? nil : ($0, .provider) }
            )
        }
        LabeledContent(L("field.model")) {
            WorkspaceModelDropdown(selection: dimension(\.model), models: Array(Set(catalogs.flatMap(\.models).map(\.key))))
        }
    }

    static func rankedFilterKeys(_ groups: [UsageGroup]) -> [String] {
        var tokensByKey: [String: Int64] = [:]
        for group in groups {
            tokensByKey[group.key, default: 0] += group.summary.tokens
        }
        return tokensByKey.sorted { left, right in
            if left.value != right.value { return left.value > right.value }
            return left.key < right.key
        }.map(\.key)
    }

    private func dimension(_ keyPath: WritableKeyPath<UsageFilter, String?>) -> Binding<String> {
        Binding(
            get: { store.filter[keyPath: keyPath] ?? "" },
            set: { value in
                var filter = store.filter
                filter[keyPath: keyPath] = value.isEmpty ? nil : value
                filter.offset = 0
                store.filter = filter
            }
        )
    }
}

struct WorkspaceModelDropdown: View {
    @Binding var selection: String
    let models: [String]
    var width: CGFloat = 180
    var flexibleWidth = false

    var body: some View {
        let alphabeticalModels = models.sorted { left, right in
            let order = left.localizedStandardCompare(right)
            return order == .orderedSame ? left < right : order == .orderedAscending
        }
        WorkspaceDropdown(
            label: L("field.model"), selection: $selection, options: alphabeticalModels, width: width, popoverWidth: 330,
            search: .init(prompt: L("filter.search_models"), noResults: L("filter.no_models"), clearValue: ""),
            flexibleWidth: flexibleWidth,
            title: { $0.isEmpty ? L("filter.models") : $0 },
            brand: { $0.isEmpty ? nil : ($0, .model) }
        )
    }
}

struct ConversationPicker: View {
    @Environment(UsageStore.self) private var store
    @State private var showing = false
    @State private var search = ""
    @State private var completedLookup: ConversationLookup?
    @State private var loading = false
    @State private var options: [UsageConversation] = []
    @State private var failed = false
    @FocusState private var searchFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var lookup: ConversationLookup {
        var filter = store.filter
        filter.offset = 0
        return ConversationLookup(filter: filter, search: search.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    var body: some View {
        let selected = store.recordConversation
        let title = selected.map(conversationName) ?? L("record.conversations_all")
        Button {
            search = ""
            completedLookup = nil
            loading = false
            showing = true
        } label: {
            Label {
                Text(selected == nil ? L("record.conversation") : title)
                    .lineLimit(1).truncationMode(.tail).frame(maxWidth: 112)
                    .fixedSize(horizontal: true, vertical: false)
            } icon: {
                DesktopLineSymbol(.conversation, size: 16)
            }
            .labelStyle(.titleAndIcon)
        }
        .accessibilityIdentifier("dashboard-conversation")
        .accessibilityLabel(L("record.conversation"))
        .accessibilityValue(title)
        .popover(isPresented: $showing, arrowEdge: .bottom) {
            let request = lookup
            let refreshing = completedLookup != nil && (loading || completedLookup != request)
            VStack(spacing: 0) {
                HStack(spacing: 0) {
                    WorkspaceDropdownSearchField(prompt: L("record.conversation_search"), text: $search, focus: $searchFocused) {
                        if completedLookup == request, let first = options.first { select(first) }
                    }
                    if refreshing {
                        ProgressView().controlSize(.small)
                            .padding(.trailing, 14)
                            .accessibilityLabel(L("usage.loading"))
                    }
                }
                Divider()
                option(nil).padding(6)
                Divider()
                if completedLookup == nil {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(16)
                        .accessibilityLabel(L("usage.loading"))
                } else if failed {
                    HStack {
                        Text(L("record.conversations_failed")).foregroundStyle(.secondary)
                        Button(L("action.retry")) { Task { await load(request) } }
                    }.padding(16)
                } else if options.isEmpty {
                    Text(L("record.conversations_empty")).foregroundStyle(.secondary).padding(16)
                } else if options.count <= 4 {
                    conversationRows
                        .opacity(refreshing ? 0.65 : 1)
                        .animation(DashboardMotion.animation(DashboardMotion.state, reduceMotion: reduceMotion), value: refreshing)
                } else {
                    ScrollView { conversationRows }
                        .frame(height: 300)
                        .opacity(refreshing ? 0.65 : 1)
                        .animation(DashboardMotion.animation(DashboardMotion.state, reduceMotion: reduceMotion), value: refreshing)
                }
            }
            .frame(width: 385)
            .onAppear { searchFocused = true }
            .task(id: request) { await load(request) }
        }
    }

    private var conversationRows: some View {
        LazyVStack(spacing: 2) {
            ForEach(options) { option($0) }
        }.padding(6)
    }

    private func option(_ conversation: UsageConversation?) -> some View {
        let selected = store.recordConversation?.id == conversation?.id
        return WorkspaceDropdownRow(selected: selected, action: { select(conversation) }) {
            if let conversation {
                BrandIcon(name: conversation.id.client, kind: .tool)
                VStack(alignment: .leading, spacing: 3) {
                    Text(conversationName(conversation)).lineLimit(2).multilineTextAlignment(.leading)
                    Text(conversationContext(conversation))
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            } else {
                Text(L("record.conversations_all"))
            }
        }
    }

    private func select(_ conversation: UsageConversation?) {
        store.selectConversation(conversation)
        showing = false
    }

    private func conversationName(_ conversation: UsageConversation) -> String {
        conversation.title ?? "\(clientName(conversation.id.client)) · \(lastActivity(conversation))"
    }

    private func conversationContext(_ conversation: UsageConversation) -> String {
        let context: [String?]
        if conversation.title != nil {
            context = [clientName(conversation.id.client), conversation.model, lastActivity(conversation)]
        } else {
            let id = conversation.id.sessionId
            let shortID = id.count > 8 ? "…\(id.suffix(8))" : id
            context = [conversation.model, shortID]
        }
        return context.compactMap { $0 }.joined(separator: " · ")
    }

    private func lastActivity(_ conversation: UsageConversation) -> String {
        if let timestamp = conversation.lastTimestampMs {
            return TurnFormat.timestamp(Date(timeIntervalSince1970: Double(timestamp) / 1000))
        }
        return Localization.day(conversation.lastDate)
    }

    private func load(_ request: ConversationLookup) async {
        guard !Task.isCancelled, showing, lookup == request else { return }
        loading = true
        do {
            if !request.search.isEmpty { try await Task.sleep(for: .milliseconds(180)) }
            let matches = try await store.findConversations(request)
            guard !Task.isCancelled, showing, lookup == request else { return }
            options = matches
            failed = false
        } catch {
            guard !Task.isCancelled, showing, lookup == request else { return }
            options = []
            failed = true
        }
        completedLookup = request
        loading = false
    }
}
