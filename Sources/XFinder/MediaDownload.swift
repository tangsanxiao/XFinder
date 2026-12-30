import Darwin
import Foundation

struct MediaSelection: Sendable {
    enum Kind: Sendable { case video, audio }
    enum Resolution: Int, CaseIterable, Sendable {
        case best = 0, sd = 480, hd = 720, fullHD = 1080, qhd = 1440, uhd = 2160
    }

    var kind: Kind = .video
    var resolution: Resolution = .best

    func arguments(hasFFmpeg: Bool) -> [String] {
        if kind == .audio {
            return hasFFmpeg
                ? ["--format", "ba/b", "--extract-audio", "--audio-format", "best"]
                : ["--format", "ba"]
        }
        // Apply the cap to every video fallback, not just the first DASH stream.
        let cap = resolution == .best ? "" : "[height<=\(resolution.rawValue)]"
        let fallback = "b\(cap)/bv\(cap)"
        return ["--format", hasFFmpeg ? "bv*\(cap)+ba/" + fallback : fallback]
    }
}

struct MediaTools: Sendable {
    let executable: URL
    let searchPath: String
    let hasFFmpeg: Bool
    let hasNode: Bool
    var bundled = false

    static func discover(customPath: String?, resources: URL? = Bundle.main.resourceURL) -> Self? {
        // Packaged builds use only the signed set. Never silently mix it with user tools.
        if let root = resources?.appendingPathComponent("MediaTools", isDirectory: true),
            FileManager.default.fileExists(atPath: root.path)
        {
            guard
                ["yt-dlp", "ffmpeg", "ffprobe", "node"].allSatisfy({
                    FileManager.default.isExecutableFile(atPath: root.appendingPathComponent($0).path)
                })
            else { return nil }
            return Self(
                executable: root.appendingPathComponent("yt-dlp"), searchPath: "/usr/bin:/bin",
                hasFFmpeg: true, hasNode: true, bundled: true)
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let paths = [
            "\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "\(home)/.deno/bin", "/usr/bin", "/bin",
        ]
        func find(_ name: String) -> String? {
            paths.map { "\($0)/\(name)" }.first(where: FileManager.default.isExecutableFile(atPath:))
        }
        guard let path = customPath ?? find("yt-dlp"), path.hasPrefix("/"),
            FileManager.default.isExecutableFile(atPath: path)
        else { return nil }
        return Self(
            executable: URL(fileURLWithPath: path), searchPath: paths.joined(separator: ":"),
            hasFFmpeg: find("ffmpeg") != nil, hasNode: find("node") != nil)
    }

    func arguments(for link: String, selection: MediaSelection = MediaSelection()) -> [String] {
        var args = [
            "--ignore-config", "--no-plugin-dirs", "--no-cache-dir", "--no-playlist", "--playlist-items", "1",
            "--no-simulate", "--no-overwrites", "--quiet", "--no-warnings", "--progress", "--newline",
            "--progress-delta", "0.4", "--color", "never", "--socket-timeout", "20", "--retries", "3",
            "--progress-template",
            "download:XF_PROGRESS:%(progress._percent_str)s|%(progress._speed_str)s|%(progress._eta_str)s",
            "--print", "after_move:XF_FILE:%(filepath)j", "--windows-filenames",
            "--output", "%(title).120B [%(id).40B].%(ext)s",
        ]
        args += selection.arguments(hasFFmpeg: hasFFmpeg)
        if bundled {
            let bin = executable.deletingLastPathComponent()
            args += [
                "--ffmpeg-location", bin.path, "--no-js-runtimes", "--js-runtimes",
                "node:" + bin.appendingPathComponent("node").path,
            ]
        } else if hasNode {
            args += ["--js-runtimes", "node"]
        }
        return args + ["--", link]
    }
}

enum MediaDownloadError: Error, Sendable {
    case invalidLink, missingTool, directory, unavailable, unsupported, authentication, network, failed, invalidOutput
    case permission, diskFull, incompatibleVolume, nameConflict, saveCancelled

    static func storage(_ code: Int32) -> Self {
        switch code {
        case EACCES, EPERM, EROFS: .permission
        case ENOSPC, EDQUOT: .diskFull
        case ENOTSUP, EOPNOTSUPP, EFBIG, ENAMETOOLONG, EINVAL: .incompatibleVolume
        default: .directory
        }
    }

    static func storage(_ error: Error) -> Self {
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain { return storage(Int32(ns.code)) }
        if let underlying = ns.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain {
            return storage(Int32(underlying.code))
        }
        switch (ns.domain, ns.code) {
        case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError): return .diskFull
        case (NSCocoaErrorDomain, NSFileWriteNoPermissionError), (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError):
            return .permission
        default: return .directory
        }
    }
}

struct PendingMediaSave: Error {
    let file: URL
    let staging: URL
    let reason: MediaDownloadError
}

struct MediaProgress: Equatable, Sendable {
    let fraction: Double?
    let speed: String?
    let eta: String?

