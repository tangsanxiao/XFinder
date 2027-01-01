import Darwin
import Foundation

/// Headless entry point. Never initialize NSApplication, WorkspaceStore or Sparkle here.
@MainActor
final class MediaCLI: MediaContext {
    let lifecycleSafety = AppLifecycleSafety()
    var statusMessage = ""
    var lastError: String?
    var fileOperationRevision = 0
    func loc(_ zh: String, _ en: String) -> String { en }

    static let usage = """
        xfinder media doctor
        xfinder media probe URL
        xfinder media download URL...|--input FILE|- --dest DIR [--job NAME] [--jsonl]
        xfinder media enqueue URL...|--input FILE|- --dest DIR
        xfinder media status|pause|resume|skip|cancel|retry [--failed] [--standalone|--job NAME]

        Options: --type video|audio, --quality best|480p|720p|1080p|1440p|2160p
        JSON output by default. download runs independently. For GUI controls, open this build
        of XFinder first. Use --job NAME or --standalone (default job) for CLI controls.
        """

    static func run(_ arguments: [String]) async -> Int32 {
        if arguments.isEmpty || arguments == ["--help"] || arguments == ["help"] {
            print(usage)
            return 0
        }
        do {
            let request = try await Task.detached { try MediaCommand.parse(arguments) }.value
            if request.action == .doctor || request.action == .probe {
                guard let tools = await discover() else { throw MediaCommandError.missingTools }
                if request.action == .probe {
                    let info = try await Task.detached { try MediaInspection.probe(request.input, tools: tools) }.value
                    output(MediaReply(event: "probe", metadata: info))
                } else {
                    output(
                        MediaReply(
                            event: "doctor", bundled: tools.bundled, ffmpeg: tools.hasFFmpeg, node: tools.hasNode))
                }
                return 0
            }
            if request.action != .download {
                do {
                    let reply = try await Task.detached { try MediaSocket.request(request) }.value
                    output(reply)
                    return reply.error?.code ?? 0
                } catch MediaCommandError.appNotRunning where request.standalone {
                    guard [.status, .resume, .retry].contains(request.action) else {
                        throw MediaCommandError.notRunning
                    }
                }
            }
            return try await MediaCLI().execute(request)
        } catch {
            let problem = error as? MediaCommandError ?? .transport
            if problem == .appNotRunning {
                let hint = "Open this copy of XFinder first, or use download for a standalone job.\n"
                try? FileHandle.standardError.write(contentsOf: Data(hint.utf8))
            }
            output(MediaReply(event: "error", error: problem))
            return problem.code
        }
    }

    private static func discover() async -> MediaTools? {
        await Task.detached {
            var tools = MediaTools.discover(customPath: nil)
            if tools?.bundled == true { tools?.verifyStream = true }
            return tools
        }.value
    }

    private static func output<T: Encodable>(_ value: T) {
        guard var data = try? JSONEncoder().encode(value) else { return }
        data.append(10)
        try? FileHandle.standardOutput.write(contentsOf: data)
    }

