import CryptoKit
import Darwin
import Foundation

extension MediaDownload {
    static func validStage(_ url: URL) -> Bool {
        let name = url.lastPathComponent
        return url.isFileURL && name.hasPrefix(stagingPrefix)
            && UUID(uuidString: String(name.dropFirst(stagingPrefix.count))) != nil
    }

    static func safeToResume(_ folder: URL) -> Bool {
        var info = stat()
        guard validStage(folder), lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            let entries = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants])
        else { return false }
        for (index, entry) in entries.enumerated() {
            guard index < 512, let file = entry as? URL, lstat(file.path, &info) == 0,
                info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1
            else { return false }
        }
        return true
    }
}

struct MediaQueueSnapshot: Codable, Sendable {
    var items: [MediaQueueItem]
    let destination: URL
    let selection: MediaSelection
    var legacyPID: Int32?
    var previousFiles: [String]?
}

/// One writer per user. Disk access is lazy: never open the queue at app startup.
actor MediaQueueDisk {
    enum Problem: Error { case busy, invalid, legacyRunning }

    private struct Record: Codable {
        let key: String
        let file: URL
        let size: Int64
        let modified: Date

        init?(key: String, file: URL) {
            guard file.isFileURL, let attrs = try? FileManager.default.attributesOfItem(atPath: file.path),
                attrs[.type] as? FileAttributeType == .typeRegular,
                let size = (attrs[.size] as? NSNumber)?.int64Value, size > 0,
                let modified = attrs[.modificationDate] as? Date
            else { return nil }
            self.key = key
            self.file = file
            self.size = size
            self.modified = modified
        }

        var stillPresent: Bool {
            guard let now = Record(key: key, file: file) else { return false }
            return now.size == size && now.modified == modified
        }
    }

    private struct Document: Codable {
        var version = 1
        var queue: MediaQueueSnapshot?
        var history: [Record] = []
        var diagnostics: [MediaDiagnostic]?
    }

    private let folder: URL
    private var document = Document()
    private var lockFD: Int32 = -1
    private var file: URL { folder.appendingPathComponent("queue.json") }

    init(directory: URL) {
        folder = directory.appendingPathComponent("MediaDownloads", isDirectory: true)
    }

    deinit {
        if lockFD >= 0 { close(lockFD) }
    }

    private func acquire() throws {
        guard lockFD < 0 else { return }
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        let fd = open(
            folder.appendingPathComponent("queue.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Problem.invalid }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            close(fd)
            throw Problem.busy
        }
        defer { if lockFD < 0 { close(fd) } }
        if FileManager.default.fileExists(atPath: file.path) {
            let reader = try FileHandle(forReadingFrom: file)
            defer { try? reader.close() }
            guard let data = try reader.read(upToCount: 8_388_609), data.count <= 8_388_608 else {
                throw Problem.invalid
            }
            let saved = try JSONDecoder().decode(Document.self, from: data)
            guard saved.version == 1, saved.history.count <= 1000 else { throw Problem.invalid }
            if let queue = saved.queue {
                guard queue.destination.isFileURL, !queue.items.isEmpty,
                    queue.items.count <= MediaDownloadBatch.maxLinks,
                    queue.items.enumerated().allSatisfy({ index, item in
                        index == item.id && MediaDownload.validatedLink(item.link) != nil
                            && (item.staging.map(MediaDownload.validStage) ?? true)
                            && (item.result?.isFileURL ?? true)
                            && (item.pending.map { MediaDownload.validStage($0.staging) && $0.file.isFileURL } ?? true)
                    })
                else { throw Problem.invalid }
            }
            document = saved
        }
        lockFD = fd
    }

    private func write(_ next: Document) throws {
        let data = try JSONEncoder().encode(next)
        guard data.count <= 8_388_608 else { throw Problem.invalid }
        try data.write(to: file, options: .atomic)
        document = next
    }

    private func key(_ item: MediaQueueItem, _ selection: MediaSelection) -> String {
        let identity = MediaDownloadBatch.identity(item.link)
        let height = selection.kind == .audio ? 0 : selection.resolution.rawValue
        return Data(SHA256.hash(data: Data("\(selection.kind.rawValue):\(height):\(identity)".utf8)))
            .base64EncodedString()
    }

    func restore() throws -> MediaQueueSnapshot? {
        try acquire()
        guard var queue = document.queue else { return nil }
        if let pid = queue.legacyPID {
            guard pid > 1 else { throw Problem.invalid }
            let finished = kill(pid, 0) < 0 && errno == ESRCH
            try reconcileLegacy(&queue, finished: finished)
            if finished {
                queue.legacyPID = nil
                queue.previousFiles = nil
            }
            var next = document
            next.queue = queue
            for item in queue.items {
                if let file = item.result, let record = Record(key: key(item, queue.selection), file: file) {
                    next.history.removeAll { $0.key == record.key }
                    next.history.append(record)
                }
            }
            next.history = Array(next.history.suffix(1000))
            try write(next)
        }
        for i in queue.items.indices {
            if let stage = queue.items[i].staging, queue.legacyPID == nil,
                queue.items[i].pending == nil, MediaDownload.safeToResume(stage),
                let files = FileManager.default.enumerator(
                    at: stage, includingPropertiesForKeys: nil,
                    options: [.skipsSubdirectoryDescendants])
            {
                // An abrupt quit can leave more bytes on disk than the last progress callback.
                for case let part as URL in files.prefix(512)
                where part.pathExtension == "part" && !part.lastPathComponent.contains(".part-Frag") {
                    if let record = Record(key: "", file: part) {
                        queue.items[i].checkpoint = MediaProgress(line: "XF_PROGRESS:NA|NA|NA|\(record.size)|NA|NA")
                        break
                    }
                }
            }
            if let url = queue.items[i].result {
                let identity = key(queue.items[i], queue.selection)
                let known = document.history.last { $0.key == identity && $0.file == url }
                if !(known?.stillPresent ?? (Record(key: identity, file: url) != nil)) {
                    queue.items[i].state = .failed(.invalidOutput)
                    queue.items[i].reused = false
                }
            }
        }
        return queue
    }

    // The old version never wrote a journal. Reconcile only that one handoff,
    // never scan user folders while opening ordinary saved queues.
    private func reconcileLegacy(_ queue: inout MediaQueueSnapshot, finished: Bool) throws {
        let baseline = Set(queue.previousFiles ?? [])
        let ids = queue.items.map { Self.mediaID($0.link) }
        func match(_ name: String) -> Int? {
            guard let result = name.firstMatch(of: /\s\[([A-Za-z0-9_-]+)\](?: \(\d+\))?(?:\.[a-zA-Z0-9_-]+)+$/) else {
                return nil
            }
            let id = String(result.1)
            guard let index = ids.firstIndex(of: id), index == ids.lastIndex(of: id) else { return nil }
            return index
        }
        var scanFailed = false
        guard
            let entries = FileManager.default.enumerator(
                at: queue.destination, includingPropertiesForKeys: nil,
                options: [.skipsSubdirectoryDescendants],
                errorHandler: { _, _ in
                    scanFailed = true
                    return false
                })
        else { throw Problem.invalid }
        var unknownFile = false
        for (index, entry) in entries.enumerated() {
            guard index < 2000, let url = entry as? URL else { throw Problem.invalid }
            let name = url.lastPathComponent
            guard !baseline.contains(name) else { continue }
            if MediaDownload.validStage(url) {
                guard
                    let children = FileManager.default.enumerator(
                        at: url, includingPropertiesForKeys: nil,
                        options: [.skipsSubdirectoryDescendants])
                else { continue }
                for case let part as URL in children.prefix(64)
                where part.pathExtension == "part" && !part.lastPathComponent.contains(".part-Frag") {
                    if let i = match(part.lastPathComponent),
                        let record = Record(key: "", file: part), queue.items[i].result == nil
                    {
                        queue.items[i].checkpoint = MediaProgress(line: "XF_PROGRESS:NA|NA|NA|\(record.size)|NA|NA")
                        if finished && MediaDownload.safeToResume(url) { queue.items[i].staging = url }
                    }
                }
                continue
            }
            guard !name.hasPrefix("."),
                ["mp4", "webm", "mkv", "mov", "m4v", "m4a", "mp3", "opus", "ogg", "flac"].contains(
                    url.pathExtension.lowercased()),
                Record(key: "", file: url) != nil
            else { continue }
            if let i = match(name) {
                queue.items[i].state = .completed(url)
                queue.items[i].reused = true
                queue.items[i].checkpoint = nil
                queue.items[i].staging = nil
            } else {
                unknownFile = true
            }
        }
        guard !scanFailed else { throw Problem.invalid }
        if finished && unknownFile {
            for i in queue.items.indices where queue.items[i].result == nil && ids[i] == nil {
                queue.items[i].state = .skipped
            }
        }
    }

    private static func mediaID(_ link: String) -> String? {
        guard let url = URL(string: link) else { return nil }
        switch url.host?.lowercased() {
        case "www.bilibili.com": return url.lastPathComponent
        case "www.pexels.com": return url.lastPathComponent.split(separator: "-").last.map(String.init)
        default: return MediaDownloadBatch.youtubeVideo(link)?.id
        }
    }

    func begin(
        _ snapshot: MediaQueueSnapshot, indices: [Int], requireDestination: Bool = false
    ) throws -> [MediaQueueItem] {
        try acquire()
        guard document.queue?.legacyPID == nil else { throw Problem.legacyRunning }
        var next = snapshot
        for i in indices where next.items[i].pending == nil {
            let identity = key(next.items[i], next.selection)
            if let hit = document.history.last(where: { $0.key == identity }), hit.stillPresent,
                !requireDestination
                    || hit.file.deletingLastPathComponent().standardizedFileURL.path
                        == next.destination.standardizedFileURL.path
            {
                next.items[i].state = .completed(hit.file)
                next.items[i].reused = true
                next.items[i].checkpoint = nil
                next.items[i].staging = nil
            } else if next.items[i].staging == nil
                || (next.items[i].checkpoint == nil
                    && next.items[i].staging.map { !FileManager.default.fileExists(atPath: $0.path) } == true)
            {
                next.items[i].staging = next.destination.appendingPathComponent(
                    MediaDownload.stagingPrefix + UUID().uuidString, isDirectory: true)
            }
        }
        try save(next)
        return next.items
    }

    var diagnostics: [MediaDiagnostic] { document.diagnostics ?? [] }

    func save(_ snapshot: MediaQueueSnapshot?, finished: Int? = nil, event: MediaDiagnostic? = nil) throws {
        try acquire()
        var next = document
        next.queue = snapshot
        if let event {
            next.diagnostics = Array((diagnostics + [event]).suffix(MediaDiagnostic.limit))
        }
        if let snapshot, let finished, let file = snapshot.items[finished].result {
            let identity = key(snapshot.items[finished], snapshot.selection)
            if let record = Record(key: identity, file: file) {
                next.history.removeAll { $0.key == identity }
                next.history.append(record)
                if next.history.count > 1000 { next.history.removeFirst(next.history.count - 1000) }
            }
        }
        try write(next)
    }
}
