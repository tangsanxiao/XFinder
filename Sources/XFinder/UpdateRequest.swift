import Foundation

/// The session's serial delegate queue owns the stream. Only cancellation crosses queues.
final class UpdateRequest: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let length: Int
    private let receive: @Sendable (Data) throws -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var failure: Error?

    init(length: Int, receive: @escaping @Sendable (Data) throws -> Void) {
        self.length = length
        self.receive = receive
    }

    static func trusted(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", url.user == nil, url.password == nil,
            url.port == nil || url.port == 443, let host = url.host?.lowercased()
        else { return false }
        return [
            "github.com", "api.github.com", "release-assets.githubusercontent.com",
            "objects.githubusercontent.com", "github-releases.githubusercontent.com",
        ].contains(host)
    }

    static func validate(_ response: HTTPURLResponse, range: String?, length: Int) throws {
        guard response.statusCode == 200 || response.statusCode == 206 else {
            throw UpdateTransferError.invalidResponse
        }
        if length == 0 {
            guard response.statusCode == 200, response.expectedContentLength <= 1_048_576 else {
                throw UpdateTransferError.invalidResponse
            }
            return
        }
        let offset: Int
        if let range {
            guard let match = range.wholeMatch(of: /bytes=([0-9]+)-/),
                let start = Int(match.1), start < length,
                response.statusCode == 206,
                response.value(forHTTPHeaderField: "Content-Range") == "bytes \(start)-\(length-1)/\(length)"
            else { throw UpdateTransferError.invalidRange }
            offset = start
        } else {
            guard response.statusCode == 200 else { throw UpdateTransferError.invalidRange }
            offset = 0
        }
        guard response.expectedContentLength == -1 || response.expectedContentLength == length - offset,
            (response.value(forHTTPHeaderField: "Content-Encoding") ?? "identity").lowercased() == "identity"
        else { throw UpdateTransferError.invalidRange }
    }

    func run(_ request: URLRequest) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = length == 0 ? 8 : 25
        config.timeoutIntervalForResource = length == 0 ? 12 : 7200
        let session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                self.continuation = continuation
                let task = session.dataTask(with: request)
                if Task.isCancelled { task.cancel() } else { task.resume() }
            }
        } onCancel: {
            session.getAllTasks { tasks in
                for task in tasks { task.cancel() }
            }
        }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        guard Self.trusted(request.url) else {
            failure = UpdateTransferError.untrustedRedirect
            completionHandler(nil)
            return
        }
        var next = request
        for name in ["Range", "Accept-Encoding"] {
            if let value = task.originalRequest?.value(forHTTPHeaderField: name) {
                next.setValue(value, forHTTPHeaderField: name)
            }
        }
        completionHandler(next)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            guard let http = response as? HTTPURLResponse else { throw UpdateTransferError.invalidResponse }
            try Self.validate(http, range: dataTask.originalRequest?.value(forHTTPHeaderField: "Range"), length: length)
            completionHandler(.allow)
        } catch {
            if failure == nil { failure = error }
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil else { return }
        do {
            try receive(data)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = failure ?? error {
            continuation?.resume(throwing: error)
        } else {
            continuation?.resume()
        }
        continuation = nil
    }
}
