import AppKit
import Foundation

typealias Object = [String: Any]

// The English text is the key; other languages are in *.lproj/Localizable.strings.
func tr(_ text: String) -> String { NSLocalizedString(text, comment: "") }

struct ResultMessage {
    let ok: Bool
    let message: String
    var extra: Object = [:]
    var dictionary: Object { extra.merging(["ok": ok, "message": message]) { _, own in own } }
    static func success(_ text: String) -> Self { Self(ok: true, message: text) }
    static func failure(_ text: String) -> Self { Self(ok: false, message: text) }
}

enum BridgeError: Error {
    case missing, unavailable, invalidReply, timeout, disabled
}

struct PrismHost {
    // Resolve the signed host relative to this specific extension, including when
    // the user moves Prism or has a second build in another Applications folder.
    static func containingApp(of bundle: URL) -> URL {
        // Prism.app/Contents/PlugIns/PrismSafari.appex
        bundle.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    static let app = containingApp(of: Bundle.main.bundleURL)
    static let helper = app.appendingPathComponent("Contents/MacOS/prism-native-host")
    static let installed = Bundle(url: app)?.bundleIdentifier == "dev.prism.manager"
        && FileManager.default.isExecutableFile(atPath: helper.path)

    // Sandbox HOME is the extension container. The helper needs its standard per-user
    // data directory. The only extra file grant is for the connection file.
    static let dataDirectory: String? = {
        guard let home = getpwuid(getuid())?.pointee.pw_dir else { return nil }
        return String(cString: home) + "/Library/Application Support/Prism"
    }()

    static func frame(_ packet: Object) throws -> Data {
        let body = try JSONSerialization.data(withJSONObject: packet)
        guard body.count < 1_048_576 else { throw BridgeError.invalidReply }
        var length = UInt32(body.count)
        var packet = Data(bytes: &length, count: 4)
        packet.append(body)
        return packet
    }

    static func decode(_ bytes: Data, id: String) throws -> Object {
        guard bytes.count > 4, bytes.count < 1_048_580 else { throw BridgeError.invalidReply }
        var size: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &size) { bytes.copyBytes(to: $0, count: 4) }
        guard Int(size) == bytes.count - 4,
              let result = try JSONSerialization.jsonObject(with: bytes.dropFirst(4)) as? Object,
              result["id"] as? String == id, result["ok"] is Bool else { throw BridgeError.invalidReply }
        return result
    }

    // The installed helper performs Prism's challenge/response and authenticated
    // loopback request. No token, raw response or command line ever reaches JavaScript.
    static func exchange(_ message: Object) throws -> Object {
        let id = UUID().uuidString
        var packet = message
        packet["id"] = id
        packet["noLaunch"] = true // Launch the GUI normally via Launch Services, outside this sandbox.
        let result = try run([], input: try frame(packet))
        guard result.status == 0 else { throw BridgeError.unavailable }
        return try decode(result.output, id: id)
    }

    // Prism's own command line (`list`, `pause`...). Callers check first that Prism is open:
    // these commands would otherwise start it from inside this sandbox.
    static func command(_ arguments: [String]) throws -> Object {
        let result = try run(arguments + ["--json"], input: Data())
        guard result.status == 0 else {
            throw result.errors.contains("MCP & CLI") ? BridgeError.disabled : BridgeError.unavailable
        }
        guard let reply = try JSONSerialization.jsonObject(with: result.output) as? Object else {
            throw BridgeError.invalidReply
        }
        return reply
    }