    init?(line: String) {
        let prefix = "XF_PROGRESS:"
        guard line.hasPrefix(prefix) else { return nil }
        let parts = line.dropFirst(prefix.count).split(separator: "|", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 3 else { return nil }
        let number = Double(parts[0].trimmingCharacters(in: CharacterSet(charactersIn: "%")))
        fraction = number.flatMap { $0.isFinite ? max(0, min(1, $0 / 100)) : nil }
        speed = parts[1].first?.isNumber == true ? String(parts[1].prefix(24)) : nil
        eta = parts[2].first?.isNumber == true ? String(parts[2].prefix(12)) : nil
    }
}

enum MediaDownload {
    static let stagingPrefix = ".xfinder-download-"

    static func validatedLink(_ input: String) -> String? {
        let link = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard link.utf8.count <= 16384, !link.contains(where: { $0.isWhitespace || $0.isNewline }),
            let parts = URLComponents(string: link), let scheme = parts.scheme?.lowercased(),
            ["https", "http"].contains(scheme), parts.host?.isEmpty == false, parts.user == nil, parts.password == nil,
            parts.url != nil
        else { return nil }
        return link
    }

    // Never forward extractor diagnostics to the event log: they may include signed URLs.
    static func failure(_ line: String) -> MediaDownloadError {
        let message = line.lowercased()
        if message.contains("no space left") || message.contains("disk quota exceeded") { return .diskFull }
        if message.contains("permission denied") || message.contains("read-only file system")
            || message.contains("operation not permitted")
        {
            return .permission
        }
        if message.contains("operation not supported") || message.contains("file too large") {
            return .incompatibleVolume
        }
        if message.contains("unsupported url") { return .unsupported }
        if message.contains("sign in") || message.contains("403") || message.contains("login")
            || message.contains("cookies")
        {
            return .authentication
        }
        if message.contains("timed out") || message.contains("network") || message.contains("connection") {
            return .network
        }
        if message.contains("not available") || message.contains("unavailable") || message.contains("404") {
            return .unavailable
        }
        return .failed
    }

    static func publish(
        path: String, staging: URL, destination: URL,
        renameExclusive: (String, String) -> Int32 = { renamex_np($0, $1, UInt32(RENAME_EXCL)) == 0 ? 0 : errno },
        checkCancellation: () throws -> Void = {}
    ) throws -> URL {
        let source = URL(fileURLWithPath: path)
        let name = source.lastPathComponent
        let ext = source.pathExtension.lowercased()
        let formats = [
            "mp4", "m4v", "mkv", "webm", "mov", "avi", "flv", "ts", "m2ts", "mpg", "mpeg", "3gp", "ogv",
            "mp3", "m4a", "mka", "aac", "opus", "oga", "ogg", "wav", "flac", "alac", "weba", "aiff", "wma", "wmv",
        ]
        guard formats.contains(ext), !name.hasPrefix("."),
            source.deletingLastPathComponent().resolvingSymlinksInPath().path == staging.resolvingSymlinksInPath().path,
            let attrs = try? FileManager.default.attributesOfItem(atPath: source.path),
            attrs[.type] as? FileAttributeType == .typeRegular, (attrs[.size] as? NSNumber)?.int64Value ?? 0 > 0
        else { throw MediaDownloadError.invalidOutput }
        let base = source.deletingPathExtension().lastPathComponent
        var copyRequired = false
        for index in 1...1000 {
            try checkCancellation()
            let target = destination.appendingPathComponent(
                index == 1 ? name : "\(base) (\(index)).\(source.pathExtension)")
            if !copyRequired {
                let code = renameExclusive(source.path, target.path)
                switch code {
                case 0: return target
                case EEXIST: continue
                case ENOTSUP, EOPNOTSUPP, EXDEV, ENOSYS, EINVAL: copyRequired = true
                default: throw MediaDownloadError.storage(code)
                }
            }
            if try copyExclusive(source, to: target, checkCancellation: checkCancellation) { return target }
        }
        throw MediaDownloadError.nameConflict
    }

    // exFAT rejects RENAME_EXCL. Reserve the destination atomically, never check-then-overwrite.
    private static func copyExclusive(
        _ source: URL, to target: URL, checkCancellation: () throws -> Void
    ) throws -> Bool {
        let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard input >= 0 else { throw MediaDownloadError.storage(errno) }
        defer { close(input) }
        var original = stat()
        guard fstat(input, &original) == 0, original.st_mode & S_IFMT == S_IFREG, original.st_size > 0 else {
            throw MediaDownloadError.invalidOutput
        }
        let output = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard output >= 0 else {
            if errno == EEXIST { return false }
            throw MediaDownloadError.storage(errno)
        }
        let writer = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        var created = stat()
        var complete = false
        var closed = false
        defer {
            // A concurrent rename must not make cleanup delete somebody else's replacement.
            if !closed { _ = fstat(output, &created) }
            if !complete && matches(target, created) { unlink(target.path) }
            if !closed { try? writer.close() }
        }
        let reader = FileHandle(fileDescriptor: input, closeOnDealloc: false)
        var copied: Int64 = 0
        do {
            while copied < original.st_size {
                try checkCancellation()
                let count = min(1024 * 1024, Int(original.st_size - copied))
                // Foundation can retain each read buffer until the background job returns.
                try autoreleasepool {
                    guard let chunk = try reader.read(upToCount: count), !chunk.isEmpty else {
                        throw MediaDownloadError.directory
                    }
                    try writer.write(contentsOf: chunk)
                    copied += Int64(chunk.count)
                }
            }
            try writer.synchronize()
            // exFAT assigns a different file ID when the first cluster is allocated.
            guard fstat(output, &created) == 0, created.st_size == copied else { throw MediaDownloadError.directory }
            try writer.close()
            closed = true
            try checkCancellation()
        } catch is CancellationError { throw CancellationError() } catch { throw MediaDownloadError.storage(error) }
        guard matches(target, created), matches(source, original) else { throw MediaDownloadError.directory }
        complete = true
        unlink(source.path)
        return true
    }

