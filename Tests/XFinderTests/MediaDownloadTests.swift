import Foundation
import Testing

@testable import XFinder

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

@MainActor
private func waitForDownload(_ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(5)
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
@Test func mediaDownloadWaitsForCancellationAndCleansUp() async throws {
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
    let names = try FileManager.default.contentsOfDirectory(atPath: fixture.folder.path)
    #expect(!names.contains { $0.hasPrefix(MediaDownload.stagingPrefix) })
    #expect(store.fileOperationRevision == 0)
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
    #expect(!store.events.contains { $0.message.contains("secret") })
    #expect(store.lifecycleSafety.snapshot.isSafe)
}
