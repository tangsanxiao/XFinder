import Foundation

struct MediaDownloadBatch {
    static let maxLinks = 100
    static let maxBytes = 64 * 1024

    enum Issue: Equatable {
        case tooLarge, tooMany, invalidLine(Int)
    }

    private(set) var links: [String] = []
    private(set) var duplicates = 0
    private(set) var advisoryIndices = Set<Int>()
    private(set) var issue: Issue?
    var isValid: Bool { issue == nil && !links.isEmpty }

    init(_ input: String) {
        guard input.utf8.count <= Self.maxBytes else {
            issue = .tooLarge
            return
        }
        var seen = Set<String>()
        for (index, raw) in input.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { continue }
            let tokens: [Substring]
            // Markdown often repeats the URL as its label. Only use the destination.
            if line.hasPrefix("["), line.hasSuffix(")"), let split = line.range(of: "](") {
                tokens = [line[split.upperBound...].dropLast()]
            } else {
                tokens = line.split(whereSeparator: \.isWhitespace)
            }
            for token in tokens {
                guard links.count + duplicates < Self.maxLinks else {
                    issue = .tooMany
                    return
                }
                let value = token.replacingOccurrences(of: "\\&", with: "&")
                guard let link = MediaDownload.validatedLink(value) else {
                    issue = .invalidLine(index + 1)
                    return
                }
                let video = Self.youtubeVideo(link)
                // Keep other sites' query strings intact (signed URLs, Bilibili parts, etc.).
                let key = video.map { "youtube:" + $0.id } ?? link
                if seen.insert(key).inserted {
                    if Self.isCatalogPage(link) { advisoryIndices.insert(links.count) }
                    links.append(video?.fullLink ?? link)
                } else {
                    duplicates += 1
                }
            }
        }
    }

    private static func isCatalogPage(_ link: String) -> Bool {
        guard let url = URLComponents(string: link) else { return false }
        switch url.host?.lowercased() {
        case "music.apple.com": return true
        case "www.jvrmusic.com", "jvrmusic.com":
            return url.queryItems?.contains { $0.name == "type" && $0.value == "album" } == true
        default: return false
        }
    }

    static func identity(_ link: String) -> String {
        youtubeVideo(link).map { "youtube:" + $0.id } ?? link
    }

    static func youtubeVideo(_ link: String) -> (id: String, fullLink: String)? {
        guard var parts = URLComponents(string: link), let host = parts.host?.lowercased() else { return nil }
        let path = parts.path.split(separator: "/")
        let id: String?
        switch host {
        case "youtu.be", "www.youtu.be":
            id = path.count == 1 ? String(path[0]) : nil
        case "youtube.com", "www.youtube.com", "m.youtube.com", "music.youtube.com":
            if path == ["watch"] {
                id = parts.queryItems?.first(where: { $0.name == "v" })?.value
            } else if path.count == 2 && ["shorts", "live", "embed"].contains(path[0]) {
                id = String(path[1])
            } else {
                return nil
            }
        default: return nil
        }
        guard let id, id.wholeMatch(of: /[A-Za-z0-9_-]{11}/) != nil else { return nil }
        if let query = parts.percentEncodedQueryItems {
            let kept = query.filter { !["t", "start", "end", "time_continue"].contains($0.name) }
            parts.percentEncodedQueryItems = kept.isEmpty ? nil : kept
        }
        if parts.fragment?.hasPrefix("t=") == true { parts.fragment = nil }
        return (id, parts.string ?? link)
    }
}

struct MediaQueueItem: Identifiable, Codable, Sendable {
    enum State: Codable, Sendable {
        case waiting, completed(URL), failed(MediaDownloadError), retained(PendingMediaSave), skipped, cancelled
    }

    let id: Int
    let link: String
    var staging: URL?
    var checkpoint: MediaProgress?
    var diagnosticID: UUID?
    var reused: Bool = false
    var state: State = .waiting

    var result: URL? {
        if case .completed(let url) = state { return url }
        return nil
    }

    var pending: PendingMediaSave? {
        if case .retained(let save) = state { return save }
        return nil
    }

    var failure: MediaDownloadError? {
        if case .failed(let error) = state { return error }
        return pending?.reason
    }
}

struct MediaQueueSummary {
    let total: Int
    private(set) var completed = 0
    private(set) var failed = 0
    private(set) var skipped = 0
    var processed: Int { completed + failed + skipped }
    var fraction: Double { total == 0 ? 0 : Double(processed) / Double(total) }

    init(_ items: [MediaQueueItem]) {
        total = items.count
        for item in items {
            switch item.state {
            case .completed: completed += 1
            case .failed, .retained: failed += 1
            case .skipped: skipped += 1
            case .waiting, .cancelled: break
            }
        }
    }
}
