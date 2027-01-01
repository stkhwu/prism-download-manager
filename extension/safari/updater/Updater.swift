import AppKit
import CryptoKit
import Darwin
import Security

private let fm = FileManager.default
private let identifier = "dev.prism.manager"
private let extensionPath = "Contents/PlugIns/PrismSafari.appex"
private let appPath = URL(fileURLWithPath: "/Applications/Prism.app", isDirectory: true)
private let verifyHelp = "The app signature check failed. The updater needs a complete, signed copy of Prism."

// Use the development certificate that signed this running updater. A rebuilt
// helper can select a different local certificate without changing the source.
private struct SigningIdentity {
    let selector: String
    let team: String

    init() throws {
        var process: SecCode?
        var code: SecStaticCode?
        var information: CFDictionary?
        var name: CFString?
        guard SecCodeCopySelf([], &process) == errSecSuccess, let process,
              SecCodeCopyStaticCode(process, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation),
                                            &information) == errSecSuccess,
              let info = information as? [String: Any],
              let team = info[kSecCodeInfoTeamIdentifier as String] as? String,
              team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil,
              let certificates = info[kSecCodeInfoCertificates as String] as? [SecCertificate],
              let leaf = certificates.first,
              SecCertificateCopyCommonName(leaf, &name) == errSecSuccess,
              let name = name as String?, name.hasPrefix("Apple Development: ") else {
            throw UpdateProblem("Rebuild this updater with your Apple Development certificate.")
        }
        self.team = team
        // codesign accepts a SHA-1 fingerprint as an unambiguous Keychain selector.
        selector = Insecure.SHA1.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02X", $0) }.joined()
    }

    func verify(_ bundle: URL) throws {
        let requirement = "=anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        try tool("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R", requirement, bundle.path],
                 "The signature or signing team didn’t match. Rebuild the updater with the same Apple Development team as your extension.")
    }
}

private extension URL {
    func plus(_ path: String) -> URL { appendingPathComponent(path) }
    var exists: Bool { fm.fileExists(atPath: path) }
    func info() throws -> [String: Any] {
        let data = try Data(contentsOf: plus("Contents/Info.plist"))
        guard let dict = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw UpdateProblem("Prism’s application information is unreadable.")
        }
        return dict
    }
    func verifySignature() throws {
        try tool("/usr/bin/codesign", ["--verify", "--deep", "--strict", path], verifyHelp)
    }
}

struct Snapshot: Equatable {
    let version: String
    let hasSafari: Bool
    let hasSettings: Bool
    let executableHash: Data
    let inode: UInt64
    let signature: Data

    init(_ url: URL) throws {
        let missing = "Keep Prism at /Applications/Prism.app and try again."
        try require(url.exists && url.resolvingSymlinksInPath().path == url.standardizedFileURL.path, missing)
        let plist = try url.info()
        guard let version = plist["CFBundleShortVersionString"] as? String, isVersion(version),
              plist["CFBundleIdentifier"] as? String == identifier,
              plist["CFBundleExecutable"] as? String == "prism",
              fm.isExecutableFile(atPath: url.plus("Contents/MacOS/prism").path),
              fm.isExecutableFile(atPath: url.plus("Contents/MacOS/prism-native-host").path),
              let fileID = try fm.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber else {
            throw UpdateProblem("This version of Prism doesn’t have the expected app and browser helper. Installation stopped.")
        }
        // Older custom builds have no plist marker. Identify both native
        // SafariServices commands, independent of the extension on disk.
        let executable = try Data(contentsOf: url.plus("Contents/MacOS/prism"), options: .mappedIfSafe)
        hasSettings = ["getStateOfSafariExtensionWithIdentifier:completionHandler:",
                       "showPreferencesForExtensionWithIdentifier:completionHandler:",
                       identifier + ".Safari"].allSatisfy { executable.range(of: Data($0.utf8)) != nil }
        executableHash = Data(SHA256.hash(data: executable))
        self.version = version
        inode = fileID.uint64Value
        signature = Data(SHA256.hash(data: try Data(contentsOf: url.plus("Contents/_CodeSignature/CodeResources"))))
        let plug = url.plus(extensionPath)
        if plug.exists {
            let info = try plug.info()
            try require(info["CFBundleIdentifier"] as? String == identifier + ".Safari",
                        "A different Safari extension uses this location. Installation stopped.")
            hasSafari = info["CFBundleShortVersionString"] as? String == version &&
                fm.isExecutableFile(atPath: plug.plus("Contents/MacOS/PrismSafariExtension").path)
        } else { hasSafari = false }
    }
}

