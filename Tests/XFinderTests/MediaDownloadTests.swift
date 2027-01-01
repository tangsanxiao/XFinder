import Foundation
import Testing

@testable import XFinder

@Test func mediaCLIArgumentsAreBoundedAndExplicit() throws {
    let link = "https://youtu.be/IsHZRagAdqQ?t=20"
    let command = try MediaCommand.parse([
        "download", link, link, "--quality", "1080p", "--dest", "/tmp", "--job", "daily-1", "--jsonl",
    ])
    #expect(command.standalone && command.selection.resolution == .fullHD && command.jsonLines)
    #expect(MediaDownloadBatch(command.input).duplicates == 1)
    for args in [
        ["download", link], ["download", link, "--dest", ""], ["enqueue", "file:///tmp", "--dest", "/tmp"],
        ["download", link, "--dest", "/tmp", "--type", "audio", "--quality", "1080"],
        ["download", link, "--dest", "/tmp", "--exec", "echo"],
        ["status", "--job", "../bad"], ["resume", "--dest", "/tmp"], ["probe", link, link],
        ["pause", link], ["enqueue", link, "--dest", "/tmp", "--dest", "/tmp"],
    ] {
        #expect(throws: MediaCommandError.self) { try MediaCommand.parse(args) }
    }
    let fixture = try DownloadFixture("exit 1")
    defer { fixture.clean() }
    let file = fixture.folder.appendingPathComponent("input.txt")
    try Data(repeating: 65, count: 65537).write(to: file)
    #expect(throws: MediaCommandError.invalidInput) {
        try MediaCommand.parse(["download", "--input", file.path, "--dest", "/tmp"])
    }
}

