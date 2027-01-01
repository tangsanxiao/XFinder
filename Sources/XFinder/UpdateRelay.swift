import Darwin
import Foundation

/// Sparkle's download task only accepts HTTP(S). Give it a private one-shot stream, not a proxy:
/// the peer cannot specify a source, file path, headers or destination. All upstream hops use HTTPS.
final class UpdateRelay: Sendable {
    let url: URL
    private let listener: Int32

    init?(filename: String) {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = INADDR_LOOPBACK.bigEndian
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, size) == 0 && getsockname(fd, $0, &size) == 0
            }
        }
        guard bound, listen(fd, 1) == 0, fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
            fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
            let url = URL(string: "http://127.0.0.1:\(UInt16(bigEndian: address.sin_port))/\(UUID())/\(filename)")
        else {
            close(fd)
            return nil
        }
        self.url = url
        listener = fd
    }

    deinit { close(listener) }

    private func acceptRequest() throws -> Int32 {
        var wait = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        guard poll(&wait, 1, 15000) > 0 else { throw UpdateTransferError.disconnected }
        let client = accept(listener, nil, nil)
        guard client >= 0 else { throw UpdateTransferError.disconnected }
        do {
            var on: Int32 = 1
            var timeout = timeval(tv_sec: 5, tv_usec: 0)
            let size = socklen_t(MemoryLayout<timeval>.size)
            guard fcntl(client, F_SETFD, FD_CLOEXEC) == 0,
                fcntl(client, F_SETFL, 0) == 0,
                setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size)) == 0,
                setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &timeout, size) == 0,
                setsockopt(client, SOL_SOCKET, SO_SNDTIMEO, &timeout, size) == 0
            else { throw UpdateTransferError.disconnected }
            var buffer = [UInt8](repeating: 0, count: 4096)
            var header = Data()
            let deadline = ContinuousClock.now + .seconds(5)
            while header.count < 8192 && ContinuousClock.now < deadline {
                let count = recv(client, &buffer, buffer.count, 0)
                guard count > 0 else { break }
                header.append(contentsOf: buffer.prefix(count))
                if header.range(of: Data("\r\n\r\n".utf8)) != nil {
                    guard header.starts(with: "GET \(url.path) HTTP/1.".utf8) else { break }
                    return client
                }
            }
            throw UpdateTransferError.disconnected
        } catch {
            close(client)
            throw error
        }
    }

    private static func sendBytes(_ bytes: Data, to fd: Int32) throws {
        try bytes.withUnsafeBytes { buffer in
            guard let base = buffer.baseAddress else { return }
            var sent = 0
            while sent < buffer.count {
                let count = Darwin.send(fd, base.advanced(by: sent), buffer.count - sent, 0)
                guard count > 0 else { throw UpdateTransferError.disconnected }
                sent += count
            }
        }
    }

    func serve(
        transport: UpdateTransport = UpdateTransport(), archive: UpdateArchive? = nil, directory: URL? = nil
    )
        async throws
    {
        let fd = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(with: Result { try self.acceptRequest() })
                }
            }
        } onCancel: {
            shutdown(listener, SHUT_RDWR)
        }
        defer { close(fd) }
        try Task.checkCancellation()
        let send: @Sendable (Data) throws -> Void = { try Self.sendBytes($0, to: fd) }
        func respond(_ type: String, _ length: Int) throws {
            try send(
                Data(
                    "HTTP/1.1 200 OK\r\nContent-Type: \(type)\r\nContent-Length: \(length)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
                        .utf8))
        }
        if let archive, let directory {
            try respond("application/zip", archive.length)
            try await transport.download(archive, directory: directory, send: send)
        } else {
            let data = try await transport.manifest()
            try respond("application/rss+xml", data.count)
            try send(data)
        }
    }
}
