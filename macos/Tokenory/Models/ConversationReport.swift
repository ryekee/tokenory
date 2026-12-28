// [INPUT]: Local sessions, live descendants, archived usage days and completed timing samples.
// [OUTPUT]: Conversation totals, full-day summaries and date-scoped Codex request selection.
// [POS]: Conversation IPC contract and formatting. Only the turn key travels with dashboard navigation.
import Foundation

struct ConversationQuery: Encodable, Sendable, Equatable {
    static let pageSize = 20
    var filter = UsageFilter()
    var search = ""
    var activeOnly = false
    var speedOnly = false
    var threadId: String?
    var threadClient: String?
    var timingsOnly = false
    var turnId: String?
    var turnDate: String?
    var offset = 0
}

struct ConversationReport: Decodable, Sendable, Equatable {
    let revision: Int64
    let total: Int
    let sessions: [ConversationSummary]
    let turns: [ConversationTurn]
    let details: [UsageDetail]
    let timings: [ConversationTiming]
    var days: [ConversationDay]?
}

struct ConversationDay: Decodable, Equatable, Sendable {
    let date: String
    let tokens: Int64
    let cost: Double?
    let partial: Bool
    let requests: Int64?
    let records: Int
    let averageSpeed: Double?
}

struct ConversationTiming: Decodable, Equatable, Sendable {
    let id: String
    let model: String
    let startMs: Int64
    let durationMs: Int64
    let generatedTokens: Int64
    let requests: Int64?
    var speed: Double? { durationMs > 0 ? Double(generatedTokens) * 1000 / Double(durationMs) : nil }
}

struct LiveChild: Decodable, Equatable, Sendable {
    let id: String
    let name: String?
    let speed: Double?
    let fast: Bool
}

struct ConversationSummary: Decodable, Equatable, Sendable {
    let client: String
    let id: String
    let title: String?
    let model: String?
    let lastMs: Int64
    let expiresMs: Int64?
    let turnCount: Int
    let durationMs: Int64
    let speed: Double?
    let averageSpeed: Double?
    let tokens: Int64
    let cost: Double?
    let partial: Bool
    let requests: Int64?
    let records: Int
    var children: [LiveChild]? = nil
    var fast: Bool? = nil
    var conversationID: UsageConversation.ID { .init(client: client, sessionId: id) }
    var active: Bool { expiresMs != nil }
    var name: String { title ?? clientName(client) + " · " + String(id.suffix(8)) }
    var rowID: String { client == "codex" ? id : client + ":" + id }
    var costText: String { records > 0 ? ConversationText.price(cost, partial: partial) : "—" }
    var averageSpeedText: String { ConversationText.speed(averageSpeed) }
    var speedText: String { active ? ConversationText.speed(speed) : averageSpeedText }
}

struct ConversationTurn: Decodable, Equatable, Sendable {
    struct Selection: Codable, Equatable, Sendable {
        let id: String
        let date: String?
    }
    enum Status: String, Decodable { case active, completed, aborted, unknown, unassigned }
    let id: String
    var date: String?
    var selection: Selection { Selection(id: id, date: date) }
    let model: String?
    let startMs: Int64
    let status: Status
    let durationMs: Int64?
    let reportedMs: Int64?
    let speed: Double?
    let tokens: Int64
    let cost: Double?
    let partial: Bool
    let requests: Int64?
    let records: Int
    var costText: String { ConversationText.price(cost, partial: partial) }
    var speedText: String { ConversationText.speed(speed) }
}

enum ConversationText {
    static func price(_ value: Double?, partial: Bool) -> String {
        guard let value else { return "—" }
        return (partial ? "≈" : "") + usd(value)
    }

    static func speed(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "—" }
        return TurnFormat.number(value) + " tok/s"
    }

    static func moment(_ milliseconds: Int64, date: Bool = true, timeZone: TimeZone = .autoupdatingCurrent) -> String {
        var style = Date.FormatStyle(locale: Localization.locale, timeZone: timeZone)
        if date { style = style.month(.abbreviated).day() }
        return Date(timeIntervalSince1970: Double(milliseconds) / 1000).formatted(style.hour().minute().second())
    }
}
