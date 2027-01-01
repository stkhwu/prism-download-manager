import Foundation
import CryptoKit

struct UpdateProblem: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

func require(_ condition: Bool, _ failure: String) throws {
    if !condition { throw UpdateProblem(failure) }
}

// Fixed paths and argument vectors keep filenames, feed data and GUI input out of the shell.
@discardableResult
func tool(_ path: String, _ arguments: [String], _ failure: String) throws -> String {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: path)
    task.arguments = arguments
    task.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                        "HOME": NSHomeDirectory(), "TMPDIR": NSTemporaryDirectory(),
                        "LC_ALL": "C", "PYTHONNOUSERSITE": "1"]
    let pipe = Pipe()
    task.standardInput = FileHandle.nullDevice
    task.standardOutput = pipe
    task.standardError = pipe
    do { try task.run() } catch { throw UpdateProblem(failure) }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    guard task.terminationStatus == 0 else {
        throw UpdateProblem(failure)
    }
    return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
}

func isVersion(_ value: String) -> Bool {
    let fields = value.split(separator: ".", omittingEmptySubsequences: false)
    return fields.count == 3 && fields.allSatisfy {
        guard $0.count <= 8, let number = UInt32($0) else { return false }
        return String(number) == $0
    }
}

struct Release {
    private struct Metadata: Decodable {
        let version: String
        let platforms: [String: Asset]
    }
    let manifest: Data
    struct Asset: Decodable { let url: String; let signature: String }
    let version: String
    let asset: Asset
    static let feed = "https://github.com/FortoGraphy/prism-download-manager/releases/latest/download/latest.json"
    static let platform = "darwin-aarch64"
    private static let publisher = "RWTLdC2IfknuZo6gsdPKEpQbADh8BCOt67sPdN+Ck8Qvr2tr9YqDjfts"

    private static func download(_ address: String, to output: URL, maxBytes: Int) throws {
        try tool("/usr/bin/curl", ["-q", "--proto", "=https", "--proto-redir", "=https",
           "--location", "--max-redirs", "6", "--silent", "--show-error", "--fail",
           "--retry", "2", "--retry-delay", "1", "--retry-max-time", "40",
           "--connect-timeout", "10", "--max-time", "20",
           "--max-filesize", String(maxBytes), "--output", output.path, address],
           "Couldn’t download the update from GitHub. Check your connection and try again.")
    }

    static func fetch() throws -> Release {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try download(feed, to: file, maxBytes: 2_000_000)
        return try decode(Data(contentsOf: file))
    }

    static func decode(_ data: Data) throws -> Release {
        guard let metadata = try? JSONDecoder().decode(Metadata.self, from: data),
              isVersion(metadata.version), let asset = metadata.platforms[platform],
              allowedURLs(metadata.version).contains(asset.url) else {
            throw UpdateProblem("The Prism release format has changed or there’s no Apple silicon update. Installation stopped.")
        }
        let release = Release(manifest: data, version: metadata.version, asset: asset)
        try release.verifyVersion()
        return release
    }

    private static func allowedURLs(_ version: String) -> [String] {
        ["prism-updates", "prism-download-manager"].map {
            "https://github.com/FortoGraphy/\($0)/releases/download/v\(version)/Prism_\(version)_aarch64.app.tar.gz"
        }
    }

    // Check the publisher-signed version comment. The release attestation
    // separately binds the raw manifest to the tag and exact source commit.
    private func verifyVersion() throws {
        let invalid = UpdateProblem("Prism’s publisher signature or version didn’t match. Nothing was installed.")
        guard let block = Data(base64Encoded: asset.signature),
              let text = String(data: block, encoding: .utf8),
              let key = Data(base64Encoded: Self.publisher), key.count == 42 else { throw invalid }
        let lines = text.split(whereSeparator: { $0.isNewline }).map(String.init)
        let prefix = "trusted comment: "
        guard lines.count == 4, lines[0].hasPrefix("untrusted comment: "),
              let packet = Data(base64Encoded: lines[1]), packet.count == 74,
              packet.prefix(2) == Data("ED".utf8),
              packet[2..<10] == key[2..<10], lines[2].hasPrefix(prefix),
              let global = Data(base64Encoded: lines[3]), global.count == 64 else { throw invalid }
        let comment = String(lines[2].dropFirst(prefix.count))
        let fields = comment.split(separator: "\t").map(String.init)
        let signature = Data(packet.suffix(64))
        let verifier = try Curve25519.Signing.PublicKey(rawRepresentation: Data(key.suffix(32)))
        guard fields.count == 3, fields[0].hasPrefix("timestamp:"), fields[1] == "file:Prism.app.tar.gz",
              fields[2] == "version:\(version)",
              verifier.isValidSignature(global, for: signature + Data(comment.utf8)) else { throw invalid }
    }
}
