import CryptoKit
import Darwin
import Foundation

/// Only immutable XFinder release assets can share a partial download.
struct UpdateArchive: Sendable {
    let url: URL
    let tag: String
    let length: Int
    let identity: String

    init?(url: URL, build: String, length: UInt64, signature: String) {
        let tag = url.deletingLastPathComponent().lastPathComponent
        guard let match = tag.wholeMatch(of: /(?:v|qa-upgrade-)([0-9]+\.[0-9]+\.[0-9]+)(?:-[a-f0-9]{12})?/),
            tag == "v\(match.1)" || tag == "qa-upgrade-\(match.1)-\(tag.suffix(12))",
            url.absoluteString == "\(UpdateTransport.releases)/download/\(tag)/XFinder-\(match.1)-macOS-arm64.zip",
            Int(build).map({ $0 > 0 }) == true, (1...536_870_912).contains(length),
            Data(base64Encoded: signature)?.count == 64
        else { return nil }
        self.url = url
        self.length = Int(length)
        self.tag = tag
        identity = "\(url.absoluteString)\n\(build)\n\(length)\n\(signature)"
    }
}

enum UpdateTransferError: Error {
    case invalidResponse, invalidRange, untrustedRedirect, oversized, busy, disconnected
}

struct UpdateTransport: Sendable {
    static let releases = "https://github.com/tangsanxiao/XFinder/releases"
    static let feed = URL(string: releases + "/latest/download/appcast.xml")!
    static let api = "https://api.github.com/repos/tangsanxiao/XFinder/releases"

    typealias Fetch = @Sendable (URLRequest, Int, @escaping @Sendable (Data) throws -> Void) async throws -> Void
    var fetch: Fetch = { request, length, receive in
        guard UpdateRequest.trusted(request.url) else { throw UpdateTransferError.untrustedRedirect }
        try await UpdateRequest(length: length, receive: receive).run(request)
    }
    var delay: @Sendable (Int) async throws -> Void = { seconds in
        try await Task.sleep(for: .seconds(seconds))
    }
    var onRetry: @Sendable (Int) async -> Void = { _ in }

    private struct Release: Decodable {
        struct Asset: Decodable {
            let id: Int
            let name: String
            let size: Int
        }
        let tagName: String
        let assets: [Asset]
    }

    private func small(_ request: URLRequest) async throws -> Data {
        let buffer = UpdateBuffer()
        try await fetch(request, 0) { try buffer.append($0) }
        return buffer.data
    }

    private func fallback(tag: String?, file: String, length: Int? = nil) async throws -> URLRequest {
        let endpoint = tag.map { "tags/\($0)" } ?? "latest"
        let metadata = try await small(URLRequest(url: URL(string: "\(Self.api)/\(endpoint)")!))
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let release = try decoder.decode(Release.self, from: metadata)
        guard tag == nil || release.tagName == tag,
            let asset = release.assets.first(where: { $0.name == file }),
            asset.id > 0, length == nil || asset.size == length
        else { throw UpdateTransferError.invalidResponse }
        var request = URLRequest(url: URL(string: "\(Self.api)/assets/\(asset.id)")!)
        request.setValue("application/octet-stream", forHTTPHeaderField: "Accept")
        return request
    }

    func manifest() async throws -> Data {
        for attempt in 0...2 {
            try Task.checkCancellation()
            do {
                let request =
                    attempt == 1
                    ? try await fallback(tag: nil, file: "appcast.xml")
                    : URLRequest(url: Self.feed)
                let data = try await small(request)
                guard let text = String(data: data, encoding: .utf8),
                    !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY"),
                    let xml = try? XMLDocument(xmlString: text, options: .nodeLoadExternalEntitiesNever),
                    let items = try? xml.nodes(forXPath: "/rss/channel/item/enclosure") as? [XMLElement],
                    !items.isEmpty,
                    items.allSatisfy({ item in
                        guard let path = item.attribute(forName: "url")?.stringValue, let url = URL(string: path),
                            let length = UInt64(item.attribute(forName: "length")?.stringValue ?? ""),
                            let signature = item.attribute(forName: "sparkle:edSignature")?.stringValue,
                            let build = (item.parent as? XMLElement)?.elements(forName: "sparkle:version").first?
                                .stringValue
                        else { return false }
                        return UpdateArchive(url: url, build: build, length: length, signature: signature) != nil
                    })
                else { throw UpdateTransferError.invalidResponse }
                return data
            } catch {
                try Task.checkCancellation()
                guard attempt < 2, Self.retryable(error) else { throw error }
                try await delay(1 << attempt)
            }
        }
        throw UpdateTransferError.invalidResponse
    }

