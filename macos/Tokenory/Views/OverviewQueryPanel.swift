// [INPUT]: A page-owned selection, tile visibility demand and an asynchronous read.
// [OUTPUT]: Selection-specific results, revision-aware reuse and fixed-slot loading/error content with one retry per query.
// [POS]: Keeps work and cached results alive while the scroll view recycles cards.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI

struct OverviewQueryPanel<Key: Hashable, Version: Hashable, Value, Content: View>: View {
    let key: Key
    let version: Version
    let isActive: Bool
    var retainWhileRefreshing = false
    let load: () async throws -> Value
    @ViewBuilder let content: (OverviewQueryState<Value>) -> Content

    @State private var results: [Key: (version: Version, value: Value)] = [:]
    @State private var failure: (key: Key, version: Version, message: String)?
    @State private var retry = 0

    private struct Request: Hashable {
        let key: Key?
        let version: Version
        let retry: Int
    }

    var body: some View {
        content(state)
        .task(id: Request(key: isActive ? key : nil, version: version, retry: retry)) {
            guard isActive, results[key]?.version != version else { return }
            failure = nil
            do {
                let value = try await load()
                try Task.checkCancellation()
                if results[key] == nil, results.count >= 16, let expired = results.keys.first {
                    results.removeValue(forKey: expired)
                }
                results[key] = (version, value)
            } catch {
                if !Task.isCancelled { failure = (key, version, error.localizedDescription) }
            }
        }
    }

    private var state: OverviewQueryState<Value> {
        if let failure, failure.key == key, failure.version == version { return .failed(failure.message) { retry += 1 } }
        if let result = results[key], result.version == version || retainWhileRefreshing {
            return .loaded(result.value)
        }
        return .loading
    }
}

enum OverviewQueryState<Value> {
    case loading
    case failed(String, retry: () -> Void)
    case loaded(Value)

    func map<Output>(_ transform: (Value) -> Output) -> OverviewQueryState<Output> {
        switch self {
        case .loading: .loading
        case .failed(let message, let retry): .failed(message, retry: retry)
        case .loaded(let value): .loaded(transform(value))
        }
    }

    @MainActor @ViewBuilder
    func tile<Content: View>(title: String, symbol: DesktopGlyph, showsStatus: Bool = true,
                             @ViewBuilder content: (Value) -> Content) -> some View {
        switch self {
        case .loaded(let value):
            content(value)
        case .failed(let message, let retry) where showsStatus:
            WorkspacePanel(surface: WorkspaceStyle.warningSurface) {
                VStack(alignment: .leading, spacing: 12) {
                    InsightTileTitle(title: title, symbol: symbol)
                    Text(message).font(.callout).lineLimit(4).help(message).textSelection(.enabled)
                    Button(L("action.retry"), action: retry)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .foregroundStyle(WorkspaceStyle.selection)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        default:
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 8) {
                    InsightTileTitle(title: title, symbol: symbol)
                    if showsStatus {
                        ProgressView().controlSize(.small).accessibilityLabel(L("usage.loading_stats"))
                    } else {
                        Text("—").font(DisplayNumberFont.font(for: .title3)).foregroundStyle(WorkspaceStyle.subtext)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .accessibilityElement(children: .contain)
            }
        }
    }
}
