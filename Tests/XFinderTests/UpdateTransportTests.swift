import Foundation
import Testing

@testable import XFinder

private let zipName = "XFinder-0.8.5-macOS-arm64.zip"
private let zipURL = URL(string: "\(UpdateTransport.releases)/download/v0.8.5/\(zipName)")!
private let signature = Data(repeating: 1, count: 64).base64EncodedString()
private let fixture = UpdateArchive(url: zipURL, build: "1010", length: 8, signature: signature)!

private func withSlot(_ test: (URL) async throws -> Void) async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    try await test(url)
}

@Test func updateRangeAndRedirectValidation() throws {
    func check(_ code: Int, _ header: String, _ size: Int) throws {
        let response = try #require(
            HTTPURLResponse(
                url: zipURL, statusCode: code, httpVersion: nil,
                headerFields: ["Content-Range": header, "Content-Length": String(size)]))
        try UpdateRequest.validate(response, range: "bytes=3-", length: 8)
    }
    try check(206, "bytes 3-7/8", 5)
    for value in [
        (200, "", 8), (206, "bytes 0-7/8", 8), (206, "bytes 3-7/9", 5),
        (206, "bytes 3-7/8", 6), (416, "bytes */8", 0), (503, "", 0),
    ] {
        #expect(throws: UpdateTransferError.self) { try check(value.0, value.1, value.2) }
    }
    #expect(UpdateRequest.trusted(URL(string: "https://release-assets.githubusercontent.com/file")))
    for input in [
        "http://github.com/", "https://github.com.invalid/", "https://github.com:123/",
        "https://user@github.com/", "https://127.0.0.1/",
    ] {
        #expect(!UpdateRequest.trusted(URL(string: input)))
    }
    #expect(UpdateArchive(url: zipURL, build: "0", length: 8, signature: signature) == nil)
    #expect(UpdateArchive(url: zipURL, build: "1010", length: .max, signature: signature) == nil)
    #expect(
        UpdateArchive(url: zipURL.appendingPathExtension("txt"), build: "1010", length: 8, signature: signature) == nil)
}

@Test func updateInterruptedStreamUsesOfficialAPIAndOneContinuousResponse() async throws {
    try await withSlot { directory in
        // Cut a real HTTP response short after three bytes, leaving the downstream connection open.
        let origin = try #require(UpdateRelay(filename: zipName))
        let faulty = UpdateTransport(fetch: { _, _, receive in
            try receive(Data("abc".utf8))
            try await Task.sleep(for: .milliseconds(50))
            throw UpdateTransferError.disconnected
        })
        async let broken: Void = {
            await #expect(throws: UpdateTransferError.disconnected) {
                try await origin.serve(
                    transport: faulty, archive: fixture, directory: directory.appendingPathComponent("origin"))
            }
        }()
        let transport = UpdateTransport(
            fetch: { request, length, receive in
                if request.url == zipURL {
                    #expect(request.value(forHTTPHeaderField: "Range") == nil)
                    try await UpdateRequest(length: length, receive: receive).run(URLRequest(url: origin.url))
                    return
                }
                if length == 0 {
                    #expect(request.url?.absoluteString == "\(UpdateTransport.api)/tags/v0.8.5")
                    try receive(
                        Data(
                            #"{"tag_name":"v0.8.5","assets":[{"id":42,"name":"XFinder-0.8.5-macOS-arm64.zip","size":8}]}"#
                                .utf8))
                    return
                }
                #expect(request.url?.absoluteString == "\(UpdateTransport.api)/assets/42")
                #expect(request.value(forHTTPHeaderField: "Range") == "bytes=3-")
                #expect(request.value(forHTTPHeaderField: "Accept") == "application/octet-stream")
                try receive(Data("defgh".utf8))
            }, delay: { seconds in #expect(seconds == 1) })
        let relay = try #require(UpdateRelay(filename: zipName))
        async let server: Void = relay.serve(transport: transport, archive: fixture, directory: directory)
        let (file, response) = try await URLSession.shared.download(from: relay.url)
        try await server
        await broken
        #expect(response.expectedContentLength == 8)
        #expect(try Data(contentsOf: file) == Data("abcdefgh".utf8))
        #expect(try Data(contentsOf: directory.appendingPathComponent("archive.part")).isEmpty)
    }
}

@Test func updateCancellationAndReopeningPreserveOnlyMatchingArchive() async throws {
    try await withSlot { directory in
        let partial = directory.appendingPathComponent("archive.part")
        let interrupted = UpdateTransport(fetch: { _, _, receive in
            try receive(Data("abc".utf8))
            try await Task.sleep(for: .seconds(30))
        })
        let running = Task { try await interrupted.download(fixture, directory: directory) { _ in } }
        defer { running.cancel() }
        for _ in 0..<100 {
            if (try? Data(contentsOf: partial).count) == 3 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        await #expect(throws: UpdateTransferError.busy) {
            try await interrupted.download(fixture, directory: directory) { _ in }
        }
        running.cancel()
        await #expect(throws: CancellationError.self) { try await running.value }
        #expect(try Data(contentsOf: partial) == Data("abc".utf8))
        let next = UpdateTransport(fetch: { request, _, receive in
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=3-")
            try receive(Data("def".utf8))
            throw CancellationError()
        })
        await #expect(throws: CancellationError.self) {
            try await next.download(fixture, directory: directory) { _ in }
        }
        #expect(try Data(contentsOf: partial) == Data("abcdef".utf8))
        let changed = try #require(UpdateArchive(url: zipURL, build: "1011", length: 8, signature: signature))
        let fresh = UpdateTransport(fetch: { request, _, receive in
            #expect(request.value(forHTTPHeaderField: "Range") == nil)
            try receive(Data("12345678".utf8))
        })
        try await fresh.download(changed, directory: directory) { data in #expect(data == Data("12345678".utf8)) }
    }
}

private actor Attempts {
    var waits: [Int] = []
    func record(_ seconds: Int) { waits.append(seconds) }
}

@Test func updateRetriesAreBoundedAndDoNotMaskPermanentFailure() async throws {
    try await withSlot { directory in
        let attempts = Attempts()
        let retries = Attempts()
        let offline = UpdateTransport(
            fetch: { _, _, _ in throw URLError(.notConnectedToInternet) },
            delay: { await attempts.record($0) }, onRetry: { await retries.record($0) })
        await #expect(throws: URLError.self) {
            try await offline.download(fixture, directory: directory) { _ in }
        }
        #expect(await attempts.waits == [1, 2, 4, 8, 8])
        #expect(await retries.waits == [1, 2, 3, 4, 5])
        let oversized = UpdateTransport(
            fetch: { _, _, receive in try receive(Data(repeating: 1, count: 9)) },
            delay: { _ in Issue.record("Should not retry a size violation") })
        await #expect(throws: UpdateTransferError.oversized) {
            try await oversized.download(fixture, directory: directory) { _ in }
        }
        #expect(!UpdateTransport.retryable(URLError(.serverCertificateUntrusted)))
    }
}

