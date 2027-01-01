import Foundation

enum MediaCommandError: String, Error, Codable {
    case invalidArguments, invalidInput, invalidDestination, missingTools, busy, queueConflict, queueFull
    case journal, unsavedInput, notRunning, nothingToDo, appNotRunning, invalidPeer, transport, timeout
    case probeFailed

    var code: Int32 {
        switch self {
        case .invalidInput, .invalidArguments: 2
        case .missingTools: 3
        case .invalidDestination, .journal: 4
        case .probeFailed: 5
        default: 6
        }
    }
}

struct MediaCommand: Codable, Sendable {
    enum Action: String, Codable { case doctor, probe, download, enqueue, status, pause, resume, skip, cancel, retry }
    let action: Action
    var input = ""
    var path: String?
    var selection = MediaSelection()
    var standalone = false
    var job = "default"
    var jsonLines = false

    var destination: URL? {
        guard let path, path.hasPrefix("/"), !path.utf8.contains(0) else { return nil }
        return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    }

    static func parse(_ arguments: [String]) throws -> Self {
        guard let first = arguments.first, let action = Action(rawValue: first) else {
            throw MediaCommandError.invalidArguments
        }
        var command = Self(action: action)
        var flags = Set<String>()
        var args = arguments.dropFirst().makeIterator()
        var file: String?
        func value() throws -> String {
            guard let value = args.next(), !value.hasPrefix("--") else { throw MediaCommandError.invalidArguments }
            return value
        }
        while let arg = args.next() {
            if arg.hasPrefix("--"), !flags.insert(arg).inserted { throw MediaCommandError.invalidArguments }
            switch arg {
            case "--dest":
                let path = try value()
                guard !path.isEmpty else { throw MediaCommandError.invalidDestination }
                command.path = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.path
            case "--input": file = try value()
            case "--type":
                guard let kind = MediaSelection.Kind(rawValue: try value()) else {
                    throw MediaCommandError.invalidArguments
                }
                command.selection.kind = kind
            case "--quality":
                let text = try value()
                let number = text.hasSuffix("p") ? String(text.dropLast()) : text
                guard let height = text == "best" ? 0 : Int(number),
                    let resolution = MediaSelection.Resolution(rawValue: height)
                else { throw MediaCommandError.invalidArguments }
                command.selection.resolution = resolution
            case "--jsonl": command.jsonLines = true
            case "--json": break
            case "--standalone": command.standalone = true
            case "--job":
                command.job = try value()
                command.standalone = true
            case "--failed" where action == .retry: break
            default:
                guard !arg.hasPrefix("-") else { throw MediaCommandError.invalidArguments }
                if !command.input.isEmpty { command.input += "\n" }
                command.input += arg
            }
        }
        if let file {
            guard command.input.isEmpty, action == .download || action == .enqueue else {
                throw MediaCommandError.invalidArguments
            }
            do {
                let handle =
                    file == "-" ? FileHandle.standardInput : try FileHandle(forReadingFrom: URL(fileURLWithPath: file))
                defer { if file != "-" { try? handle.close() } }
                var data = Data()
                while data.count <= MediaDownloadBatch.maxBytes,
                    let part = try handle.read(upToCount: MediaDownloadBatch.maxBytes + 1 - data.count), !part.isEmpty
                {
                    data.append(part)
                }
                guard let text = String(data: data, encoding: .utf8) else { throw MediaCommandError.invalidInput }
                command.input = text
            } catch { throw MediaCommandError.invalidInput }
        }
        if action == .download { command.standalone = true }
        if action != .download && action != .enqueue && !flags.isDisjoint(with: ["--dest", "--type", "--quality"]) {
            throw MediaCommandError.invalidArguments
        }
        if command.selection.kind == .audio && flags.contains("--quality") { throw MediaCommandError.invalidArguments }
        try command.validate()
        return command
    }

    func validate() throws {
        guard job.wholeMatch(of: /[a-z0-9_-]{1,48}/) != nil else { throw MediaCommandError.invalidArguments }
        switch action {
        case .download, .enqueue:
            guard MediaDownloadBatch(input).isValid else { throw MediaCommandError.invalidInput }
            guard let destination, destination.path.utf8.count < Int(PATH_MAX) else {
                throw MediaCommandError.invalidDestination
            }
        case .probe:
            guard MediaDownload.validatedLink(input) != nil else { throw MediaCommandError.invalidInput }
        default:
            guard input.isEmpty, path == nil else { throw MediaCommandError.invalidArguments }
        }
    }
}

struct MediaReply: Codable, Sendable {
    struct Row: Codable {
        var number: Int
        var id: UUID?
        var state: String
        var file: String?
        var error: String?
        var reused: Bool
    }

    var version = 1
    var event = "status"
    var error: MediaCommandError?
    var running: Bool?
    var paused: Bool?
    var current: Int?
    var progress: MediaProgress?
    var completed: Int?
    var total: Int?
    var added: Int?
    var duplicates: Int?
    var items: [Row]?
    var bundled: Bool?
    var ffmpeg: Bool?
    var node: Bool?
    var metadata: MediaInspection.Probe?

    @MainActor static func status(_ controller: MediaDownloadController) -> Self {
        var result = Self(
            running: controller.running, paused: controller.paused,
            current: controller.currentIndex.map { $0 + 1 },
            progress: controller.currentIndex == nil ? nil : controller.progress,
            completed: controller.completedCount, total: controller.items.count)
        result.items = controller.items.map { item in
            let state: String
            switch item.state {
            case .waiting:
                state = controller.currentIndex == item.id ? String(describing: controller.controlState) : "waiting"
            case .skipped: state = "skipped"
            case .completed: state = "completed"
            case .failed: state = "failed"
            case .cancelled: state = "cancelled"
            case .retained: state = "retained"
            }
            return Row(
                number: item.id + 1, id: item.diagnosticID, state: state,
                file: item.result?.path, error: item.failure?.rawValue, reused: item.reused)
        }
        return result
    }
}

extension MediaDownloadController {
    @MainActor func handle(
        _ request: MediaCommand, store: any MediaContext, using tools: MediaTools?
    ) async -> MediaReply {
        do {
            try request.validate()
            guard !loading else { throw MediaCommandError.busy }
            await restore(store: store)
            guard recoveryError == nil else { throw MediaCommandError.journal }
            if request.action == .status { return .status(self) }
            if request.action == .enqueue || request.action == .download {
                guard let folder = request.destination, let tools else { throw MediaCommandError.missingTools }
                let accessible = await Task.detached {
                    var isDir: ObjCBool = false
                    return FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir)
                        && isDir.boolValue && FileManager.default.isWritableFile(atPath: folder.path)
                }.value
                guard accessible else { throw MediaCommandError.invalidDestination }
                let added = try await submit(request, store: store, using: tools)
                let batch = MediaDownloadBatch(request.input)
                var reply = MediaReply.status(self)
                reply.added = added
                reply.duplicates = batch.duplicates + batch.links.count - added
                return reply
            }
            try await control(request.action, store: store, using: tools)
            return .status(self)
        } catch {
            return MediaReply(event: "error", error: error as? MediaCommandError ?? .journal)
        }
    }
}
