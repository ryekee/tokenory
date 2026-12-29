// [INPUT] Untrusted tokenory:// navigation URLs. Keep this contract identical on iOS and macOS.
// [OUTPUT] A navigation result. Reject system schemes. Only correlated Ground Control replies bypass confirmation. No ledger access.
import Foundation

struct TokenoryLink: Sendable {
    enum Action: String, Sendable { case open, overview, settings }
    enum Result: String, Codable, Sendable {
        case shown, cancelled, unsupported, unavailable, superseded
    }

    let id = UUID()
    let action: Action? // An unknown x-callback-url action can still return a safe error.
    private enum Recipient: Equatable {
        case groundControl(UUID)
        case thirdParty(String)
    }

    private var recipient: Recipient?
    private var callbacks: [String: URL] = [:]

    init?(_ url: URL) {
        let text = url.absoluteString
        guard text.utf8.count <= 8192, let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme?.lowercased() == "tokenory", components.fragment == nil,
              let fields = Self.fields(components) else { return nil }
        // Match the literal authority and path. Never normalize credentials, ports, encoded
        // separators or dot segments into an allowed action.
        let address = text.prefix { $0 != "?" }.lowercased()
        guard address.hasPrefix("tokenory://") else { return nil }
        let route = address.dropFirst("tokenory://".count)
        guard route.hasPrefix("x-callback-url/") else {
            guard fields.isEmpty else { return nil }
            switch route {
            case "", "open", "open/": action = .open
            case "overview", "overview/": action = .overview
            case "settings", "settings/": action = .settings
            default: return nil
            }
            return
        }

        let name = route.dropFirst("x-callback-url/".count)
        guard !name.isEmpty, name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) else {
            return nil
        }
        action = Action(rawValue: String(name))
        for (key, value) in fields {
            switch key {
            case "x-source": break // A label supplied by the sender is not authentication.
            case "x-success", "x-error", "x-cancel":
                guard let (target, owner) = Self.callback(value, for: key),
                      recipient == nil || recipient == owner else { return nil }
                recipient = owner
                callbacks[key] = target
            default: return nil
            }
        }
    }

    private static func fields(_ components: URLComponents) -> [String: String]? {
        var result: [String: String] = [:]
        var names: Set<String> = []
        for item in components.queryItems ?? [] {
            let key = item.name
            guard !key.isEmpty, key.utf8.allSatisfy({ isNameByte($0) || $0 == 95 }),
                  let value = item.value, !value.isEmpty, isPlainText(value),
                  names.insert(key.lowercased()).inserted else { return nil }
            result[key] = value
        }
        return result
    }

    private static func isNameByte(_ byte: UInt8) -> Bool {
        (65...90).contains(byte) || (97...122).contains(byte) || (48...57).contains(byte) || byte == 45 || byte == 46
    }

    private static func isPlainText(_ value: String) -> Bool {
        value.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil
    }

    // Require a literal custom-scheme authority. URLs are displayed verbatim, with
    // percent escapes intact. Do not let Foundation repair ambiguous addresses.
    private static func callback(_ text: String, for key: String) -> (URL, Recipient)? {
        guard let url = URL(string: text, encodingInvalidCharacters: false),
              let scheme = url.scheme?.lowercased(), url.absoluteString == text,
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let host = parts.percentEncodedHost, !host.isEmpty,
              host.utf8.allSatisfy({ isNameByte($0) || $0 == 95 }),
              !host.hasPrefix("."), !host.hasSuffix("."), !host.contains(".."),
              let prefix = parts.scheme,
              text.prefix(while: { $0 != "?" }) == prefix + "://" + host + parts.percentEncodedPath,
              parts.percentEncodedQuery != "", let query = fields(parts),
              !query.keys.contains(where: {
                  let name = $0.lowercased()
                  return name == "errorcode" || name == "errormessage" || name.hasPrefix("x-")
              }) else { return nil }

        if scheme == "gcontrol" {
            // This namespace has no third-party fallback, even for a single callback.
            guard text.hasPrefix("gcontrol://callback/" + key.dropFirst(2) + "?"),
                  let rawID = query["id"], let id = UUID(uuidString: rawID) else { return nil }
            return (url, .groundControl(id))
        }

        guard !blockedSchemes.contains(scheme), !blockedPrefixes.contains(where: scheme.hasPrefix),
              !parts.percentEncodedPath.contains("//"),
              parts.percentEncodedPath.split(separator: "/").allSatisfy({ segment in
                  segment != "." && segment != ".." && segment.utf8.allSatisfy { isNameByte($0) || $0 == 95 || $0 == 126 }
              }) else { return nil }
        return (url, .thirdParty(scheme))
    }

    private static let blockedSchemes: Set<String> = [
        "tokenory", "http", "https", "ftp", "ftps", "sftp", "ssh", "telnet", "smb", "cifs", "nwnode", "afp", "nfs", "vnc",
        "ws", "wss", "webdav", "webdavs", "file", "data", "blob", "filesystem", "about", "javascript",
        "vbscript", "intent", "shell", "command", "exec", "terminal", "x-man-page", "mailto", "tel",
        "telprompt", "sms", "smsto", "mms", "imessage", "facetime", "facetime-audio", "sip", "sips",
        "maps", "music", "photos", "message", "webcal", "webcals", "calshow", "prefs", "app-prefs",
        "shortcuts", "shortcutsapp", "workflow", "appstore", "macappstore", "macappstores", "market",
        "x-man-page-service", "help", "disk", "jar", "news", "nntp", "rtsp"
    ]
    private static let blockedPrefixes = ["itms", "x-apple", "apple", "com.apple.", "x-web-", "x-safari-"]

    fileprivate var mayReturnAutomatically: Bool {
        if case .groundControl = recipient { return true }
        return false
    }

    fileprivate func reply(_ result: Result) -> URL? {
        let error: (code: Int, message: String)
        switch result {
        case .shown: return callbacks["x-success"]
        case .cancelled: return callbacks["x-cancel"]
        case .unsupported: error = (404, "Unsupported action")
        case .unavailable: error = (503, "Page unavailable")
        case .superseded: error = (409, "Navigation superseded")
        }
        guard let target = callbacks["x-error"],
              var url = URLComponents(url: target, resolvingAgainstBaseURL: false) else { return nil }
        var suffix = URLComponents()
        suffix.queryItems = [
            URLQueryItem(name: "errorCode", value: String(error.code)),
            URLQueryItem(name: "errorMessage", value: error.message)
        ]
        // Preserve the sender's original percent escapes, including escaped separators and plus signs.
        url.percentEncodedQuery = [url.percentEncodedQuery, suffix.percentEncodedQuery].compactMap { $0 }.joined(separator: "&")
        return url.url
    }
}