    private static func run(_ arguments: [String], input bytes: Data) throws
        -> (status: Int32, output: Data, errors: String) {
        guard installed, let directory = dataDirectory else { throw BridgeError.missing }
        let process = Process()
        process.executableURL = helper
        process.arguments = arguments
        process.environment = ["PRISM_DATA_DIR": directory, "PATH": "/usr/bin:/bin"]
        let input = Pipe(), output = Pipe(), errors = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = arguments.isEmpty ? FileHandle.nullDevice : errors
        try process.run()
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 23, execute: timeout)
        defer {
            timeout.cancel()
            try? input.fileHandleForWriting.close()
            try? output.fileHandleForReading.close()
        }
        try input.fileHandleForWriting.write(contentsOf: bytes)
        try input.fileHandleForWriting.close()
        var answer = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            if answer.count + chunk.count >= 1_048_580 {
                if process.isRunning { process.terminate() }
                throw BridgeError.invalidReply
            }
            answer.append(chunk)
        }
        process.waitUntilExit()
        // A command writes one short line of errors at most, so it fits in the pipe.
        let complaint = arguments.isEmpty ? Data() : errors.fileHandleForReading.availableData
        return (process.terminationStatus, answer, String(decoding: complaint, as: UTF8.self))
    }

    static func launch() throws {
        guard installed else { throw BridgeError.missing }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        config.hides = true
        config.addsToRecentItems = false
        config.allowsRunningApplicationSubstitution = false
        NSWorkspace.shared.openApplication(at: app, configuration: config, completionHandler: nil)
    }

    // Shows a finished file in the Finder, or opens it with its usual app.
    static func show(_ file: URL, _ open: Bool) -> Bool {
        guard FileManager.default.fileExists(atPath: file.path) else { return false }
        if open { return NSWorkspace.shared.open(file) }
        NSWorkspace.shared.activateFileViewerSelecting([file])
        return true
    }
}

