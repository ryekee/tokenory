// [INPUT]: The local .build directory and a verified Xcode product or signed Production staging bundle.
// [OUTPUT]: Retire old instances, trash disposable QA apps, and show the dashboard or an independent update preview.
import AppKit
import CoreGraphics

let files = FileManager.default
let productID = "ee.ryek.tokenory"

struct LaunchError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func isQA(_ url: URL, id: String, staging: URL) -> Bool {
    let staged = url.standardizedFileURL.path.hasPrefix(staging.standardizedFileURL.path + "/")
    if id == productID { return staged }
    if id.hasPrefix(productID + ".qa.") { return true }
    // Older QA apps used per-experiment identifiers and sometimes renamed the executable.
    return (id.hasPrefix("ee.ryek.local.") || id.hasPrefix("ee.ryek.qa.")) &&
        files.fileExists(atPath: url.appendingPathComponent("Contents/Helpers/tokenory").path)
}

func disposableApps(in root: URL, staging: URL) throws -> [URL] {
    let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
    // Xcode products, signed trials and release archives have independent lifetimes.
    let reserved = ["xcode", "trials", "releases", "release-preparation"]
    let caches = ["Build", "DerivedData", "SourcePackages", "Intermediates.noindex", "Index.noindex", "ModuleCache.noindex"]
    guard (try root.resourceValues(forKeys: keys)).isSymbolicLink == false else {
        throw LaunchError("Cannot inspect the local build directory: \(root.path)")
    }
    var pending = [root]
    var copies: [URL] = []
    while let directory = pending.popLast() {
        for url in try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) {
            let info = try url.resourceValues(forKeys: keys)
            guard info.isDirectory == true, info.isSymbolicLink == false else { continue }
            if url.pathExtension == "app" {
                if let id = Bundle(url: url)?.bundleIdentifier, isQA(url, id: id, staging: staging) {
                    copies.append(url)
                }
            } else if info.isPackage != true, !caches.contains(url.lastPathComponent),
                      !(directory == root && reserved.contains(url.lastPathComponent)) {
                pending.append(url)
            }
        }
    }
    return copies.sorted { $0.path < $1.path }
}

func instances(disposable: Set<String>) -> [NSRunningApplication] {
    NSWorkspace.shared.runningApplications.filter { app in
        guard !app.isTerminated, let id = app.bundleIdentifier, let url = app.bundleURL else { return false }
        return id == productID || disposable.contains(url.resolvingSymlinksInPath().path)
    }
}

func waitFor(_ seconds: TimeInterval, until ready: () -> Bool) -> Bool {
    let deadline = ProcessInfo.processInfo.systemUptime + seconds
    while !ready() {
        guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.1))
    }
    return true
}

func hasVisibleWindow(_ pid: pid_t, preview: Bool) -> Bool {
    let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
    return (windows as? [[String: Any]])?.contains {
        guard $0[kCGWindowOwnerPID as String] as? pid_t == pid else { return false }
        if !preview { return $0[kCGWindowLayer as String] as? Int == 0 }
        guard let bounds = $0[kCGWindowBounds as String] as? [String: Any],
              let width = bounds["Width"] as? Double, let height = bounds["Height"] as? Double else { return false }
        return $0[kCGWindowLayer as String] as? Int == NSWindow.Level.floating.rawValue
            && width >= 350 && height >= 250
    } == true
}

