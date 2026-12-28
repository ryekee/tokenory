// [INPUT]: Selected dimensions, ledger version and visible overview demand.
// [OUTPUT]: Localized recovery guidance. Cancellation-safe, revision-aware cached results with explicit retry and idle eviction.
// [POS]: One owner per query on the overview page, independent of tile reuse.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation

@MainActor
final class OverviewQueryPanel<Key: Hashable, Version: Hashable, Value> {
    private var results: [Key: (version: Version, value: Value)] = [:]
    private var current: Request?
    private var request: Task<Void, Never>?
    private var loader: (@MainActor () async throws -> Value)?
    private var stateChanged: ((OverviewQueryState<Value>) -> Void)?
    private var retain = false

    private struct Request: Equatable {
        var key: Key
        var version: Version
        var active: Bool
    }

    func update(key: Key, version: Version, isActive: Bool, retainWhileRefreshing: Bool = false,
                load: @escaping @MainActor () async throws -> Value, content: @escaping (OverviewQueryState<Value>) -> Void) {
        let next = Request(key: key, version: version, active: isActive)
        loader = load
        stateChanged = content
        retain = retainWhileRefreshing
        guard current != next else { return }
        current = next
        start(next)
    }

    func pause() {
        request?.cancel()
        request = nil
        current = nil
        loader = nil
        stateChanged = nil
    }

    func releaseResults() {
        pause()
        results.removeAll()
    }

    private func start(_ next: Request) {
        request?.cancel()
        let cached = results[next.key]
        if let cached, retain || cached.version == next.version {
            stateChanged?(.loaded(cached.value))
        } else {
            stateChanged?(.loading)
        }
        guard next.active, cached?.version != next.version, let loader else { return }
        request = Task { [weak self] in
            do {
                let result = try await loader()
                try Task.checkCancellation()
                guard let self, current == next else { return }
                if results[next.key] == nil, results.count >= 16, let old = results.keys.first {
                    results.removeValue(forKey: old)
                }
                results[next.key] = (next.version, result)
                stateChanged?(.loaded(result))
            } catch {
                guard let self, !Task.isCancelled, current == next else { return }
                stateChanged?(.failed(UserFacingError.message(error)) { [weak self] in
                    guard let self, current == next else { return }
                    start(next)
                })
            }
        }
    }

    deinit { request?.cancel() }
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

}
