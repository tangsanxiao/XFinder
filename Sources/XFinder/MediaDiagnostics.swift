import Foundation

enum MediaStage: String, Codable, Sendable {
    case preflight, resolving, transferring, processing, saving
}

// Extract only known codes. Raw extractor output can include signed URLs and credentials.
struct MediaProcessFailure: Error, Sendable {
    enum Cause: String, Codable, Sendable { case timeout, connection, dns, rateLimit, server, http, tool }
    let reason: MediaDownloadError
    let cause: Cause
    let status: Int?
    let stage: MediaStage
    let exitCode: Int32

    init(line: String, stage: MediaStage, exitCode: Int32) {
        self.stage = stage
        self.exitCode = exitCode
        let message = String(line.prefix(4096)).lowercased()
        let code = message.firstMatch(of: /\bhttp(?: error| status(?: code)?|\/[0-9.]+)?[: ]+([45]\d\d)\b/)
            .flatMap { Int($0.1) }
        status = code
        var category = MediaDownloadError.failed
        var detail = Cause.tool
        if message.contains("no space left") || message.contains("disk quota exceeded") {
            category = .diskFull
        } else if message.contains("permission denied") || message.contains("read-only file system")
            || message.contains("operation not permitted")
        {
            category = .permission
        } else if message.contains("operation not supported") || message.contains("file too large") {
            category = .incompatibleVolume
        } else if message.contains("unsupported url") {
            category = .unsupported
        } else if [401, 403].contains(code) || message.contains("sign in") || message.contains("login")
            || message.contains("cookies") || message.contains("403 forbidden")
        {
            category = .authentication
        } else if code == 429 || message.contains("too many requests") {
            detail = .rateLimit
            category = .rateLimited
        } else if let code {
            if [408, 500, 502, 503, 504].contains(code) {
                category = .network
                detail = code == 408 ? .timeout : .server
            } else {
                category = [404, 410].contains(code) ? .unavailable : .failed
                detail = .http
            }
        } else if message.contains("not available") || message.contains("unavailable")
            || message.contains("404 not found")
        {
            category = .unavailable
        } else if message.contains("timed out") || message.contains("timeout") {
            category = .network
            detail = .timeout
        } else if message.contains("name resolution") || message.contains("failed to resolve")
            || message.contains("nodename nor servname")
        {
            category = .network
            detail = .dns
        } else if [
            "connection reset", "connection refused", "connection aborted", "connection failed",
            "network is unreachable", "network error", "remote end closed", "incompleteread",
            "connection broken", "connection closed",
        ].contains(where: message.contains) {
            category = .network
            detail = .connection
        }
        reason = category
        cause = detail
    }
}

struct MediaDiagnostic: Codable, Identifiable, Sendable {
    enum Site: String, Codable, Sendable {
        case youtube = "YouTube", bilibili = "Bilibili", apple = "Apple Music", pexels = "Pexels"

        init?(link: String) {
            guard let host = URLComponents(string: link)?.host?.lowercased() else { return nil }
            switch host {
            case "youtube.com", "www.youtube.com", "music.youtube.com", "m.youtube.com", "youtu.be": self = .youtube
            case "bilibili.com", "www.bilibili.com", "b23.tv": self = .bilibili
            case "music.apple.com": self = .apple
            case "www.pexels.com", "pexels.com": self = .pexels
            default: return nil
            }
        }
    }
    enum Outcome: String, Codable, Sendable { case failed, saved, stopped, skipped, retained }
    static let limit = 200
    var id = UUID()
    var date = Date()
    let taskID: UUID
    let site: Site?
    let number: Int
    let attempt: Int
    let stage: MediaStage
    let outcome: Outcome
    let error: MediaDownloadError?
    let cause: MediaProcessFailure.Cause?
    let httpStatus: Int?
    let exitCode: Int32?
    let bytes: Int64?
    let freeBytes: Int64?
}

struct MediaSpace: Equatable, Sendable {
    static let reserve: Int64 = 256 * 1024 * 1024
    static let warning: Int64 = 8 * 1024 * 1024 * 1024
    let available: Int64
    var critical: Bool { available < Self.reserve }

    func isLow(for progress: MediaProgress?) -> Bool {
        let remaining = max(0, (progress?.totalBytes ?? 0) - (progress?.downloadedBytes ?? 0))
        return available < Self.warning || available - Self.reserve < remaining
    }

    static func read(_ folder: URL) -> Self? {
        guard let attributes = try? FileManager.default.attributesOfFileSystem(forPath: folder.path),
            let free = attributes[.systemFreeSize] as? NSNumber, free.int64Value >= 0
        else { return nil }
        return Self(available: free.int64Value)
    }
}