struct Plan {
    let original: Snapshot
    let release: Release
    var current: String { original.version }
    var latest: String { release.version }
    var hasSafari: Bool { original.hasSafari }
    var needsUpdate: Bool { current.compare(latest, options: .numeric) == .orderedAscending }
    var hasSettings: Bool { original.hasSettings }
    var canRebuild: Bool { current == latest }
    var needsRepair: Bool { canRebuild && (!hasSafari || !hasSettings) }
}

struct Receipt {
    let backup: URL
    let reopened: Bool
}

struct Updater {
    private let target: URL
    private let resources: URL
    private let storage: URL
    private let signing: SigningIdentity

    static func check() throws -> Plan {
        let original = try Snapshot(appPath)
        return Plan(original: original, release: try Release.fetch())
    }

    static func install(_ plan: Plan, progress: (Double, String) -> Void) throws -> Receipt {
        guard let resources = Bundle.main.resourceURL else {
            throw UpdateProblem("Rebuild the updater to restore its Safari resources.")
        }
        let storage = fm.homeDirectoryForCurrentUser.plus("Library/Application Support/Prism Safari Updater")
        let updater = try Updater(target: appPath, resources: resources, storage: storage, signing: SigningIdentity())
        return try updater.perform(plan, progress: progress)
    }

    static let logURL = fm.homeDirectoryForCurrentUser.plus("Library/Logs/Prism Safari Updater/Build.log")

    private func build(_ release: Release, in scratch: URL, progress: (Double, String) -> Void) throws {
        try signing.verify(Bundle.main.bundleURL)
        try release.manifest.write(to: scratch.plus("latest.json"), options: .withoutOverwriting)
        let cache = fm.homeDirectoryForCurrentUser.plus("Library/Caches/local.prism.SafariUpdater")
        try fm.createDirectory(at: Self.logURL.deletingLastPathComponent(), withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        try Data().write(to: Self.logURL, options: .atomic)
        let log = try FileHandle(forWritingTo: Self.logURL)
        defer { try? log.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-S", "-B", "-u", resources.plus("rebuild.py").path,
                             release.version, signing.selector, cache.path]
        process.currentDirectoryURL = scratch
        process.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": NSHomeDirectory(),
                               "LC_ALL": "en_US.UTF-8", "TMPDIR": NSTemporaryDirectory(),
                               "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
                               "GIT_TERMINAL_PROMPT": "0"]
        let pipe = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = log
        try process.run()
        var pending = Data()
        var stage = 0
        while true {
            let bytes = pipe.fileHandleForReading.availableData
            if bytes.isEmpty { break }
            pending.append(bytes)
            while let newline = pending.firstIndex(of: 10) {
                let line = String(decoding: pending[..<newline], as: UTF8.self)
                pending.removeSubrange(...newline)
                let parts = line.split(separator: " ", maxSplits: 1)
                if parts.count == 2, let value = Int(parts[0]), (1...83).contains(value) {
                    stage = value
                    progress(Double(value) / 100, String(parts[1]))
                }
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let reason: String
            switch stage {
            case 0: reason = "Check Xcode and make sure at least 8 GB of disk space is free."
            case 5: reason = "Couldn’t verify the official source. Check your connection and GitHub CLI."
            case 12: reason = "This release conflicts with the Safari changes. The updater may need a newer patch."
            case 17, 22: reason = "Couldn’t prepare the build tools or dependencies. Check your connection and disk space."
            case 78: reason = "Couldn’t build or sign the extension. Check Xcode and your Apple Development certificate."
            default: reason = "The source build or Safari tests failed."
            }
            throw UpdateProblem(reason + " Prism is unchanged. Choose Show Log for details.")
        }
    }

    private func validate(_ app: URL, version: String) throws {
        for name in ["prism", "prism-native-host", "PrismSafariExtension"] {
            let bundle = name == "PrismSafariExtension" ? app.plus(extensionPath) : app
            try tool("/usr/bin/lipo", [bundle.plus("Contents/MacOS/" + name).path, "-verify_arch", "arm64"],
                     "This build is missing a required Apple silicon executable.")
        }
        try signing.verify(app)
        try signing.verify(app.plus("Contents/MacOS/prism-native-host"))
        let plug = app.plus(extensionPath)
        try signing.verify(plug)
        let state = try Snapshot(app)
        let ext = try plug.info()
        let descriptor = ext["NSExtension"] as? [String: Any]
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: plug.plus("Contents/Resources/manifest.json"))) as? [String: Any]
        let info = try app.info()
        try require(state.version == version && state.hasSafari && state.hasSettings &&
                    descriptor?["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension" &&
                    ext["CFBundleVersion"] as? String == info["CFBundleVersion"] as? String &&
                    manifest?["version"] as? String == version,
                    "The Safari extension or settings panel didn’t pass its final checks.")
    }