/// The system can deliver a link before launch finishes. Only the latest pending
/// request can be acknowledged by an appearance event or a child window.
struct TokenoryNavigation {
    struct Confirmation: Identifiable {
        let id = UUID()
        fileprivate let url: URL
        var scheme: String { url.scheme ?? "" }
        var address: String { url.absoluteString }
    }

    private(set) var confirmation: Confirmation?
    private(set) var pending: TokenoryLink?
    private(set) var started = false

    mutating func begin(_ link: TokenoryLink) -> URL? {
        // Do not replace a destination under the user's finger or resurrect an old prompt.
        guard confirmation == nil else { return nil }
        let prior = pending
        started = false
        pending = link
        return prior?.mayReturnAutomatically == true ? prior?.reply(.superseded) : nil
    }

    mutating func startIfReady(_ ready: Bool) -> TokenoryLink? {
        guard ready, !started, let pending else { return nil }
        started = true
        return pending
    }

    mutating func finish(_ id: UUID, _ result: TokenoryLink.Result, allowConfirmation: Bool = true) -> URL? {
        guard let link = pending, link.id == id else { return nil }
        guard started || result == .superseded || result == .cancelled else { return nil }
        pending = nil
        started = false
        guard let url = link.reply(link.action == nil ? .unsupported : result) else { return nil }
        if link.mayReturnAutomatically { return url }
        if allowConfirmation && result != .superseded { confirmation = Confirmation(url: url) }
        return nil
    }

    /// Declining this prompt is not a cancellation of the completed navigation.
    mutating func answer(_ id: UUID, open: Bool) -> URL? {
        guard let prompt = confirmation, prompt.id == id else { return nil }
        confirmation = nil
        return open ? prompt.url : nil
    }
}
