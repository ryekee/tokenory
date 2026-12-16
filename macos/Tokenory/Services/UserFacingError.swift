// [INPUT]: Worker operation, stable error code and local system errors.
// [OUTPUT]: Localized recovery steps. Raw diagnostics stay out of user-facing strings.
import Foundation
import OSLog

enum UserFacingError {
    private static let log = Logger(subsystem: "ee.ryek.tokenory", category: "Recovery")

    // Only these explicit precondition failures are safe to re-preview automatically.
    static func previewChanged(_ error: Error) -> Bool {
        guard let error = error as? EngineError else { return false }
        return error.message.hasPrefix("import preview does not exist")
            || error.message == "coverage changed after preview; preview again"
            || error.message == "usage or source coverage changed after preview; preview again"
    }

    static func message(_ error: Error) -> String {
        if let engine = error as? EngineError { return description(for: engine) }
        if error is DecodingError || error is EncodingError { return L("error.protocol") }
        if error is URLError { return L("recovery.network") }
        if let file = error as? CocoaError {
            switch file.code {
            case .fileWriteOutOfSpace: return L("recovery.space")
            case .fileReadNoPermission, .fileWriteNoPermission: return L("recovery.permission")
            case .fileNoSuchFile, .fileReadNoSuchFile: return L("recovery.file")
            default: break
            }
        }
        let failure = error as NSError
        log.error("Local operation failed: domain=\(failure.domain, privacy: .public) code=\(failure.code)")
        return L("recovery.retry")
    }

    static func description(for error: EngineError) -> String {
        switch error.code {
        case "newerLedger": return L("recovery.newer")
        case "startup": return recovery(for: error.message, operation: "startup")
        case "missingHelper": return L("error.missing_helper")
        case "writerBusy": return L("ledger.busy.detail")
        case "busy": return L("error.busy")
        case "stopped": return L("error.stopped")
        case "timeout": return L("error.timeout")
        case "protocol": return L("error.protocol")
        case "version": return L("error.version")
        case "snapshotTooLarge", "tooLarge": return L("error.too_large")
        case "revision": return L("insight.revision_changed")
        default: break
        }
        return recovery(for: error.message, operation: error.operation ?? error.code)
    }

    // Older helpers provide only an anyhow diagnostic for these conditions.
    static func recovery(for diagnostic: String, operation: String) -> String {
        let text = diagnostic.lowercased()
        if text.contains("no space left") || text.contains("database or disk is full") { return L("recovery.space") }
        if text.contains("permission denied") || text.contains("operation not permitted") || text.contains("read-only file system") {
            return L("recovery.permission")
        }
        if text.contains("no such file or directory") { return L("recovery.file") }
        if text.contains("database was created by a newer") { return L("recovery.newer") }
        if text.contains("database disk image is malformed") || text.contains("file is not a database") {
            return L(operation == "restore" ? "recovery.restore" : "recovery.damaged")
        }
        if text.contains("changed after preview") || text.contains("preview does not exist") { return L("recovery.preview") }
        if text.contains("destination already exists") { return L("recovery.exists") }
        switch operation {
        case "importPreview": return L("recovery.import")
        case "importApply", "repriceApply": return L("recovery.preview")
        case "backup", "export": return L("recovery.destination")
        case "restore": return L("recovery.restore")
        case "refreshPrices": return L("recovery.network")
        case "scan": return L("recovery.scan")
        case "startup": return L("error.stopped")
        default: return L("recovery.retry")
        }
    }
}
