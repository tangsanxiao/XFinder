import Foundation
import Testing

@testable import XFinder

@Test func directoryWatcherFiresWhenContentsChange() async throws {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("XFinderWatch-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }

    let stream = DirectoryWatcher.changes(of: dir)

    // Make a change shortly after the stream is armed; bufferingNewest(1) keeps
    // the tick even if it lands before we start awaiting.
    let writer = Task.detached {
        try? await Task.sleep(for: .milliseconds(300))
        try? "hello".write(to: dir.appendingPathComponent("new.txt"), atomically: true, encoding: .utf8)
    }

    let received = await matchingPaths(stream, suffix: "new.txt", timeout: .seconds(10))
    writer.cancel()
    #expect(received.contains { $0.hasSuffix("new.txt") })
}

@Test func gitMetadataEventsDoNotRefreshListing() {
    let root = "/Users/me/Interview"
    #expect(
        DirectoryWatchFilter.shouldRefreshListing(["\(root)/.git/index.lock"], watchedPath: root) == false
    )
    #expect(DirectoryWatchFilter.shouldRefreshListing(["\(root)/.git"], watchedPath: root) == false)
    #expect(DirectoryWatchFilter.shouldRefreshListing(["\(root)/.github/workflows/ci.yml"], watchedPath: root))
    #expect(DirectoryWatchFilter.shouldRefreshListing(["\(root)/README.md"], watchedPath: root))
    #expect(
        DirectoryWatchFilter.shouldRefreshListing(
            ["\(root)/.git/index.lock", "\(root)/README.md"],
            watchedPath: root
        )
    )
    #expect(DirectoryWatchFilter.shouldRefreshListing([], watchedPath: root))
}

@Test func watcherTestWaitsPastUnrelatedBatches() async {
    let stream = AsyncStream<[String]> { continuation in
        continuation.yield(["/fixture"])
        continuation.yield(["/fixture/temporary-file"])
        continuation.yield(["/fixture/new.txt"])
        continuation.finish()
    }
    let received = await matchingPaths(stream, suffix: "new.txt", timeout: .seconds(1))
    #expect(received == ["/fixture/new.txt"])
}

/// FSEvents may report directory creation or atomic-write temp files before the target.
private func matchingPaths(_ stream: AsyncStream<[String]>, suffix: String, timeout: Duration) async -> [String] {
    await withTaskGroup(of: [String]?.self) { group in
        group.addTask {
            for await paths in stream {
                if paths.contains(where: { $0.hasSuffix(suffix) }) { return paths }
            }
            return nil
        }
        group.addTask {
            try? await Task.sleep(for: timeout)
            return nil
        }
        let result = await group.next() ?? nil
        group.cancelAll()
        return result ?? []
    }
}