    private func backup(_ version: String) throws -> URL {
        let directory = storage.plus("Backups")
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let file = directory.plus("Prism-\(version)-\(stamp)-\(UUID().uuidString.prefix(6)).zip")
        let error = "Couldn’t save and verify a backup. Check your free disk space and try again."
        do {
            try tool("/usr/bin/ditto", ["-c", "-k", "--keepParent", "--norsrc", "--noextattr", target.path, file.path], error)
            try tool("/usr/bin/unzip", ["-tq", file.path], error)
        } catch {
            try? fm.removeItem(at: file)
            throw error
        }
        return file
    }

    private func stillCurrent(_ plan: Plan) throws {
        try require(try Snapshot(target) == plan.original,
                    "Prism changed while the updater was open. Check again before continuing.")
        try target.verifySignature()
        let existing = target.plus(extensionPath)
        if existing.exists { try signing.verify(existing) }
    }

    private func quitPrism() throws -> Bool {
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: identifier)
        guard !instances.isEmpty else { return false }
        try require(instances.allSatisfy { $0.bundleURL?.resolvingSymlinksInPath().path == target.path },
                    "Another copy of Prism is open. Quit it and try again.")
        for process in instances { _ = process.terminate() }
        for _ in 0..<100 {
            if instances.allSatisfy({ $0.isTerminated }) { return true }
            Thread.sleep(forTimeInterval: 0.15)
        }
        throw UpdateProblem("Prism is still running. Quit it from its menu bar icon, then try again.")
    }

    private func reopen() -> Bool {
        return (try? tool("/usr/bin/open", [target.path], "Open Prism in Applications.")) != nil
    }

    private func exchange(with prepared: URL) throws {
        // Both bundles are on the same APFS volume. A failed swap leaves both paths intact.
        if renamex_np(prepared.path, target.path, UInt32(RENAME_SWAP)) != 0 {
            let error = errno
            if error == EPERM || error == EACCES {
                throw UpdateProblem("macOS blocked the change. Allow Prism Safari Updater under System Settings → Privacy & Security → App Management, then try again.")
            }
            throw UpdateProblem("macOS couldn’t exchange the two app copies (\(error)). Check that Prism is on the startup disk.")
        }
    }

    private func perform(_ plan: Plan, progress: (Double, String) -> Void) throws -> Receipt {
        try require(plan.needsUpdate || plan.canRebuild, "This updater won’t downgrade Prism.")
        try fm.createDirectory(at: storage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let lock = Darwin.open(storage.plus("update.lock").path, O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        try require(lock >= 0, "Couldn’t open the updater’s local working folder.")
        defer { Darwin.close(lock) }
        try require(flock(lock, LOCK_EX | LOCK_NB) == 0, "Another Prism update is already running.")
        try stillCurrent(plan)
        let scratch = fm.temporaryDirectory.resolvingSymlinksInPath().plus("Prism-\(UUID().uuidString).noindex")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keep = false
        defer { if !keep { try? fm.removeItem(at: scratch) } }
        let prepared = scratch.plus("signed/Prism.app")
        try build(plan.release, in: scratch, progress: progress)
        progress(0.87, "Checking the app, Safari extension and settings panel…")
        try validate(prepared, version: plan.latest)
        let verified = try Snapshot(prepared)
        try stillCurrent(plan)
        progress(0.90, "Saving a backup of Prism \(plan.current)…")
        let saved = try backup(plan.current)
        progress(0.93, "Waiting for Prism to quit…")
        let wasRunning = try quitPrism()
        do {
            try stillCurrent(plan)
            try require(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty,
                        "Prism reopened during the update. Quit it and try again.")
            progress(0.95, "Replacing Prism and checking the installation…")
            try exchange(with: prepared)
            do {
                try validate(target, version: plan.latest)
                try require(try Snapshot(target) == verified, "The installed app differs from the verified build.")
            } catch {
                do { try exchange(with: prepared) } catch {
                    keep = true
                    throw UpdateProblem("The installation check and rollback both failed. Quit Prism and restore your backup from \(saved.path).")
                }
                throw UpdateProblem("The installation check failed. Your previous Prism app has been restored.")
            }
        } catch {
            if wasRunning && !keep, (try? stillCurrent(plan)) != nil { _ = reopen() }
            throw error
        }
        progress(0.98, "Opening Prism…")
        return Receipt(backup: saved, reopened: reopen())
    }
}
