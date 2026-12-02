// [INPUT]: A page-owned selection, tile visibility demand and an asynchronous read.
// [OUTPUT]: The result for that selection, with revision-aware reuse across recent date ranges and card-local retry.
// [POS]: Keeps work and cached results alive while the scroll view recycles cards.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import SwiftUI

struct OverviewQueryPanel<Key: Hashable, Version: Hashable, Value, Content: View>: View {
    let key: Key
    let version: Version
    let isActive: Bool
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
        if let result = results[key], result.version == version { return .loaded(result.value) }
        return .loading
    }
}

enum OverviewQueryState<Value> {
    case loading
    case failed(String, retry: () -> Void)
    case loaded(Value)

    @MainActor @ViewBuilder
    func tile<Content: View>(title: String, symbol: DesktopGlyph, @ViewBuilder content: (Value) -> Content) -> some View {
        switch self {
        case .loaded(let value):
            content(value)
        case .loading:
            WorkspacePanel {
                VStack(alignment: .leading, spacing: 12) {
                    InsightTileTitle(title: title, symbol: symbol)
                    ProgressView().controlSize(.small).accessibilityLabel(L("usage.loading_stats"))
                }
            }
        case .failed(let message, let retry):
            WorkspacePanel(surface: WorkspaceStyle.warningSurface) {
                VStack(alignment: .leading, spacing: 12) {
                    InsightTileTitle(title: title, symbol: symbol)
                    Text(message).font(.callout)
                    Button(L("action.retry"), action: retry)
                        .buttonStyle(WorkspaceHoverStyle()).foregroundStyle(WorkspaceStyle.selection)
                }
            }
        }
    }
}