func run() throws {
    let args = Array(CommandLine.arguments.dropFirst())
    guard args.count >= 2 else { throw LaunchError("Expected build directory and app path or --list-qa") }
    let root = URL(fileURLWithPath: args[0], isDirectory: true).standardizedFileURL
    let staging = root.appendingPathComponent("qa-instances", isDirectory: true)
    let copies = try disposableApps(in: root, staging: staging)
    if args[1] == "--list-qa" {
        for url in copies { print(url.path) }
        return
    }
    let source = URL(fileURLWithPath: args[1], isDirectory: true).resolvingSymlinksInPath()
    let parent = source.deletingLastPathComponent()
    let trials = root.appendingPathComponent("trials")
    guard trials.resolvingSymlinksInPath().path == trials.path else {
        throw LaunchError("Unexpected symlink at the local trial destination: \(trials.path)")
    }
    let production = parent.deletingLastPathComponent().path == trials.path && parent.lastPathComponent.hasPrefix(".launch-")
    let products = root.appendingPathComponent("xcode/Build/Products").resolvingSymlinksInPath()
    guard Bundle(url: source)?.bundleIdentifier == productID, source.lastPathComponent == "Tokenory.app",
          production || source.path.hasPrefix(products.path + "/") else {
        throw LaunchError("Invalid Tokenory build: \(source.path)")
    }
    let target = production ? trials.appendingPathComponent("latest/Tokenory.app") : source
    if production {
        let destination = target.deletingLastPathComponent()
        try files.createDirectory(at: destination, withIntermediateDirectories: true)
        guard destination.resolvingSymlinksInPath().path == destination.path,
              !files.fileExists(atPath: target.path) || (target.resolvingSymlinksInPath().path == target.path &&
                  Bundle(url: target)?.bundleIdentifier == productID) else {
            throw LaunchError("Unexpected contents at the local build destination: \(target.path)")
        }
    }
    let disposable = Set(copies.map { $0.resolvingSymlinksInPath().path })
    let previous = instances(disposable: disposable)
    for app in previous { _ = app.terminate() }
    // Tokenory's quit handler waits for its ledger worker to stop.
    guard waitFor(15, until: { instances(disposable: disposable).isEmpty }) else {
        let paths = instances(disposable: disposable).compactMap { $0.bundleURL?.path }
        throw LaunchError("Still running after quit: \(paths.joined(separator: ", "))")
    }
    if production {
        // Swap only after the old process and its worker have exited. The shell
        // removes the superseded bundle from its unique staging directory.
        if files.fileExists(atPath: target.path) {
            guard renamex_np(source.path, target.path, UInt32(RENAME_SWAP)) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        } else {
            try files.moveItem(at: source, to: target)
        }
    }
    func cleanCopies() throws {
        for url in copies {
            try files.trashItem(at: url, resultingItemURL: nil)
            print("Trashed QA app: \(url.path)")
        }
        print("Quit \(previous.count) instance(s); cleaned \(copies.count) QA app(s).")
    }
    if args.last == "--debug" { try cleanCopies(); return }

    let open = Process()
    open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    let modeArg = args.last ?? "run"
    let preview = modeArg == "--preview-update" || modeArg == "--preview-update-offer"
    open.arguments = preview ? ["-g", "-a", target.path, "--args", modeArg]
                             : ["-a", target.path, "--args", "--show-dashboard"]
    try open.run()
    open.waitUntilExit()
    guard open.terminationStatus == 0 else { throw LaunchError("Failed to open \(target.path)") }
    var launched: NSRunningApplication?
    guard waitFor(20, until: {
        let running = instances(disposable: disposable)
        guard running.count == 1, let app = running.first,
              app.bundleURL?.resolvingSymlinksInPath().path == target.path,
              app.isFinishedLaunching, hasVisibleWindow(app.processIdentifier, preview: preview) else { return false }
        launched = app
        return true
    }), let launched else { throw LaunchError("Could not verify a single running build with a visible window: \(target.path)") }
    if preview {
        print("Notice: policy=\(launched.activationPolicy.rawValue) active=\(launched.isActive)")
    } else if !launched.isActive { launched.activate(options: [.activateAllWindows]) }
    print("Opened \(target.path) (PID \(launched.processIdentifier))")
    try cleanCopies()
}

do { try run() } catch {
    FileHandle.standardError.write(Data("Tokenory launcher: \(error.localizedDescription)\n".utf8))
    exit(1)
}
