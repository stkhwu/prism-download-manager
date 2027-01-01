import AppKit
import CryptoKit
import Darwin
import Security

private let fm = FileManager.default
private let identifier = "dev.prism.manager"
private let extensionPath = "Contents/PlugIns/PrismSafari.appex"
private let appPath = URL(fileURLWithPath: "/Applications/Prism.app", isDirectory: true)
private let signingHelp = "Couldn’t sign the new copy. Check that your Apple Development certificate is valid in Xcode and that Keychain allows codesign to use it."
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
    var needsRepair: Bool { current == latest && !hasSafari }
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

    private func embed(_ app: URL, version: String) throws {
        let base = try Snapshot(app)
        try require(base.version == version && !app.plus("Contents/PlugIns").exists,
                    "Prism’s version or plug-ins have changed. Installation stopped to protect your existing setup.")
        try app.verifySignature()
        for name in ["prism", "prism-native-host"] {
            try tool("/usr/bin/lipo", [app.plus("Contents/MacOS/" + name).path, "-verify_arch", "arm64"],
                     "The Prism release doesn’t include the required Apple silicon files.")
        }
        // The signed bundle seals the zip and both entitlements. Check them immediately before use.
        try signing.verify(Bundle.main.bundleURL)
        let plugins = app.plus("Contents/PlugIns")
        let plug = app.plus(extensionPath)
        try fm.createDirectory(at: plugins, withIntermediateDirectories: false)
        try tool("/usr/bin/ditto", ["-x", "-k", resources.plus("PrismSafari.zip").path, plugins.path],
                 "Couldn’t unpack the saved Safari extension.")
        try signing.verify(plug)
        let info = try app.info()
        var ext = try plug.info()
        for key in ["CFBundleShortVersionString", "CFBundleVersion", "LSMinimumSystemVersion"] {
            guard let value = info[key] as? String, !value.isEmpty else {
                throw UpdateProblem("This release uses unexpected macOS version information.")
            }
            ext[key] = value
        }
        let plist = try PropertyListSerialization.data(fromPropertyList: ext, format: .xml, options: 0)
        try plist.write(to: plug.plus("Contents/Info.plist"), options: .atomic)
        let manifestURL = plug.plus("Contents/Resources/manifest.json")
        guard var manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any] else {
            throw UpdateProblem("The saved extension manifest couldn’t be read.")
        }
        manifest["version"] = version
        try JSONSerialization.data(withJSONObject: manifest, options: [.sortedKeys]).write(to: manifestURL, options: .atomic)

        // Sign nested code before the containing bundle. Use the Mac’s own identity.
        let sign = ["--force", "--sign", signing.selector, "--options", "runtime", "--timestamp=none"]
        try tool("/usr/bin/codesign", sign + [app.plus("Contents/MacOS/prism-native-host").path], signingHelp)
        try tool("/usr/bin/codesign", sign + ["--entitlements", resources.plus("Safari.entitlements").path, plug.path], signingHelp)
        try tool("/usr/bin/codesign", sign + ["--entitlements", resources.plus("Prism.entitlements").path, app.path], signingHelp)
    }

    private func validate(_ app: URL, version: String) throws {
        try signing.verify(app)
        try signing.verify(app.plus("Contents/MacOS/prism-native-host"))
        let plug = app.plus(extensionPath)
        try signing.verify(plug)
        let state = try Snapshot(app)
        let ext = try plug.info()
        let descriptor = ext["NSExtension"] as? [String: Any]
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: plug.plus("Contents/Resources/manifest.json"))) as? [String: Any]
        let info = try app.info()
        try require(state.version == version && state.hasSafari &&
                    descriptor?["NSExtensionPointIdentifier"] as? String == "com.apple.Safari.web-extension" &&
                    ext["CFBundleVersion"] as? String == info["CFBundleVersion"] as? String &&
                    manifest?["version"] as? String == version,
                    "The embedded Safari extension didn’t pass its final checks.")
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
        try require(plan.needsUpdate || plan.needsRepair, "Prism is already up to date.")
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
        let archive = scratch.plus("Prism.app.tar.gz")
        let prepared = scratch.plus("Prism.app")
        progress(0.1, "Downloading Prism \(plan.latest)…")
        try plan.release.fetchArchive(to: archive)
        progress(0.36, "Checking Prism’s publisher signature…")
        try plan.release.verify(archive)
        let extractionError = "Prism’s update package has an unexpected layout."
        let list = try tool("/usr/bin/tar", ["-tzf", archive.path], extractionError)
        try require(list.split(separator: "\n").allSatisfy {
            $0.hasPrefix("Prism.app/") && !$0.split(separator: "/").contains("..")
        }, extractionError)
        try tool("/usr/bin/tar", ["-xzf", archive.path, "--no-same-owner", "-C", scratch.path], extractionError)
        guard let entries = fm.enumerator(at: prepared, includingPropertiesForKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey]) else {
            throw UpdateProblem(extractionError)
        }
        for case let path as URL in entries {
            let keys = try path.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey])
            try require(keys.isSymbolicLink != true && (keys.isRegularFile == true || keys.isDirectory == true), extractionError)
        }
        progress(0.50, "Embedding and signing Prism for Safari…")
        try embed(prepared, version: plan.latest)
        progress(0.65, "Checking the app and extension…")
        try validate(prepared, version: plan.latest)
        try stillCurrent(plan)
        progress(0.75, "Saving a backup of Prism \(plan.current)…")
        let saved = try backup(plan.current)
        progress(0.85, "Waiting for Prism to quit…")
        let wasRunning = try quitPrism()
        do {
            try stillCurrent(plan)
            try require(NSRunningApplication.runningApplications(withBundleIdentifier: identifier).isEmpty,
                        "Prism reopened during the update. Quit it and try again.")
            progress(0.91, "Replacing Prism and checking the installation…")
            try exchange(with: prepared)
            do {
                try validate(target, version: plan.latest)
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
