// [INPUT]: A private inherited Unix socket, dashboard commands and worker JSON lines.
// [OUTPUT]: Startup, results, navigation handoff and a host-routed request to show subscriptions in Overview or Settings.
// Link navigation carries only a local request ID and target, never a callback URL.
// [POS]: No listener, file paths, second ledger connection or credentials.
// [PROTOCOL]: Update this header on change, then check AGENTS.md
import Foundation
import Darwin
import Synchronization

struct DashboardPage: Codable, Sendable {
    let filter: UsageFilter
    let report: UsageReport
}

enum DashboardCommand: Codable, Sendable {
    case prepare(navigation: Data?, page: DashboardPage?)
    case show
    case navigate(UUID, overview: Bool)
    case navigationResult(UUID, TokenoryLink.Result)
    case conversation(UsageConversation.ID?)
    case languageChanged
    case visible
    case closed(Data?)
    case requestHandoff
    case handoff(navigation: Data?, visible: Bool)
    case settings
    case subscriptions
    case recap(Int?)
    case update
    case quit
}

/// A single reader queues control commands even before the main run loop
/// exists. Worker replies stay on the engine actor. Never hold the lock
/// during decoding, view construction, or a callback into AppKit.
final class DashboardInbox: Sendable {
    private let commands = Mutex<[DashboardCommand]>([])

    /// Only the transition from empty needs to schedule a main queue drain.
    func append(_ command: DashboardCommand) -> Bool {
        commands.withLock {
            $0.append(command)
            return $0.count == 1
        }
    }

    func next() -> DashboardCommand? {
        commands.withLock { $0.isEmpty ? nil : $0.removeFirst() }
    }

    var hasPresentation: Bool {
        commands.withLock { queue in
            queue.contains {
                switch $0 {
                case .show, .conversation, .navigate: true
                default: false
                }
            }
        }
    }
}

/// The only inherited endpoint is the child's standard input, used full duplex.
/// Control frames start with "!". Worker frames are forwarded as bytes, so the
/// host doesn't have to turn each large reply into a second tree of objects.
final class DashboardConnection: Sendable {
    static let childArgument = "--dashboard-child"
    static let isChild = CommandLine.arguments.dropFirst().first == childArgument
    static var inheritedSocketIsValid: Bool {
        var address = sockaddr()
        var size = socklen_t(MemoryLayout.size(ofValue: address))
        return getpeername(STDIN_FILENO, &address, &size) == 0 && address.sa_family == AF_UNIX
    }

    static let maxFrame = 64 * 1024 * 1024
    private let socket: FileHandle
    private let output = DispatchQueue(label: "ee.ryek.tokenory.dashboard.send", qos: .userInitiated)

    init(socket: FileHandle) {
        self.socket = socket
    }

    static func pair() throws -> (DashboardConnection, FileHandle) {
        var fds = [Int32](repeating: -1, count: 2)
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else { throw POSIXError(.EMFILE) }
        let handles = fds.map { FileHandle(fileDescriptor: $0, closeOnDealloc: true) }
        for handle in handles {
            var flag: Int32 = 1
            let fd = handle.fileDescriptor
            guard fcntl(fd, F_SETFD, FD_CLOEXEC) != -1,
                  setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &flag, socklen_t(MemoryLayout.size(ofValue: flag))) == 0
            else { throw POSIXError(.EIO) }
        }
        return (DashboardConnection(socket: handles[0]), handles[1])
    }

    func send(_ command: DashboardCommand) {
        output.async { [self] in
            do {
                var line = Data([33])
                try line.append(JSONEncoder().encode(command))
                try write(line)
            } catch { disconnect() }
        }
    }

    func forward(_ frame: Data) {
        output.async { [self] in
            do { try write(frame) } catch { disconnect() }
        }
    }

    private func write(_ frame: Data) throws {
        guard frame.count < Self.maxFrame else { throw POSIXError(.EMSGSIZE) }
        // Do not copy the entire reply just to append a newline.
        try socket.write(contentsOf: frame)
        try socket.write(contentsOf: [UInt8(10)])
    }

    func read(_ receive: @escaping @Sendable (Data) async -> Void,
              ended: @escaping @Sendable () async -> Void) {
        let (chunks, sink) = AsyncStream<Data>.makeStream()
        socket.readabilityHandler = { handle in
            // FileHandle.read(upToCount:) can wait for the entire length on a stream
            // socket, deadlocking a small control frame and its reply.
            var bytes = Data(count: 64 * 1024)
            let count = bytes.withUnsafeMutableBytes { Darwin.recv(handle.fileDescriptor, $0.baseAddress, $0.count, 0) }
            if count < 0 && errno == EINTR { return }
            guard count > 0 else {
                handle.readabilityHandler = nil
                sink.finish()
                return
            }
            bytes.count = count
            sink.yield(bytes)
        }
        Task.detached(priority: .userInitiated) { [self] in
            var framer = JSONLineFramer()
            do {
                for await bytes in chunks {
                    for frame in try framer.append(bytes) { await receive(frame) }
                }
            } catch { disconnect() }
            await ended()
        }
    }

    func disconnect() {
        // Unblock both the writer and the reader, including on application exit.
        _ = Darwin.shutdown(socket.fileDescriptor, SHUT_RDWR)
    }
}