    /// Sparkle consumes one continuous response; upstream requests resume at the last persisted byte.
    func download(
        _ archive: UpdateArchive, directory: URL, send: @escaping @Sendable (Data) throws -> Void
    ) async throws {
        try Task.checkCancellation()
        let partial = try PartialUpdate(directory: directory, archive: archive)
        defer { partial.close() }
        try partial.replay(send)
        for attempt in 0...5 {
            try Task.checkCancellation()
            do {
                var request =
                    attempt.isMultiple(of: 2)
                    ? URLRequest(url: archive.url)
                    : try await fallback(tag: archive.tag, file: archive.url.lastPathComponent, length: archive.length)
                if partial.offset > 0 {
                    request.setValue("bytes=\(partial.offset)-", forHTTPHeaderField: "Range")
                }
                request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
                try await fetch(request, archive.length) { bytes in
                    try partial.append(bytes)
                    try send(bytes)
                }
                guard partial.offset == archive.length else { throw URLError(.networkConnectionLost) }
                return
            } catch {
                try Task.checkCancellation()
                if partial.offset == archive.length { throw error }
                guard attempt < 5, Self.retryable(error) else { throw error }
                await onRetry(attempt + 1)
                try await delay(min(8, 1 << attempt))
            }
        }
    }

    static func retryable(_ error: Error) -> Bool {
        if let failure = error as? UpdateTransferError {
            return failure == .invalidResponse || failure == .invalidRange
        }
        if error is DecodingError { return true }
        guard let error = error as? URLError else { return false }
        return [
            .timedOut, .networkConnectionLost, .notConnectedToInternet, .cannotConnectToHost,
            .cannotFindHost, .dnsLookupFailed, .badServerResponse, .secureConnectionFailed,
            .cannotParseResponse, .resourceUnavailable,
        ].contains(error.code)
    }
}

/// A single request's delegate writes serially, and the consumer reads only after completion.
private final class UpdateBuffer: @unchecked Sendable {
    private(set) var data = Data()
    func append(_ bytes: Data) throws {
        guard data.count + bytes.count <= 1_048_576 else { throw UpdateTransferError.oversized }
        data.append(bytes)
    }
}

/// One bounded slot shared across launches. Hold the lock until the last callback has returned.
private final class PartialUpdate: @unchecked Sendable {
    private let handle: FileHandle
    private let length: Int
    private(set) var offset = 0

    init(directory: URL, archive: UpdateArchive) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let path = directory.appendingPathComponent("archive.part")
        let fd = open(path.path, O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK | O_EXLOCK, 0o600)
        guard fd >= 0 else { throw UpdateTransferError.busy }
        handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        length = archive.length
        let stamp = directory.appendingPathComponent("archive.id")
        let key = Data(SHA256.hash(data: Data(archive.identity.utf8)))
        let size = try handle.seekToEnd()
        let previous = try? FileHandle(forReadingFrom: stamp)
        defer { try? previous?.close() }
        if size >= length || (try? previous?.read(upToCount: key.count + 1)) != key {
            try handle.truncate(atOffset: 0)
            try key.write(to: stamp, options: .atomic)
        }
        try handle.seek(toOffset: 0)
    }

    func replay(_ send: (Data) throws -> Void) throws {
        while let bytes = try handle.read(upToCount: 256 * 1024), !bytes.isEmpty {
            try Task.checkCancellation()
            try send(bytes)
            offset += bytes.count
        }
    }

    func append(_ bytes: Data) throws {
        guard bytes.count <= length - offset else { throw UpdateTransferError.oversized }
        try handle.write(contentsOf: bytes)
        offset += bytes.count
    }

    func close() {
        // Complete responses (including any subsequently rejected by Sparkle) are never replayed.
        if offset == length { try? handle.truncate(atOffset: 0) }
        try? handle.close()
    }
}
