// [INPUT]: A built-in provider, its login source and, for Langdock, the user's explicit browser profile choice.
// [OUTPUT]: Validated, owner-only configuration for provider fields, token accounts and selected sessions.
// [POS]: Only fields consumed by the bundled provider are writable. No arbitrary settings or headers.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Darwin
import Foundation

/// Langdock requires one explicit selection. Only the collector can inspect the selected session.
struct SubscriptionBrowserProfile: Equatable, Sendable {
    enum Browser: String, CaseIterable, Sendable { case chrome, edge, safari }
    let browser: Browser
    let url: URL

    init?(browser: Browser, url: URL) {
        guard url.isFileURL, (url.host ?? "").isEmpty, url.path != "/",
              !url.path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              browser == .safari ? !url.hasDirectoryPath : url.hasDirectoryPath else { return nil }
        self.browser = browser
        self.url = url.standardizedFileURL
    }
}

enum SubscriptionCredentialField: Sendable {
    case secret, projectID, keyID, teamID, workspaceID, baseURL, userAgent

    static func required(for provider: String, kind: SubscriptionClient.Credential) -> Self? {
        if provider == "workbuddy", kind == .cookie { return .userAgent }
        guard kind == .apiKey else { return nil }
        switch provider {
        case "futureagi": return .secret
        case "cosmic": return .projectID
        case "exa": return .keyID
        case "xai": return .teamID
        case "flora": return .workspaceID
        case "sub2api", "llmproxy", "litellm", "bifrost": return .baseURL
        default: return nil
        }
    }

    func valid(_ value: String) -> Bool {
        guard !value.isEmpty || self == .userAgent, value.utf8.count < 16_384,
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return false }
        switch self {
        case .userAgent:
            return value.utf8.count <= 1_024 && value.utf8.allSatisfy { (32...126).contains($0) }
        case .secret:
            return !value.trimmingCharacters(in: .whitespaces).isEmpty
        case .baseURL:
            return Self.destination(value) != nil
        case .workspaceID:
            return value.hasPrefix("ws_") && (4...256).contains(value.utf8.count)
                && value.dropFirst(3).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        case .projectID, .keyID, .teamID:
            return value.utf8.count <= 256 && value != "." && value != ".."
                && value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "._-".contains($0)) }
        }
    }

    /// Show exactly the authority that will receive the key. Reject ambiguous URL spellings, user info,
    /// queries and fragments. A cleartext gateway must be running on this Mac.
    static func destination(_ text: String) -> String? {
        guard text.utf8.count <= 2048,
              let parts = URLComponents(string: text, encodingInvalidCharacters: false),
              let scheme = parts.scheme, let host = parts.host, !host.isEmpty, parts.url != nil,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        let loopback = ["localhost", "127.0.0.1", "[::1]"].contains(host.lowercased())
        guard scheme.lowercased() == "https" || (scheme.lowercased() == "http" && loopback) else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") {
            var address = in6_addr()
            guard inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &address) == 1 else { return nil }
        } else {
            let labels = host.split(separator: ".", omittingEmptySubsequences: false)
            guard host.utf8.count <= 253, labels.allSatisfy({ label in
                (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-"
                    && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-") }
            }) else { return nil }
        }
        let authority = host + (parts.port.map { ":\($0)" } ?? "")
        guard text == "\(scheme)://\(authority)\(parts.path)",
              !parts.path.contains("//"), !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }),
              parts.path.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "/._-~".contains($0)) })
        else { return nil }
        return authority
    }

    private static func entry(_ provider: String, login: SubscriptionRegion.Login,
                              region: SubscriptionRegion?) throws -> [String: Any] {
        let choices = SubscriptionRegion.options(for: provider, login: login)
        guard region.map(choices.contains) ?? choices.isEmpty else { throw SubscriptionClient.Failure.invalidCredential }
        var fields: [String: Any] = region?.fields ?? [:]
        fields["id"] = provider
        return fields
    }

    static func seed(_ file: URL, provider: String, kind: SubscriptionClient.Credential, value: String,
                     webSource: Bool = false, region: SubscriptionRegion? = nil) throws {
        var entry = try entry(provider, login: kind == .apiKey ? .apiKey : .cookie, region: region)
        if kind == .cookie && webSource { entry["source"] = "web" }
        if kind == .apiKey && region != nil {
            entry["source"] = "api"
            entry["cookieSource"] = "off"
        }
        guard let field = required(for: provider, kind: kind) else {
            guard value.isEmpty else { throw SubscriptionClient.Failure.invalidCredential }
            if entry.count > 1 { try write(entry, to: file) }
            return
        }
        guard field.valid(value) else { throw SubscriptionClient.Failure.invalidCredential }
        switch field {
        case .secret:
            // FutureAGIProviderDescriptor reads this plugin secret, not the generic secretKey.
            entry["pluginSecrets"] = ["FI_SECRET_KEY": value]
        case .projectID, .keyID, .teamID, .workspaceID:
            // PluginProviderSpec projects workspaceID to each plugin's declared environment key.
            entry["workspaceID"] = value
        case .baseURL:
            entry["enterpriseHost"] = value
        case .userAgent:
            if !value.isEmpty { entry["workBuddyUserAgent"] = value }
        }
        try write(entry, to: file)
    }

    static func seedBrowser(_ file: URL, provider: String, profile: SubscriptionBrowserProfile?,
                            region: SubscriptionRegion?) throws {
        var fields = try entry(provider, login: .browser, region: region)
        fields["enabled"] = true
        fields["source"] = "web"
        fields["cookieSource"] = "auto"
        if let profile {
            fields["browserID"] = profile.browser.rawValue
            fields["browserProfileID"] = profile.url.path
        }
        try write(fields, to: file)
    }

    /// The pinned CLI reads DeepSeek keys only from token accounts or the environment, not apiKey.
    static func seedDeepSeekKey(_ file: URL, key: String) throws {
        let account: [String: Any] = ["id": UUID().uuidString, "label": "Tokenory",
                                      "addedAt": Date().timeIntervalSince1970, "token": key]
        let accounts: [String: Any] = ["version": 1, "activeIndex": 0, "accounts": [account]]
        try write(["id": "deepseek", "enabled": true, "source": "api", "cookieSource": "off",
                   "tokenAccounts": accounts], to: file)
    }

    static func acceptsSession(_ secret: String, provider: String) -> Bool {
        switch provider {
        case "lumo":
            // Only one Lumo AUTH cookie is accepted. Never persist the rest of a copied cookie jar.
            return secret.wholeMatch(of: #/AUTH-[A-Za-z0-9_-]{1,256}=[A-Za-z0-9_.+~/-][A-Za-z0-9_.+/=~-]{0,8191}/#) != nil
        case "deepseek":
            return !secret.contains(where: { $0.isWhitespace || $0 == ";" })
        default: return true
        }
    }

    private static func write(_ entry: [String: Any], to file: URL) throws {
        // Let the collector merge the primary key over this fresh config. No old credential file is read.
        let fd = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw SubscriptionClient.Failure.configuration }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        do {
            let data = try JSONSerialization.data(withJSONObject: ["version": 1, "providers": [entry]])
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            throw SubscriptionClient.Failure.configuration
        }
    }
}