@MainActor
@Test func mediaCLIAppendsToLiveQueueOnlyOnceWithoutChangingOptionsOrLeakingLinks() async throws {
    let fixture = try DownloadFixture(
        #"""
        for link in "$@"; do :; done
        if [ ! -f ../started ]; then
            touch ../started
            echo 'XF_PROGRESS:10%|2MiB/s|00:04'
            while [ ! -f ../release ]; do sleep 0.05; done
        fi
        printf '%s' "$link" > media.mp4
        printf 'XF_FILE:"%s/media.mp4"\n' "$PWD"
        """#)
    defer { fixture.clean() }
    let support = fixture.folder.appendingPathComponent("support")
    let store = WorkspaceStore(supportDirectory: support)
    let controller = store.mediaDownloads
    defer { if controller.running { controller.cancel() } }
    func send(_ request: MediaCommand) async -> MediaReply {
        await controller.handle(request, store: store, using: fixture.tools)
    }
    let first = MediaCommand(
        action: .enqueue, input: "https://example.org/first?private=signed", path: fixture.folder.path)
    controller.link = "unsaved draft"
    #expect(await send(first).error == .unsavedInput)
    controller.link = ""
    #expect(await send(first).added == 1)
    try await waitForDownload { controller.canTogglePause }
    #expect(!store.lifecycleSafety.snapshot.isSafe)
    #expect(await send(MediaCommand(action: .pause)).paused == true)
    let second = MediaCommand(
        action: .enqueue, input: first.input + "\nhttps://example.org/second", path: fixture.folder.path)
    let reply = await send(second)
    #expect(reply.added == 1 && reply.duplicates == 1 && reply.total == 2 && reply.paused == true)
    #expect(await send(second).added == 0)
    var conflict = second
    conflict.selection.kind = .audio
    #expect(await send(conflict).error == .queueConflict)
    #expect(controller.selection.kind == .video)
    let json = try JSONEncoder().encode(reply)
    #expect(!String(decoding: json, as: UTF8.self).contains("signed"))
    try Data().write(to: fixture.folder.appendingPathComponent("release"))
    #expect(await send(MediaCommand(action: .resume)).paused == false)
    try await waitForDownload { !controller.running }
    #expect(store.lifecycleSafety.snapshot.isSafe)
    #expect(controller.completedCount == 2)
    #expect(controller.items.map(\.diagnosticID) == reply.items?.map(\.id))
    let disk = support.appendingPathComponent("XFinder/MediaDownloads/queue.json")
    let saved = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: disk)) as? [String: Any])
    #expect((saved["history"] as? [Any])?.count == 2)
}

@MainActor
@Test func mediaCLIOnlyRetriesFailuresAndReusesVerifiedOutput() async throws {
    let fixture = try DownloadFixture(
        #"""
        for link in "$@"; do :; done
        if [ "$link" = https://example.org/fail ] && [ ! -f "$0.retry" ]; then
            touch "$0.retry"
            echo 'ERROR: Unsupported URL'
            exit 1
        fi
        echo test > result.mp4
        printf 'XF_FILE:"%s/result.mp4"\n' "$PWD"
        """#)
    defer { fixture.clean() }
    let store = MediaCLI()
    let controller = MediaDownloadController(directory: fixture.folder)
    func send(_ request: MediaCommand) async -> MediaReply {
        await controller.handle(request, store: store, using: fixture.tools)
    }
    var command = MediaCommand(
        action: .download, input: "https://example.org/one\nhttps://example.org/fail", path: fixture.folder.path)
    #expect(await send(command).added == 2)
    await controller.worker?.value
    #expect(controller.summary.failed == 1)
    let first = controller.items.first?.result
    #expect(first != nil)
    #expect(await send(MediaCommand(action: .retry)).error == nil)
    await controller.worker?.value
    #expect(controller.completedCount == 2 && controller.items.first?.result == first)
    #expect(await send(command).items?.allSatisfy(\.reused) == true)
    await controller.worker?.value
    let folder = fixture.folder.appendingPathComponent("different")
    command.path = folder.path
    #expect(await send(command).error == .invalidDestination)
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    #expect(await send(command).added == 2)
    await controller.worker?.value
    #expect(
        controller.items.allSatisfy {
            !$0.reused && $0.result?.deletingLastPathComponent().path == folder.standardizedFileURL.path
        })
}

@MainActor
@Test func mediaCLISocketRoundTripsAndRefusesSecondOwner() async throws {
    let job = UUID().uuidString.lowercased()
    let connection = try MediaSocket(standalone: true, job: job) { request in
        MediaReply(event: request.action.rawValue, completed: 7)
    }
    defer { withExtendedLifetime(connection) {} }
    #expect(throws: MediaCommandError.busy) {
        try MediaSocket(standalone: true, job: job) { _ in MediaReply() }
    }
    let request = try MediaCommand.parse(["status", "--job", job])
    let reply = try await Task.detached { try MediaSocket.request(request) }.value
    #expect(reply.completed == 7 && reply.event == "status")
}

@Test func packagedMediaToolsPreferBundledSetAndRejectMissingComponents() throws {
    let fixture = try DownloadFixture("exit 0")
    defer { fixture.clean() }
    let root = fixture.folder.appendingPathComponent("Resources with spaces")
    let bin = root.appendingPathComponent("MediaTools")
    let fm = FileManager.default
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    let custom = fixture.tools.executable.path
    #expect(MediaTools.discover(customPath: custom, resources: root) == nil)
    for name in ["yt-dlp", "ffmpeg", "ffprobe", "node"] {
        try fm.copyItem(at: fixture.tools.executable, to: bin.appendingPathComponent(name))
    }
    let tools = try #require(MediaTools.discover(customPath: custom, resources: root))
    #expect(tools.bundled)
    #expect(tools.executable.path == bin.appendingPathComponent("yt-dlp").path)
    let arguments = tools.arguments(for: "https://example.org/v")
    #expect(arguments.contains(bin.path))
    #expect(arguments.contains("node:" + bin.appendingPathComponent("node").path))
    #expect(arguments.contains("bv*+ba/b/bv"))
    try fm.removeItem(at: bin.appendingPathComponent("ffprobe"))
    #expect(MediaTools.discover(customPath: custom, resources: root) == nil)
}

private struct DownloadFixture {
    let folder: URL
    let tools: MediaTools

    init(_ script: String) throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let binary = folder.appendingPathComponent("yt-dlp")
        try ("#!/bin/sh\nset -eu\n" + script + "\n").write(to: binary, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        tools = MediaTools(executable: binary, searchPath: "/bin:/usr/bin", hasFFmpeg: false, hasNode: false)
    }

    func clean() { try? FileManager.default.removeItem(at: folder) }
}

@Test func mediaDownloadArgumentsAndValidation() {
    for bad in [
        "", "file:///secret", "http://", "ftp://host", "--exec", "https://a\nhttps://b", "https://me:pass@host",
    ] {
        #expect(MediaDownload.validatedLink(bad) == nil)
    }
    let raw = "https://example.org/video?id=123&x=$(whoami)"
    #expect(MediaDownload.validatedLink("  \(raw)\n") == raw)
    for merge in [true, false] {
        let tools = MediaTools(
            executable: URL(fileURLWithPath: "/bin/false"), searchPath: "", hasFFmpeg: merge, hasNode: false)
        let args = tools.arguments(for: raw)
        #expect(Array(args.suffix(2)) == ["--", raw])
        #expect(args.contains("--ignore-config") && args.contains("--no-plugin-dirs") && args.contains("--no-playlist"))
        #expect(args.contains("--no-overwrites") && !args.contains("--exec"))
        #expect(args.contains("bv*+ba/b/bv") == merge)
    }
}

@Test func mediaBatchMergesYouTubeTimestampsWithoutReordering() {
    let video = "https://www.youtube.com/watch?v=IsHZRagAdqQ"
    let links = [592, 1065, 1308, 827].map { "\(video)&t=\($0)s" }
    let examples = MediaDownloadBatch(links.joined(separator: "\r\n"))
    #expect(examples.isValid)
    #expect(examples.links == [video])
    #expect(examples.duplicates == 3)
    let batch = MediaDownloadBatch(
        """
        [\(links[0])](\(video)\\&t=592s)
        https://www.bilibili.com/video/BV1?p=2
        https://youtu.be/IsHZRagAdqQ?t=1

        https://www.bilibili.com/video/BV1?p=1 https://youtube.com/shorts/IsHZRagAdqQ
        https://www.bilibili.com/video/BV1?p=2
        https://notyoutube.com/watch?v=IsHZRagAdqQ&t=3
        https://youtube.com/watch?v=isHZRagAdqQ#t=4
        """)
    #expect(batch.isValid)
    #expect(batch.duplicates == 3)
    #expect(
        batch.links == [
            video, "https://www.bilibili.com/video/BV1?p=2", "https://www.bilibili.com/video/BV1?p=1",
            "https://notyoutube.com/watch?v=IsHZRagAdqQ&t=3", "https://youtube.com/watch?v=isHZRagAdqQ",
        ])
}

@Test func mediaBatchRejectsInvalidOrExcessInputBeforeStarting() {
    let link = "https://example.org/v"
    let invalid = MediaDownloadBatch("\(link)\n\nfile:///secret\n\(link)")
    #expect(!invalid.isValid)
    #expect(invalid.issue == .invalidLine(3))
    #expect(MediaDownloadBatch("   \n").isValid == false)
    #expect(MediaDownloadBatch(String(repeating: "a", count: 65537)).issue == .tooLarge)
    #expect(MediaDownloadBatch(String(repeating: "\(link)\n", count: 100)).isValid)
    #expect(MediaDownloadBatch(String(repeating: "\(link)\n", count: 101)).issue == .tooMany)
}

@MainActor
@Test func mediaQueueRunsInOrderAndRetriesOnlyUnfinishedDownloads() async throws {
    let fixture = try DownloadFixture(
        #"""
        for link in "$@"; do :; done
        mkdir ../busy || exit 9
        trap 'rmdir ../busy' EXIT
        echo "$link" >> ../order
        if [ "$link" = https://example.org/b ] && [ ! -f ../retry ]; then
            touch ../retry
            echo 'ERROR: Unsupported URL'
            exit 1
        fi
        printf '%s' "$link" > clip.mp4
        printf 'XF_FILE:"%s/clip.mp4"\n' "$PWD"
        """#)
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let controller = store.mediaDownloads
    let video = "https://www.youtube.com/watch?v=IsHZRagAdqQ"
    let order = fixture.folder.appendingPathComponent("order")
    controller.prepare(in: fixture.folder)
    controller.link = "\(video)&t=592s\nhttps://example.org/b\n\(video)&t=1065s\nhttps://example.org/c"
    controller.start(store: store, using: fixture.tools)
    #expect(store.lifecycleSafety.snapshot.operations == 1)
    try await waitForDownload { !controller.running }
    let firstRun = "\(video)\nhttps://example.org/b\nhttps://example.org/c\n"
    #expect(try String(contentsOf: order, encoding: .utf8) == firstRun)
    #expect(controller.completedCount == 2)
    #expect(controller.items[1].failure == .unsupported)
    #expect(controller.summary.failed == 1 && controller.summary.processed == 3)
    #expect(controller.items[2].result?.lastPathComponent == "clip (2).mp4")
    controller.retry(0, store: store, using: fixture.tools)
    #expect(!controller.running)
    controller.retry(store: store, using: fixture.tools)
    #expect(!store.lifecycleSafety.snapshot.isSafe)
    try await waitForDownload { !controller.running }
    #expect(try String(contentsOf: order, encoding: .utf8) == firstRun + "https://example.org/b\n")
    #expect(controller.completedCount == 3)
    #expect(store.fileOperationRevision == 3)
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@MainActor
@Test func mediaQueueStopsAndAllowsIndividualRetry() async throws {
    let fixture = try DownloadFixture(
        #"""
        for link in "$@"; do :; done
        if [ "$link" = https://example.org/a ]; then
            echo 'XF_PROGRESS:20%|1MiB/s|00:03'
            exec sleep 10
        fi
        printf new > clip.mp4
        printf 'XF_FILE:"%s/clip.mp4"\n' "$PWD"
        """#)
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let controller = store.mediaDownloads
    controller.prepare(in: fixture.folder)
    controller.link = "https://example.org/a\nhttps://example.org/b"
    controller.start(store: store, using: fixture.tools)
    try await waitForDownload { controller.progress != nil }
    controller.cancel()
    #expect(!store.lifecycleSafety.snapshot.isSafe)
    try await waitForDownload { !controller.running }
    #expect(controller.items.allSatisfy { if case .cancelled = $0.state { true } else { false } })
    #expect(controller.summary.fraction == 0)
    #expect(store.fileOperationRevision == 0)
    controller.retry(1, store: store, using: fixture.tools)
    try await waitForDownload { !controller.running }
    #expect(controller.items[1].result != nil)
    #expect(store.fileOperationRevision == 1)
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@Test func mediaSelectionAppliesVideoLimitToAllFallbacks() {
    for resolution in MediaSelection.Resolution.allCases where resolution != .best {
        let cap = "[height<=\(resolution.rawValue)]"
        let choice = MediaSelection(resolution: resolution)
        #expect(choice.arguments(hasFFmpeg: true) == ["--format", "bv*\(cap)+ba/b\(cap)/bv\(cap)"])
        #expect(choice.arguments(hasFFmpeg: false) == ["--format", "b\(cap)/bv\(cap)"])
    }
}

@Test func mediaSelectionExtractsOnlyAudioRegardlessOfPreviousQuality() {
    let choice = MediaSelection(kind: .audio, resolution: .sd)
    #expect(choice.arguments(hasFFmpeg: true) == ["--format", "ba/b", "--extract-audio", "--audio-format", "best"])
    #expect(choice.arguments(hasFFmpeg: false) == ["--format", "ba"])
}

@Test func mediaDownloadParsesBoundedProgress() {
    let progress = MediaProgress(line: "XF_PROGRESS: 30.2%| 3MiB/s | 00:14")
    #expect(progress?.fraction == 0.302)
    #expect(progress?.speed == "3MiB/s")
    #expect(progress?.eta == "00:14")
    #expect(MediaProgress(line: "XF_PROGRESS:NA|Unknown|NA")?.fraction == nil)
    #expect(MediaProgress(line: "XF_PROGRESS:broken") == nil)
    #expect(MediaProgress(line: "ERROR: 100%") == nil)
    let exact = MediaProgress(line: "XF_PROGRESS:20%|1MiB/s|00:15|200|1000|999")
    #expect(exact?.downloadedBytes == 200 && exact?.totalBytes == 1000 && exact?.estimated == false)
    let estimate = MediaProgress(line: "XF_PROGRESS:NA|NA|NA|300|NA|1200")
    #expect(estimate?.fraction == 0.25 && estimate?.estimated == true)
    #expect(MediaProgress(line: "XF_PROGRESS:NA|NA|NA|150|NA|1350.50")?.totalBytes == 1350)
    #expect(MediaProgress(line: "XF_PROGRESS:NA|NA|NA|-5|0|NA")?.fraction == nil)
}

@Test func mediaQueueCatalogWarningsAndFragmentOptions() throws {
    let batch = MediaDownloadBatch(
        """
        https://music.apple.com/us/song/123
        https://www.jvrmusic.com/artist/gallery/detail/123?type=album
        https://music.apple.com/us/song/123
        https://notmusic.apple.com/song/123
        """)
    #expect(batch.advisoryIndices == [0, 1])
    #expect(batch.isValid && batch.duplicates == 1)
    let fixture = try DownloadFixture("exit 1")
    defer { fixture.clean() }
    #expect(MediaSelection().fragments.rawValue == 4)
    for value in MediaSelection.FragmentCount.allCases {
        let args = fixture.tools.arguments(for: batch.links[0], selection: MediaSelection(fragments: value))
        let index = try #require(args.firstIndex(of: "--concurrent-fragments"))
        #expect(args[index + 1] == String(value.rawValue))
    }
}

@MainActor
@Test func mediaQueuePauseResumeSkipAndIsolation() async throws {
    let script = #"""
        for link in "$@"; do :; done
        if [ "$link" = https://example.org/a ]; then
            echo running >> ../starts
            while [ ! -f ../finish ]; do
                echo x >> ../ticks
                echo 'XF_PROGRESS:10%|1MiB/s|00:03|100|1000|NA'
                sleep 0.05
            done
        fi
        printf new > clip.mp4
        printf 'XF_FILE:"%s/clip.mp4"\n' "$PWD"
        """#
    let first = try DownloadFixture(script)
    let other = try DownloadFixture(script)
    defer {
        first.clean()
        other.clean()
    }
    let store = WorkspaceStore(supportDirectory: first.folder.appendingPathComponent("support"))
    let a = store.mediaDownloads
    let b = MediaDownloadController()
    defer {
        a.cancel()
        b.cancel()
    }
    func ticks(_ fixture: DownloadFixture) -> Int {
        (try? Data(contentsOf: fixture.folder.appendingPathComponent("ticks")).count) ?? 0
    }
    a.prepare(in: first.folder)
    a.link = "https://example.org/a\nhttps://example.org/b"
    b.prepare(in: other.folder)
    b.link = "https://example.org/a"
    a.start(store: store, using: first.tools)
    b.start(store: store, using: other.tools)
    try await waitForDownload { a.canTogglePause && b.canTogglePause }
    a.togglePause(store: store)
    try await waitForDownload { a.paused }
    let frozen = ticks(first)
    let live = ticks(other)
    try await waitForDownload { ticks(other) >= live + 6 }
    #expect(ticks(first) == frozen)
    #expect(store.lifecycleSafety.snapshot.operations == 2)
    a.togglePause(store: store)
    try await waitForDownload { ticks(first) > frozen && a.canTogglePause }
    a.togglePause(store: store)
    try await waitForDownload { a.paused }
    a.skip()
    try await waitForDownload { !a.running }
    #expect(a.summary.skipped == 1 && a.summary.completed == 1 && a.summary.fraction == 1)
    #expect(a.items[1].result != nil)
    #expect(try String(contentsOf: first.folder.appendingPathComponent("starts"), encoding: .utf8) == "running\n")
    #expect(store.lifecycleSafety.snapshot.operations == 1)
    a.retry(store: store, using: first.tools)
    #expect(!a.running)
    try Data().write(to: first.folder.appendingPathComponent("finish"))
    a.retry(0, store: store, using: first.tools)
    try await waitForDownload { !a.running }
    #expect(a.completedCount == 2)
    b.togglePause(store: store)
    try await waitForDownload { b.paused }
    b.cancel()
    try await waitForDownload { !b.running }
    #expect(b.wasCancelled && !b.paused && store.lifecycleSafety.snapshot.isSafe)
}

@Test func mediaDownloadFiltersOnlyTemporaryWrites() {
    let stage = "/tmp/" + MediaDownload.stagingPrefix + UUID().uuidString
    let part = stage + "/clip.mp4.part"
    #expect(!DirectoryWatchFilter.shouldRefreshListing([part], watchedPath: "/tmp"))
    #expect(DirectoryWatchFilter.shouldRefreshListing([part, "/tmp/clip.mp4"], watchedPath: "/tmp"))
    #expect(DirectoryWatchFilter.shouldRefreshListing(["/tmp/.xfinder-download-example/f"], watchedPath: "/tmp"))
}

@Test func mediaDownloadRejectsUnexpectedOutputs() throws {
    let fixture = try DownloadFixture("exit 0")
    defer { fixture.clean() }
    let stage = fixture.folder.appendingPathComponent("stage")
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    let outside = fixture.folder.appendingPathComponent("out.mp4")
    try Data([1]).write(to: outside)
    let symlink = stage.appendingPathComponent("link.mp4")
    try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: outside)
    let script = stage.appendingPathComponent("clip.command")
    try Data([1]).write(to: script)
    for url in [outside, symlink, script] {
        #expect(throws: MediaDownloadError.invalidOutput) {
            try MediaDownload.publish(path: url.path, staging: stage, destination: fixture.folder)
        }
    }
}

@Test func mediaStorageErrorsAreDistinct() {
    #expect(MediaDownload.failure("ERROR: Permission denied: 403.mp4") == .permission)
    #expect(MediaDownload.failure("ERROR: No space left on device") == .diskFull)
    #expect(MediaDownload.failure("ERROR: Operation not supported") == .incompatibleVolume)
    #expect(MediaDownloadError.storage(EROFS) == .permission)
    #expect(MediaDownloadError.storage(EDQUOT) == .diskFull)
    #expect(MediaDownloadError.storage(EFBIG) == .incompatibleVolume)
    #expect(MediaDownloadError.storage(EIO) == .directory)
}

@Test func mediaExclusiveCopyPreservesExistingItemsAndCancelsSafely() throws {
    let fixture = try DownloadFixture("exit 0")
    defer { fixture.clean() }
    let fm = FileManager.default
    let stage = fixture.folder.appendingPathComponent("stage", isDirectory: true)
    try fm.createDirectory(at: stage, withIntermediateDirectories: false)
    let file = stage.appendingPathComponent("clip.mp4")
    let content = Data(repeating: 42, count: 2_100_000)
    try content.write(to: file)
    let old = fixture.folder.appendingPathComponent("clip.mp4")
    try Data([1]).write(to: old)
    let link = fixture.folder.appendingPathComponent("clip (2).mp4")
    try fm.createSymbolicLink(at: link, withDestinationURL: old)
    let next = fixture.folder.appendingPathComponent("clip (3).mp4")
    #expect(throws: CancellationError.self) {
        try MediaDownload.publish(
            path: file.path, staging: stage, destination: fixture.folder, renameExclusive: { _, _ in ENOTSUP },
            checkCancellation: {
                if let attrs = try? fm.attributesOfItem(atPath: next.path),
                    let size = attrs[.size] as? NSNumber, size.intValue > 0
                {
                    throw CancellationError()
                }
            })
    }
    #expect(!fm.fileExists(atPath: next.path))
    #expect(try Data(contentsOf: file) == content)
    let saved = try MediaDownload.publish(
        path: file.path, staging: stage, destination: fixture.folder, renameExclusive: { _, _ in EXDEV })
    #expect(saved == next)
    #expect(try Data(contentsOf: saved) == content)
    #expect(!fm.fileExists(atPath: file.path))
    #expect(try Data(contentsOf: old) == Data([1]))
    #expect(try fm.destinationOfSymbolicLink(atPath: link.path) == old.path)
}

@MainActor
@Test func mediaQueueKeepsRetainedFileWhileNextItemFinishes() async throws {
    let name = String(repeating: "a", count: 251) + ".mp4"
    let fixture = try DownloadFixture(
        """
        for link in "$@"; do :; done
        file=other.mp4
        if [ "$link" = https://example.org/a ]; then file=\(name); fi
        printf new > "$file"
        printf 'XF_FILE:"%s/%s"\\n' "$PWD" "$file"
        """)
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let controller = store.mediaDownloads
    try Data([1]).write(to: fixture.folder.appendingPathComponent(name))
    controller.prepare(in: fixture.folder)
    controller.link = "https://example.org/a\nhttps://example.org/b"
    controller.start(store: store, using: fixture.tools)
    try await waitForDownload { !controller.running }
    let retained = try #require(controller.items[0].pending)
    let completed = try #require(controller.items[1].result)
    let folder = fixture.folder.appendingPathComponent("retry", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    controller.prepare(in: folder, explicit: true)
    #expect(controller.destination == fixture.folder)
    controller.destination = folder
    controller.retry(store: store, using: nil)
    #expect(!store.lifecycleSafety.snapshot.isSafe)
    try await waitForDownload { !controller.running }
    #expect(controller.items[0].result == folder.appendingPathComponent(name))
    #expect(controller.items[1].result == completed)
    #expect(!FileManager.default.fileExists(atPath: retained.staging.path))
    #expect(controller.completedCount == 2)
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@MainActor
@Test func mediaSaveCanRetryInAnotherFolderWithoutDownloader() async throws {
    // The first name fits, but the numbered collision suffix exceeds the volume's name limit.
    let name = String(repeating: "a", count: 251) + ".mp4"
    let fixture = try DownloadFixture(
        """
        printf new > "\(name)"
        printf 'XF_FILE:"%s/\(name)"\\n' "$PWD"
        """)
    defer { fixture.clean() }
    let fm = FileManager.default
    let old = fixture.folder.appendingPathComponent(name)
    try Data([1]).write(to: old)
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let controller = store.mediaDownloads
    controller.link = "https://example.org/clip"
    controller.prepare(in: fixture.folder)
    controller.start(store: store, using: fixture.tools)
    try await waitForDownload { !controller.running }
    let pending = try #require(controller.pending)
    #expect(controller.failure == .incompatibleVolume)
    #expect(try Data(contentsOf: pending.file) == Data("new".utf8))
    #expect(store.lifecycleSafety.snapshot.isSafe)
    let destination = fixture.folder.appendingPathComponent("other", isDirectory: true)
    try fm.createDirectory(at: destination, withIntermediateDirectories: false)
    controller.destination = destination
    controller.start(store: store, using: nil)
    #expect(!store.lifecycleSafety.snapshot.isSafe)
    try await waitForDownload { !controller.running }
    let saved = try #require(controller.result)
    #expect(saved == destination.appendingPathComponent(name))
    #expect(try Data(contentsOf: saved) == Data("new".utf8))
    #expect(try Data(contentsOf: old) == Data([1]))
    #expect(!fm.fileExists(atPath: pending.staging.path))
    #expect(controller.pending == nil && controller.failure == nil)
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@MainActor
private func waitForDownload(_ condition: () -> Bool) async throws {
    // Parallel fixtures compete for process launches and MainActor callbacks on cold runners.
    let deadline = ContinuousClock.now + .seconds(10)
    while !condition() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
    try #require(condition())
}

@MainActor
@Test func mediaDownloadPreservesExistingAndUsesExplicitPane() async throws {
    let fixture = try DownloadFixture(
        #"""
        printf new > "video one.mp4"
        printf 'XF_FILE:"%s/video one.mp4"\n' "$PWD"
        """#)
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let controller = store.mediaDownloads
    let original = fixture.folder.appendingPathComponent("video one.mp4")
    try Data("old".utf8).write(to: original)
    controller.prepare(in: fixture.folder.appendingPathComponent("other"))
    controller.link = "https://example.org/clip"
    controller.prepare(in: fixture.folder, explicit: true)
    controller.start(store: store, using: fixture.tools)
    #expect(!store.lifecycleSafety.snapshot.isSafe)
    controller.prepare(in: fixture.folder.appendingPathComponent("other"), explicit: true)
    try await waitForDownload { !controller.running }
    let result = try #require(controller.result)
    #expect(result.lastPathComponent == "video one (2).mp4")
    #expect(try Data(contentsOf: original) == Data("old".utf8))
    #expect(try Data(contentsOf: result) == Data("new".utf8))
    #expect(store.fileOperationRevision == 1)
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@MainActor
@Test func mediaDownloadWaitsForCancellationAndKeepsPartial() async throws {
    let fixture = try DownloadFixture(
        #"""
        touch movie.mp4.part
        echo 'XF_PROGRESS:20%|1MiB/s|00:03'
        exec sleep 10
        """#)
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let controller = store.mediaDownloads
    controller.link = "http://example.org/clip"
    controller.prepare(in: fixture.folder)
    controller.start(store: store, using: fixture.tools)
    controller.start(store: store, using: fixture.tools)
    try await waitForDownload { controller.progress != nil }
    #expect(store.lifecycleSafety.snapshot.operations == 1)
    controller.cancel()
    #expect(!store.lifecycleSafety.snapshot.isSafe)
    try await waitForDownload { !controller.running }
    #expect(controller.wasCancelled && store.lifecycleSafety.snapshot.isSafe)
    let stage = try #require(controller.items.first?.staging)
    #expect(FileManager.default.fileExists(atPath: stage.appendingPathComponent("movie.mp4.part").path))
    #expect(store.fileOperationRevision == 0)
}

@MainActor
@Test func mediaQueueCheckpointSurvivesRestartWithoutRepeatingCompletedItems() async throws {
    let fixture = try DownloadFixture(
        #"""
        for link in "$@"; do :; done
        echo "$link" >> ../calls
        if [ "$link" = https://example.org/b ]; then
            if [ ! -f clip.mp4.part ]; then
                printf before > clip.mp4.part
                echo 'XF_PROGRESS:50%|1MiB/s|00:02|6|12|NA'
                exec sleep 10
            fi
            mv clip.mp4.part clip.mp4
            printf after >> clip.mp4
        else
            printf a > clip.mp4
        fi
        printf 'XF_FILE:"%s/clip.mp4"\n' "$PWD"
        """#)
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let disk = fixture.folder.appendingPathComponent("database")
    let first = "https://example.org/a"
    let second = "https://example.org/b"
    do {
        let a = MediaDownloadController(directory: disk)
        a.prepare(in: fixture.folder)
        a.link = first + "\n" + second
        a.start(store: store, using: fixture.tools)
        try await waitForDownload { a.progress?.downloadedBytes == 6 }
        let other = MediaDownloadController(directory: disk)
        await other.restore(store: store)
        #expect(other.recoveryError != nil)
        a.cancel()
        try await waitForDownload { !a.running }
        #expect(a.summary.completed == 1 && a.items[1].checkpoint?.downloadedBytes == 6)
    }
    let b = MediaDownloadController(directory: disk)
    await b.restore(store: store)
    try #require(b.items.count == 2)
    #expect(!b.running && b.items[0].result != nil && b.items[1].checkpoint?.downloadedBytes == 6)
    b.retry(store: store, using: fixture.tools)
    try await waitForDownload { !b.running }
    let result = try #require(b.items[1].result)
    #expect(try String(contentsOf: result, encoding: .utf8) == "beforeafter")
    #expect(
        try String(contentsOf: fixture.folder.appendingPathComponent("calls"), encoding: .utf8)
            == "\(first)\n\(second)\n\(second)\n")
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@MainActor
@Test func mediaHistoryChecksFileAndSelectionAndPauseAfterCurrent() async throws {
    let fixture = try DownloadFixture(
        #"""
        printf saved > clip.mp4
        printf 'XF_FILE:"%s/clip.mp4"\n' "$PWD"
        """#)
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let a = store.mediaDownloads
    a.prepare(in: fixture.folder)
    a.link = "https://youtu.be/IsHZRagAdqQ?t=19\nhttps://example.org/b"
    a.start(store: store, using: fixture.tools)
    a.stopAfterCurrent = true
    try await waitForDownload { !a.running }
    #expect(a.completedCount == 1)
    let first = try #require(a.items.first?.result)
    func run(_ kind: MediaSelection.Kind) async throws {
        a.reset()
        a.selection.kind = kind
        a.link = "https://www.youtube.com/watch?v=IsHZRagAdqQ&t=55"
        a.start(store: store, using: fixture.tools)
        try await waitForDownload { !a.running }
    }
    try await run(.video)
    #expect(a.result == first && a.items.first?.reused == true && store.fileOperationRevision == 1)
    try await run(.audio)
    #expect(a.result != first && store.fileOperationRevision == 2)
    try Data("changed".utf8).write(to: first)
    try await run(.video)
    #expect(a.result != first && store.fileOperationRevision == 3)
}

@MainActor
@Test func mediaResumeLeavesPreviousFailuresAlone() async throws {
    let fixture = try DownloadFixture(
        #"""
        for link in "$@"; do :; done
        echo "$link" >> ../calls
        if [ "$link" = https://example.org/bad ]; then exit 1; fi
        printf new > clip.mp4
        printf 'XF_FILE:"%s/clip.mp4"\n' "$PWD"
        """#)
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let controller = store.mediaDownloads
    controller.prepare(in: fixture.folder)
    controller.link = "https://example.org/bad\nhttps://example.org/next"
    controller.start(store: store, using: fixture.tools)
    controller.stopAfterCurrent = true
    try await waitForDownload { !controller.running }
    #expect(controller.hasRemaining && controller.summary.failed == 1)
    controller.retry(store: store, using: fixture.tools)
    try await waitForDownload { !controller.running }
    #expect(!controller.hasRemaining && controller.summary.failed == 1 && controller.completedCount == 1)
    #expect(
        try String(contentsOf: fixture.folder.appendingPathComponent("calls"), encoding: .utf8) == controller.link
            + "\n")
}

@Test func mediaRecoveryRejectsUnsafeStageAndCorruptQueue() async throws {
    let f = try DownloadFixture("exit 1")
    defer { f.clean() }
    let stage = f.folder.appendingPathComponent(MediaDownload.stagingPrefix + UUID().uuidString)
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    try FileManager.default.createSymbolicLink(
        at: stage.appendingPathComponent("fake.part"), withDestinationURL: f.tools.executable)
    #expect(!MediaDownload.safeToResume(stage))
    let disk = MediaQueueDisk(directory: f.folder)
    let folder = f.folder.appendingPathComponent("MediaDownloads")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let file = folder.appendingPathComponent("queue.json")
    try Data("corrupt".utf8).write(to: file)
    await #expect(throws: (any Error).self) { try await disk.restore() }
    #expect(try Data(contentsOf: file) == Data("corrupt".utf8))
}

@Test func mediaQueueLegacyOwnerBlocksUntilHandoffAndRechecksOutput() async throws {
    let f = try DownloadFixture("exit 1")
    defer { f.clean() }
    let disk = MediaQueueDisk(directory: f.folder)
    let stage = f.folder.appendingPathComponent(MediaDownload.stagingPrefix + UUID().uuidString, isDirectory: true)
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    let part = stage.appendingPathComponent("Example [ABCDEFGHIJK].f401.mp4.part")
    try Data(repeating: 7, count: 500).write(to: part)
    let legacy = Process()
    legacy.executableURL = URL(fileURLWithPath: "/bin/sleep")
    legacy.arguments = ["15"]
    try legacy.run()
    defer { if legacy.isRunning { legacy.terminate() } }
    let first = MediaQueueItem(id: 0, link: "https://youtu.be/ABCDEFGHIJK")
    let second = MediaQueueItem(id: 1, link: "https://example.org/b")
    let snapshot = MediaQueueSnapshot(
        items: [first, second], destination: f.folder, selection: .init(),
        legacyPID: legacy.processIdentifier, previousFiles: ["unrelated.mp4"])
    try await disk.save(snapshot)
    let live = try await disk.restore()
    #expect(live?.items.first?.checkpoint?.downloadedBytes == 500)
    await #expect(throws: MediaQueueDisk.Problem.legacyRunning) { try await disk.begin(snapshot, indices: [0, 1]) }
    let result = f.folder.appendingPathComponent("Example [ABCDEFGHIJK] (2).mp4")
    try FileManager.default.moveItem(at: part, to: result)
    try Data([0]).write(to: f.folder.appendingPathComponent("unrelated.mp4"))
    legacy.terminate()
    legacy.waitUntilExit()
    let saved = try await disk.restore()
    let ready = try #require(saved)
    #expect(ready.legacyPID == nil)
    #expect(ready.items.first?.result?.resolvingSymlinksInPath().path == result.resolvingSymlinksInPath().path)
    let queue = try await disk.begin(ready, indices: [1])
    #expect(queue[1].staging != nil && queue[1].result == nil)
}

@MainActor
@Test func mediaDownloadFailureDoesNotExposeURL() async throws {
    let fixture = try DownloadFixture("echo 'ERROR: Unsupported URL: https://example.org/?secret' >&2\nexit 1")
    defer { fixture.clean() }
    let store = WorkspaceStore(supportDirectory: fixture.folder.appendingPathComponent("support"))
    let controller = store.mediaDownloads
    controller.prepare(in: fixture.folder)
    controller.link = "https://example.org/?secret"
    controller.start(store: store, using: fixture.tools)
    try await waitForDownload { !controller.running }
    #expect(controller.failure == .unsupported)
    #expect(controller.diagnostics.count == 1)
    #expect(!store.events.contains { $0.message.contains("secret") })
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@Test func mediaDiagnosticsClassifyOnlyTransientFailuresForRetry() {
    for code in [408, 500, 502, 503, 504] {
        #expect(MediaDownload.failure("ERROR: HTTP Error \(code): Service unavailable") == .network)
    }
    #expect(MediaDownload.failure("ERROR: HTTP Error 429: Too Many Requests") == .rateLimited)
    #expect(MediaDownload.failure("ERROR: HTTP Error 403: Forbidden") == .authentication)
    #expect(MediaDownload.failure("ERROR: HTTP Error 404: Not Found") == .unavailable)
    #expect(MediaDownload.failure("ERROR: Network is unreachable") == .network)
    #expect(MediaDownload.failure("ERROR: Temporary failure in name resolution") == .network)
    #expect(MediaDownload.failure("ERROR: Unknown https://example.org/?id=403") == .failed)
    let large = MediaProgress(line: "XF_PROGRESS:1%|NA|NA|1000|12000000000|NA")
    #expect(MediaSpace(available: MediaSpace.warning).isLow(for: large))
    #expect(!MediaSpace(available: MediaSpace.warning).isLow(for: nil))
    #expect(!MediaSpace(available: MediaSpace.reserve).critical)
    #expect(MediaDiagnostic.Site(link: "https://example.com/secret") == nil)
    #expect(MediaDiagnostic.Site(link: "https://www.youtube.com/watch?v=123") == .youtube)
}

@Test func mediaDiagnosticsBoundedAndBackwardCompatible() async throws {
    let f = try DownloadFixture("exit 1")
    defer { f.clean() }
    let db = f.folder.appendingPathComponent("MediaDownloads")
    try FileManager.default.createDirectory(at: db, withIntermediateDirectories: false)
    let file = db.appendingPathComponent("queue.json")
    try Data(#"{"version":1,"history":[]}"#.utf8).write(to: file)
    let disk = MediaQueueDisk(directory: f.folder)
    _ = try await disk.restore()
    #expect(await disk.diagnostics.isEmpty)
    let key = UUID()
    let event = MediaDiagnostic(
        taskID: key, site: nil, number: 1, attempt: 1, stage: .resolving,
        outcome: .failed, error: .unsupported, cause: .tool, httpStatus: nil, exitCode: 1, bytes: nil, freeBytes: nil)
    let entries = Array(repeating: event, count: MediaDiagnostic.limit)
    struct Legacy: Encodable {
        let version = 1
        let history: [String] = []
        let diagnostics: [MediaDiagnostic]
    }
    let alternate = f.folder.appendingPathComponent("alternate")
    let directory = alternate.appendingPathComponent("MediaDownloads")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONEncoder().encode(Legacy(diagnostics: entries)).write(to: directory.appendingPathComponent("queue.json"))
    let populated = MediaQueueDisk(directory: alternate)
    _ = try await populated.restore()
    var newest = event
    newest.id = UUID()
    try await populated.save(nil, event: newest)
    let saved = await populated.diagnostics
    #expect(saved.count == MediaDiagnostic.limit && saved.last?.id == newest.id)
}

@MainActor
@Test func mediaAutoRetryReusesStreamPersistsDiagnosticsAndRedactsOutput() async throws {
    let f = try DownloadFixture(
        #"""
        if [ ! -f video.mp4 ]; then
            echo video >> ../calls
            printf video > video.mp4
            printf first > audio.part
            echo 'XF_PROGRESS:25%|NA|NA|5|20|NA'
            echo 'ERROR: HTTP Error 503: https://example.org/?token=private-data' >&2
            exit 7
        fi
        test "$(cat audio.part)" = first
        printf done >> video.mp4
        rm audio.part
        printf 'XF_FILE:"%s/video.mp4"\n' "$PWD"
        """#)
    defer { f.clean() }
    let store = WorkspaceStore(supportDirectory: f.folder.appendingPathComponent("support"))
    let db = f.folder.appendingPathComponent("db")
    do {
        let a = MediaDownloadController(directory: db, retryDelays: [0, 0])
        a.prepare(in: f.folder)
        a.link = "https://example.org/?token=private-link"
        a.start(store: store, using: f.tools)
        try await waitForDownload { !a.running }
        let file = try #require(a.result)
        #expect(try String(contentsOf: file, encoding: .utf8) == "videodone")
        #expect(try String(contentsOf: f.folder.appendingPathComponent("calls"), encoding: .utf8) == "video\n")
        #expect(a.diagnostics.map(\.outcome) == [.failed, .saved])
        #expect(a.diagnostics.map(\.attempt) == [1, 2])
        #expect(a.diagnostics.first?.stage == .transferring)
        #expect(a.diagnostics.first?.exitCode == 7 && a.diagnostics.first?.httpStatus == 503)
        let encoded = String(decoding: try JSONEncoder().encode(a.diagnostics), as: UTF8.self)
        #expect(!encoded.contains("private") && !encoded.contains("example.org"))
        a.reset(store: store)
        try await waitForDownload { !a.loading }
    }
    let b = MediaDownloadController(directory: db)
    await b.restore(store: store)
    #expect(b.diagnostics.map(\.outcome) == [.failed, .saved])
    #expect(store.fileOperationRevision == 1 && store.lifecycleSafety.snapshot.isSafe)
}

@MainActor
@Test func mediaAutoRetryStopsAtLimitAndSkipsPostprocessing() async throws {
    let f = try DownloadFixture(
        #"""
        for link in "$@"; do :; done
        if [ "$link" = "https://example.org/merge" ]; then echo XF_PROCESSING; fi
        printf 'ERROR: Connection timed out'
        exit 1
        """#)
    defer { f.clean() }
    let store = WorkspaceStore(supportDirectory: f.folder.appendingPathComponent("support"))
    let a = MediaDownloadController(directory: f.folder, retryDelays: [0, 0])
    a.prepare(in: f.folder)
    a.link = "https://example.org/timeout\nhttps://example.org/merge"
    a.start(store: store, using: f.tools)
    try await waitForDownload { !a.running }
    #expect(a.diagnostics.map(\.number) == [1, 1, 1, 2])
    #expect(a.diagnostics.last?.stage == .processing && a.summary.failed == 2)
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@MainActor
@Test func mediaRetryDelayIsCancellableAndSkippable() async throws {
    let f = try DownloadFixture("echo 'ERROR: Connection reset by peer'\nexit 1")
    defer { f.clean() }
    let store = WorkspaceStore(supportDirectory: f.folder.appendingPathComponent("support"))
    let a = MediaDownloadController(directory: f.folder, retryDelays: [60])
    defer { a.cancel() }
    a.prepare(in: f.folder)
    a.link = "https://example.org/a\nhttps://example.org/b"
    a.start(store: store, using: f.tools)
    try await waitForDownload { a.retrySeconds != nil }
    #expect(a.canSkip && !a.canTogglePause && !store.lifecycleSafety.snapshot.isSafe)
    a.skip()
    try await waitForDownload { a.currentIndex == 1 && a.retrySeconds != nil }
    a.cancel()
    try await waitForDownload { !a.running }
    #expect(a.summary.skipped == 1 && a.retrySeconds == nil)
    #expect(a.diagnostics.map(\.outcome) == [.failed, .skipped, .failed, .stopped])
    #expect(store.lifecycleSafety.snapshot.isSafe)
}

@MainActor
@Test func mediaCriticalSpaceStopsBeforeLaunchingOrDiscardingPartials() async throws {
    let f = try DownloadFixture("touch ../launched\nexit 1")
    defer { f.clean() }
    let store = WorkspaceStore(supportDirectory: f.folder.appendingPathComponent("support"))
    let db = f.folder.appendingPathComponent("db")
    let stage = f.folder.appendingPathComponent(MediaDownload.stagingPrefix + UUID().uuidString)
    try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: false)
    let part = stage.appendingPathComponent("a.mp4.part")
    try Data([1, 2, 3]).write(to: part)
    do {
        let disk = MediaQueueDisk(directory: db)
        try await disk.save(
            MediaQueueSnapshot(
                items: [
                    MediaQueueItem(id: 0, link: "https://example.org/a", staging: stage),
                    MediaQueueItem(id: 1, link: "https://example.org/b"),
                ], destination: f.folder, selection: MediaSelection()))
    }
    let a = MediaDownloadController(directory: db, readSpace: { _ in MediaSpace(available: 1024) })
    await a.restore(store: store)
    a.retry(store: store, using: f.tools)
    try await waitForDownload { !a.running }
    #expect(!FileManager.default.fileExists(atPath: f.folder.appendingPathComponent("launched").path))
    #expect(a.diagnostics.count == 1 && a.diagnostics.first?.error == .lowSpace)
    #expect(a.hasRemaining && store.lifecycleSafety.snapshot.isSafe)
    #expect(try Data(contentsOf: part) == Data([1, 2, 3]))
}
