import CryptoKit
import Darwin
import Foundation

/// A single event-driven listener per installation and user. No TCP, polling or shared queue writes.
final class MediaSocket: Sendable {
    typealias Handler = @MainActor @Sendable (MediaCommand) async -> MediaReply
    private let source: DispatchSourceRead
    private static let limit = 1_048_576

    private static func executable(_ pid: pid_t) throws -> String {
        var bytes = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let count = proc_pidpath(pid, &bytes, UInt32(bytes.count))
        guard count > 0 else { throw MediaCommandError.invalidPeer }
        return String(decoding: bytes.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    private static func endpoint(_ standalone: Bool, job: String) throws -> String {
        let key = try executable(getpid()) + ":" + NSHomeDirectory() + ":" + job
        let tag = SHA256.hash(data: Data(key.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let folder = "/private/tmp/xfinder-media-\(getuid())-\(tag)"
        var info = stat()
        guard mkdir(folder, 0o700) == 0 || errno == EEXIST, lstat(folder, &info) == 0,
            info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid(), info.st_mode & 0o077 == 0
        else { throw MediaCommandError.invalidPeer }
        return folder + (standalone ? "/cli.sock" : "/app.sock")
    }

    private static func address(_ path: String, _ action: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32
    {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        address.sun_len = UInt8(MemoryLayout<sockaddr_un>.size)
        let bytes = Array(path.utf8) + [0]
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw MediaCommandError.transport }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes) }
        return withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                action($0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
    }

    private static func configure(_ fd: Int32, seconds: Int) throws {
        var uid: uid_t = 0
        var gid: gid_t = 0
        var pid: pid_t = 0
        var size = socklen_t(MemoryLayout.size(ofValue: pid))
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid(),
            getsockopt(fd, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 1,
            try executable(pid) == executable(getpid())
        else { throw MediaCommandError.invalidPeer }
        var one: Int32 = 1
        var timeout = timeval(tv_sec: seconds, tv_usec: 0)
        let length = socklen_t(MemoryLayout.size(ofValue: timeout))
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0,
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
            setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, length) == 0,
            setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, length) == 0
        else { throw MediaCommandError.transport }
    }

    private static func send<T: Encodable>(_ value: T, to fd: Int32) throws {
        let data = try JSONEncoder().encode(value)
        guard data.count <= limit else { throw MediaCommandError.transport }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { throw MediaCommandError.transport }
                offset += count
            }
        }
        shutdown(fd, SHUT_WR)
    }

    private static func receive<T: Decodable>(_ type: T.Type, from fd: Int32) throws -> T {
        var data = Data()
        var bytes = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(fd, &bytes, bytes.count)
            if count == 0 { break }
            if count < 0 && errno == EINTR { continue }
            if count < 0 && errno == EAGAIN { throw MediaCommandError.timeout }
            guard count > 0, data.count + count <= limit else { throw MediaCommandError.transport }
            data.append(contentsOf: bytes.prefix(count))
        }
        return try JSONDecoder().decode(type, from: data)
    }

    static func request(_ command: MediaCommand) throws -> MediaReply {
        let path = try endpoint(command.standalone, job: command.job)
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MediaCommandError.transport }
        defer { close(fd) }
        guard try address(path, { connect(fd, $0, $1) }) == 0 else {
            if errno == ENOENT || errno == ECONNREFUSED { throw MediaCommandError.appNotRunning }
            throw MediaCommandError.transport
        }
        try configure(fd, seconds: 15)
        try send(command, to: fd)
        return try receive(MediaReply.self, from: fd)
    }

    init(standalone: Bool, job: String = "default", handler: @escaping Handler) throws {
        let path = try Self.endpoint(standalone, job: job)
        let lock = open(path + ".lock", O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard lock >= 0 else { throw MediaCommandError.transport }
        var started = false
        defer { if !started { close(lock) } }
        guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw MediaCommandError.busy }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw MediaCommandError.transport }
        defer { if !started { close(fd) } }
        unlink(path)
        guard fcntl(fd, F_SETFD, FD_CLOEXEC) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0,
            try Self.address(path, { bind(fd, $0, $1) }) == 0, listen(fd, 8) == 0
        else { throw MediaCommandError.transport }
        let queue = DispatchQueue(label: "XFinder.media.ipc", qos: .utility)
        let listener = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source = listener
        listener.setCancelHandler {
            close(fd)
            unlink(path)
            close(lock)
        }
        listener.setEventHandler { [weak self] in
            guard let self else { return }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            do {
                guard fcntl(client, F_SETFL, 0) == 0 else { throw MediaCommandError.transport }
                try Self.configure(client, seconds: 3)
                let command = try Self.receive(MediaCommand.self, from: client)
                guard command.standalone == standalone, command.job == job,
                    ![.download, .doctor, .probe].contains(command.action)
                else { throw MediaCommandError.invalidArguments }
                // Serialize commands, including across MainActor suspension points.
                source.suspend()
                Task {
                    let reply = await handler(command)
                    queue.async {
                        defer {
                            close(client)
                            self.source.resume()
                        }
                        try? Self.send(reply, to: client)
                    }
                }
            } catch {
                close(client)
            }
        }
        started = true
        listener.resume()
    }

    deinit { source.cancel() }
}