    private static func matches(_ url: URL, _ identity: stat) -> Bool {
        var current = stat()
        return lstat(url.path, &current) == 0 && current.st_dev == identity.st_dev && current.st_ino == identity.st_ino
    }
}

/// A single-use job. Launch and cancellation are serialized; pipe reads never block the UI.
final class MediaDownloadJob: @unchecked Sendable {
    private let control = DispatchQueue(label: "XFinder.media.control")
    private let process = Process()
    private var cancelled = false

    func cancel() {
        control.async { [self] in
            cancelled = true
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            if getpgid(pid) == pid { kill(-pid, SIGTERM) } else { process.terminate() }
            control.asyncAfter(deadline: .now() + 3) { [self] in
                guard process.isRunning, process.processIdentifier == pid else { return }
                kill(getpgid(pid) == pid ? -pid : pid, SIGKILL)
            }
        }
    }

    func run(
        input: String, destination: URL, tools: MediaTools,
        selection: MediaSelection = MediaSelection(),
        progress: @escaping @Sendable (MediaProgress) -> Void
    ) throws -> URL {
        guard let link = MediaDownload.validatedLink(input) else { throw MediaDownloadError.invalidLink }
        let fm = FileManager.default
        let stage = destination.appendingPathComponent(
            MediaDownload.stagingPrefix + UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(
                at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch { throw MediaDownloadError.storage(error) }
        var retainStage = false
        defer { if !retainStage { try? fm.removeItem(at: stage) } }
        let output = Pipe()
        try control.sync {
            guard !cancelled else { throw CancellationError() }
            process.executableURL = tools.executable
            process.arguments = tools.arguments(for: link, selection: selection)
            process.currentDirectoryURL = stage
            var env = ProcessInfo.processInfo.environment
            env["PATH"] = tools.searchPath
            env["LC_ALL"] = "en_US.UTF-8"
            if tools.bundled {
                for key in ["NODE_OPTIONS", "NODE_PATH", "PYTHONPATH", "PYTHONHOME"] { env[key] = nil }
            }
            process.environment = env
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = output
            do { try process.run() } catch { throw MediaDownloadError.missingTool }
        }

        var path: String?
        var failure = MediaDownloadError.failed
        var buffer = Data()
        let reader = output.fileHandleForReading
        while true {
            let data = reader.availableData
            if data.isEmpty { break }
            buffer.append(data)
            while let end = buffer.firstIndex(of: 10) {
                let line = String(decoding: buffer[..<end], as: UTF8.self)
                buffer.removeSubrange(...end)
                if let update = MediaProgress(line: line) {
                    progress(update)
                } else if line.hasPrefix("XF_FILE:") {
                    path = try? JSONDecoder().decode(String.self, from: Data(line.dropFirst(8).utf8))
                } else if line.hasPrefix("ERROR:") {
                    failure = MediaDownload.failure(line)
                }
            }
            if buffer.count > 32768 { buffer.removeAll() }
        }
        process.waitUntilExit()
        if control.sync(execute: { cancelled }) { throw CancellationError() }
        guard process.terminationStatus == 0 else { throw failure }
        guard let path else { throw MediaDownloadError.invalidOutput }
        do {
            return try save(file: URL(fileURLWithPath: path), staging: stage, destination: destination)
        } catch let pending as PendingMediaSave {
            retainStage = true
            throw pending
        }
    }

    func save(file: URL, staging: URL, destination: URL) throws -> URL {
        do {
            let result = try MediaDownload.publish(
                path: file.path, staging: staging, destination: destination,
                checkCancellation: {
                    if self.control.sync(execute: { self.cancelled }) { throw CancellationError() }
                })
            // On retry the user may have added files to the recovery folder. Only remove it if empty.
            rmdir(staging.path)
            return result
        } catch MediaDownloadError.invalidOutput {
            throw MediaDownloadError.invalidOutput
        } catch {
            let reason = error is CancellationError ? .saveCancelled : (error as? MediaDownloadError ?? .directory)
            throw PendingMediaSave(file: file, staging: staging, reason: reason)
        }
    }
}