struct SafariBridge {
    var request: (Object) throws -> Object = PrismHost.exchange
    var command: ([String]) throws -> Object = PrismHost.command
    var launch: () throws -> Void = PrismHost.launch
    var show: (URL, Bool) -> Bool = PrismHost.show
    var now: () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }

    static func webURL(_ input: Any?) -> URL? {
        guard let raw = (input as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              raw.utf8.count <= 32768, !raw.contains("\\"),
              raw.rangeOfCharacter(from: .controlCharacters) == nil,
              var parts = URLComponents(string: raw),
              let scheme = parts.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              !host.contains("%"), !host.contains(" "),
              (1...65535).contains(parts.port ?? 80) else { return nil }
        parts.fragment = nil
        return parts.url
    }

    // Match Prism's case-insensitive * and ? patterns without treating input as a regex.
    static func glob(_ address: String, _ pattern: String) -> Bool {
        let allowed = pattern.lowercased().replacingOccurrences(of: "[", with: "\\[")
        return fnmatch(allowed, address.lowercased(), 0) == 0
    }
    static func excluded(_ url: URL, by entries: [String]) -> Bool {
        let host = url.host?.lowercased() ?? ""
        return entries.contains { entry in
            var p = entry.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if p.isEmpty { return false }
            if p.contains("/") {
                if !p.contains("://") { p = "*://" + p }
                return glob(url.absoluteString, p.hasSuffix("*") ? p : p + "*")
            }
            if p.hasPrefix("*.") { p = String(p.dropFirst(2)) }
            return p.contains("*") || p.contains("?") ? glob(host, p)
                : (host == p || host.hasSuffix("." + p))
        }
    }

    static func permitsCapture(_ settings: Object, target: URL, page: URL) -> Bool {
        guard settings["captureEnabled"] as? Bool == true,
              !(settings["holdToCapture"] as? Bool == true && settings["bypassKey"] as? String != "none"),
              let exclusions = settings["excludedSites"] as? [String],
              !excluded(target, by: exclusions), !excluded(page, by: exclusions) else { return false }
        let ext = target.pathExtension
        if ext.isEmpty { return true } // explicit HTML download link without a suffix
        guard let patterns = settings["extensions"] as? [String] else { return false }
        return patterns.contains { glob(ext, $0) }
    }

    // What the popup needs of a download. Its address and folder stay out of the browser.
    static let fields = ["id", "fileName", "status", "percent", "downloaded", "size", "speed", "etaSeconds", "error",
                         "finishedAt"]
    static func summary(_ download: Object) -> Object {
        download.filter { fields.contains($0.key) && !($0.value is NSNull) }
    }

    // The list and its buttons. Files are found by id, never by a path from the browser.
    func manage(_ action: String, _ id: Any?) throws -> ResultMessage {
        let pong = try request(["type": "ping"])
        guard pong["ok"] as? Bool == true else {
            guard (pong["error"] as? Object)?["code"] as? String == "app_not_running" else { throw BridgeError.unavailable }
            return ResultMessage(ok: false, message: tr("Prism is closed."), extra: ["state": "closed"])
        }
        if action == "list" {
            guard let found = try command(["list", "--limit", "20"])["downloads"] as? [Object] else { throw BridgeError.invalidReply }
            return ResultMessage(ok: true, message: "", extra: ["downloads": found.map(Self.summary)])
        }
        guard let id = id as? String, id.range(of: "^[A-Za-z0-9][A-Za-z0-9-]{0,63}$", options: .regularExpression) != nil
        else { return .failure(tr("That download is no longer in the list.")) }
        if ["pause", "resume", "remove"].contains(action) {
            _ = try command([action, id])
            return .success("")
        }
        guard let download = try command(["get", id])["download"] as? Object,
              download["status"] as? String == "completed", let path = download["path"] as? String
        else { return .failure(tr("The download hasn’t finished yet.")) }
        return show(URL(fileURLWithPath: path), action == "openFile")
            ? .success("") : .failure(tr("Couldn’t open the file. It may have been moved or deleted."))
    }

    // This method blocks on pipes. The extension and app always invoke it off the UI thread.
    func handle(_ incoming: Object) -> ResultMessage {
        do {
            if incoming["action"] as? String == "status" {
                let pong = try request(["type": "ping"])
                guard pong["ok"] as? Bool == true else { return .failure(tr("Open Prism to connect.")) }
                let version = (pong["app"] as? Object)?["version"] as? String ?? ""
                return .success(String(format: tr("Prism %@ connected"), version))
            }
            if incoming["action"] as? String == "launch" {
                try launch()
                return .success("")
            }
            if let action = incoming["action"] as? String,
               ["list", "pause", "resume", "remove", "reveal", "openFile"].contains(action) {
                return try manage(action, incoming["id"])
            }
            guard incoming["action"] as? String == "download",
                  let source = incoming["source"] as? String,
                  ["popup", "contextMenu", "capture"].contains(source),
                  let url = Self.webURL(incoming["url"]) else {
                return .failure(tr("Choose a direct HTTP or HTTPS link without a username or password."))
            }
            let capture = source == "capture"
            let page = Self.webURL(incoming["pageUrl"])
            if capture && (!(incoming["deadline"] is NSNumber) ||
                incoming["incognito"] as? Bool != false || page == nil) {
                return .failure(tr("This link stays in Safari."))
            }
            let deadline = min(now() + 20000, (incoming["deadline"] as? NSNumber)?.int64Value ?? (now() + 20000))
            guard deadline > now() else { throw BridgeError.timeout }
            let check: Object = capture ? ["type": "hello", "browser": "safari", "protocol": 1] : ["type": "ping"]
            var response = try request(check)
            if (response["error"] as? Object)?["code"] as? String == "app_not_running" {
                try launch()
                for _ in 0..<32 {
                    if now() + 350 >= deadline { throw BridgeError.timeout }
                    Thread.sleep(forTimeInterval: 0.25)
                    response = try request(check)
                    if response["ok"] as? Bool == true { break }
                }
            }
            guard response["ok"] as? Bool == true else { throw BridgeError.unavailable }
            if capture {
                guard let page,
                      let settings = response["settings"] as? Object,
                      Self.permitsCapture(settings, target: url, page: page)
                else { return .failure(tr("This link stays in Safari.")) }
            }
            guard now() + 200 < deadline else { throw BridgeError.timeout }
            // Rebuild the request from an allowlist. No arbitrary commands, cookies,
            // credentials, page address, headers or destination filenames pass through.
            let payload: Object = [
                "type": "download", "url": url.absoluteString, "source": source,
                "method": "GET", "incognito": incoming["incognito"] as? Bool ?? false,
                "deadline": deadline
            ]
            let reply = try request(payload)
            if reply["ok"] as? Bool == true && reply["accepted"] as? Bool == true {
                return .success(tr("Sent to Prism"))
            }
            return .failure(tr("Prism declined this link. Use the one of the download button, or download it in Safari."))
        } catch BridgeError.missing {
            return .failure(tr("The Prism helper is missing. Reinstall Prism with Safari support."))
        } catch BridgeError.disabled {
            return ResultMessage(ok: false, message: tr("In Prism, open Settings, MCP & CLI, and turn on \"Let AI agents and scripts use Prism\"."), extra: ["state": "disabled"])
        } catch BridgeError.timeout {
            return .failure(tr("The request expired. Try again."))
        } catch {
            return .failure(tr("Couldn’t reach Prism. Open Prism and try again."))
        }
    }
}