    private func execute(_ request: MediaCommand) async throws -> Int32 {
        let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("XFinderCLI", isDirectory: true)
            .appendingPathComponent(request.job, isDirectory: true)
        let controller = MediaDownloadController(directory: root)
        let tools = request.action == .status ? nil : await Self.discover()
        let handler: MediaSocket.Handler = { [self] command in
            await controller.handle(command, store: self, using: tools)
        }
        let socket = try await Task.detached {
            try MediaSocket(standalone: true, job: request.job, handler: handler)
        }.value
        defer { withExtendedLifetime(socket) {} }
        if request.jsonLines {
            controller.onProgress = { index, progress in
                Self.output(MediaReply(event: "progress", current: index + 1, progress: progress))
            }
        }
        let signals = [SIGINT, SIGTERM].map { number in
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { controller.cancel() }
            source.resume()
            return source
        }
        defer { for source in signals { source.cancel() } }
        let initial = await handler(request)
        if let error = initial.error {
            Self.output(initial)
            return error.code
        }
        if request.action == .status {
            Self.output(initial)
            return 0
        }
        if request.jsonLines { Self.output(initial) }
        await controller.worker?.value
        var final = MediaReply.status(controller)
        final.event = "finished"
        final.added = initial.added
        final.duplicates = initial.duplicates
        if lastError != nil && controller.summary.failed == 0 { final.error = .journal }
        Self.output(final)
        if let error = final.error { return error.code }
        if controller.items.contains(where: {
            if case .cancelled = $0.state { return true }
            return false
        }) {
            return 130
        }
        if controller.completedCount == controller.items.count { return 0 }
        if controller.completedCount > 0 { return 7 }
        switch controller.items.compactMap(\.failure).first {
        case .diskFull, .lowSpace, .directory, .permission, .incompatibleVolume: return 4
        case .missingTool: return 3
        default: return 5
        }
    }

}

enum MediaInspection {
    struct Probe: Codable {
        let id: String?
        let title: String?
        let duration: Double?
        let height: Int?

    }

    static func probe(_ link: String, tools: MediaTools) throws -> Probe {
        let process = Process()
        process.executableURL = tools.executable
        var args = [
            "--ignore-config", "--no-plugin-dirs", "--no-cache-dir", "--no-playlist", "--playlist-items", "1",
            "--simulate", "--socket-timeout", "15", "--retries", "1", "--print", "%(.{id,title,duration,height})j",
        ]
        if tools.bundled {
            let bin = tools.executable.deletingLastPathComponent()
            args += [
                "--ffmpeg-location", bin.path, "--no-js-runtimes", "--js-runtimes",
                "node:" + bin.appendingPathComponent("node").path,
            ]
        } else if tools.hasNode {
            args += ["--js-runtimes", "node"]
        }
        process.arguments = args + ["--", link]
        return try read(Probe.self, process: process, tools: tools, seconds: 60)
    }

    private struct Inspection: Decodable {
        struct Stream: Decodable {
            let codecType: String
            enum CodingKeys: String, CodingKey { case codecType = "codec_type" }
        }
        struct Format: Decodable { let duration: String? }
        let streams: [Stream]
        let format: Format?
    }

    static func verify(file: URL, tools: MediaTools, kind: MediaSelection.Kind) throws {
        let process = Process()
        process.executableURL = tools.executable.deletingLastPathComponent().appendingPathComponent("ffprobe")
        process.arguments = [
            "-v", "error", "-protocol_whitelist", "file", "-select_streams",
            kind == .audio ? "a:0" : "V:0", "-show_entries", "stream=codec_type:format=duration", "-of", "json",
            file.path,
        ]
        guard let info = try? read(Inspection.self, process: process, tools: tools, seconds: 15),
            info.streams.first?.codecType == kind.rawValue
        else { throw MediaDownloadError.invalidOutput }
        if let raw = info.format?.duration, let duration = Double(raw), !duration.isFinite || duration <= 0 {
            throw MediaDownloadError.invalidOutput
        }
    }

    private static func read<T: Decodable>(
        _ type: T.Type, process: Process, tools: MediaTools, seconds: Int
    ) throws -> T {
        process.environment = tools.environment
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { throw MediaCommandError.missingTools }
        let timeout = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(seconds), execute: timeout)
        defer { timeout.cancel() }
        var data = Data()
        while data.count <= 65_536, let chunk = try pipe.fileHandleForReading.read(upToCount: 65_537 - data.count),
            !chunk.isEmpty
        { data.append(chunk) }
        if data.count > 65_536 { process.terminate() }
        process.waitUntilExit()
        guard process.terminationStatus == 0, data.count <= 65_536,
            let result = try? JSONDecoder().decode(type, from: data)
        else { throw MediaCommandError.probeFailed }
        return result
    }
}