@Test func updateLargePrefixReplaysInBoundedChunksAndSignatureChangesInvalidateIt() async throws {
    try await withSlot { directory in
        let chunk = Data(repeating: 3, count: 256 * 1024)
        let size = UInt64(65 * chunk.count)
        let original = try #require(UpdateArchive(url: zipURL, build: "1010", length: size, signature: signature))
        let interrupted = UpdateTransport(fetch: { _, _, receive in
            for _ in 0..<64 { try receive(chunk) }
            throw CancellationError()
        })
        await #expect(throws: CancellationError.self) {
            try await interrupted.download(original, directory: directory) { _ in }
        }
        let resumed = UpdateTransport(fetch: { request, _, receive in
            #expect(request.value(forHTTPHeaderField: "Range") == "bytes=16777216-")
            throw CancellationError()
        })
        await #expect(throws: CancellationError.self) {
            try await resumed.download(original, directory: directory) { data in
                #expect(data.count <= 256 * 1024)
                #expect(data == chunk)
            }
        }
        let changed = try #require(
            UpdateArchive(
                url: zipURL, build: "1010", length: size,
                signature: Data(repeating: 2, count: 64).base64EncodedString()))
        let fresh = UpdateTransport(fetch: { request, _, _ in
            #expect(request.value(forHTTPHeaderField: "Range") == nil)
            throw CancellationError()
        })
        await #expect(throws: CancellationError.self) {
            try await fresh.download(changed, directory: directory) { _ in Issue.record("Replayed a different archive")
            }
        }
    }
}

@Test func updateFeedFallbackIsBoundedAndUsesLatestAsset() async throws {
    let valid = Data(
        """
        <rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
        <sparkle:version>1010</sparkle:version>
        <enclosure url="\(zipURL)" length="8" sparkle:edSignature="\(signature)"/>
        </item></channel></rss>
        """.utf8)
    let transport = UpdateTransport(
        fetch: { request, _, receive in
            switch request.url?.absoluteString {
            case UpdateTransport.feed.absoluteString: try receive(Data("<html>Gateway error</html>".utf8))
            case "\(UpdateTransport.api)/latest":
                try receive(Data(#"{"tag_name":"v0.8.5","assets":[{"id":45,"name":"appcast.xml","size":88}]}"#.utf8))
            case "\(UpdateTransport.api)/assets/45": try receive(valid)
            default: Issue.record("Unexpected update endpoint")
            }
        }, delay: { _ in })
    let relay = try #require(UpdateRelay(filename: "appcast.xml"))
    async let server: Void = relay.serve(transport: transport)
    let (body, _) = try await URLSession.shared.data(from: relay.url)
    try await server
    #expect(body == valid)
}
