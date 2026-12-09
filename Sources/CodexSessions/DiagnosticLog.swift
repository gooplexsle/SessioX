import CryptoKit
import Darwin
import Foundation

final class DiagnosticLog: @unchecked Sendable {
    static let shared = DiagnosticLog(
        directoryURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Logs/SessioX", isDirectory: true))

    let directoryURL: URL

    private struct Entry: Encodable {
        let timestamp: Date
        let runID: String
        let event: String
        let fields: [String: String]
    }

    private let queue = DispatchQueue(label: "local.codexsessions.startup-diagnostics", qos: .utility)
    private let runID = UUID().uuidString
    private let projectSalt = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    private let maximumFileBytes: Int
    private let currentURL: URL
    private let previousURL: URL
    private var currentByteCount = 0
    private var hasReachedLimit = false
    private var storageError: Error?

    init(directoryURL: URL, maximumFileBytes: Int = 512 * 1024) {
        self.directoryURL = directoryURL.standardizedFileURL
        self.maximumFileBytes = max(0, maximumFileBytes)
        currentURL = self.directoryURL.appendingPathComponent("startup.jsonl")
        previousURL = self.directoryURL.appendingPathComponent("startup.previous.jsonl")
        queue.async {
            do {
                try self.prepareStorage()
            } catch {
                self.storageError = error
            }
        }
    }

    func record(_ event: String, fields: [String: String] = [:]) {
        queue.async {
            guard self.storageError == nil, !self.hasReachedLimit else { return }
            do {
                let entry = try self.encodedLine(event, fields: fields)
                guard entry.count <= self.maximumFileBytes - self.currentByteCount else {
                    self.hasReachedLimit = true
                    let marker = try self.encodedLine(
                        "diagnostic.truncated", fields: ["maximumFileBytes": String(self.maximumFileBytes)])
                    if marker.count <= self.maximumFileBytes - self.currentByteCount {
                        try self.append(marker)
                    }
                    return
                }
                try self.append(entry)
            } catch {
                self.storageError = error
            }
        }
    }

    func projectToken(for path: String) -> String {
        SHA256.hash(data: projectSalt + Data(path.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    func exportSnapshot(to destination: URL) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                do {
                    if let error = self.storageError { throw error }
                    guard destination.isFileURL else { throw CocoaError(.fileWriteUnsupportedScheme) }
                    let target = destination.standardizedFileURL
                    guard target != self.currentURL, target != self.previousURL else {
                        throw CocoaError(.fileWriteInvalidFileName)
                    }
                    var snapshot = Data()
                    if FileManager.default.fileExists(atPath: self.previousURL.path) {
                        snapshot.append(try self.boundedContents(at: self.previousURL))
                    }
                    snapshot.append(try self.boundedContents(at: self.currentURL))
                    try self.replacePrivateFile(at: target, with: snapshot)
                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func prepareStorage() throws {
        let manager = FileManager.default
        try manager.createDirectory(
            at: directoryURL, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directoryURL.path)
        if manager.fileExists(atPath: currentURL.path) {
            try replacePrivateFile(at: previousURL, with: boundedContents(at: currentURL))
        } else if manager.fileExists(atPath: previousURL.path) {
            try replacePrivateFile(at: previousURL, with: boundedContents(at: previousURL))
        }
        try replacePrivateFile(at: currentURL, with: Data())
    }

    private func encodedLine(_ event: String, fields: [String: String]) throws -> Data {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        var line = try encoder.encode(Entry(timestamp: Date(), runID: runID, event: event, fields: fields))
        line.append(0x0A)
        return line
    }

    private func append(_ data: Data) throws {
        let handle = try FileHandle(forWritingTo: currentURL)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: data)
        currentByteCount += data.count
    }

    private func boundedContents(at source: URL) throws -> Data {
        guard maximumFileBytes > 0 else { return Data() }
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        let prefix = try handle.read(upToCount: maximumFileBytes) ?? Data()
        guard let lastNewline = prefix.lastIndex(of: 0x0A) else { return Data() }
        return Data(prefix[...lastNewline])
    }

    private func replacePrivateFile(at destination: URL, with data: Data) throws {
        let temporary = destination.deletingLastPathComponent().appendingPathComponent(
            ".startup-\(UUID().uuidString).tmp")
        let manager = FileManager.default
        guard manager.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        defer { try? manager.removeItem(at: temporary) }
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temporary.path)
        let result = temporary.path.withCString { source in
            destination.path.withCString { target in Darwin.rename(source, target) }
        }
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    }
}
