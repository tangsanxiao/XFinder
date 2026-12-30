import CoreServices
import Foundation

/// Decides whether an FSEvents batch should refresh a pane's file list.
/// Git metadata churn (for example `.git/index.lock`) must not reload the listing
/// or restart the directory-size walk.
enum DirectoryWatchFilter {
    static func shouldRefreshListing(_ paths: [String], watchedPath: String) -> Bool {
        if paths.isEmpty { return true }
        return paths.contains { path in
            if path.contains(MediaDownload.stagingPrefix) {
                // Fragment writes under our private staging folder must not repeatedly reload the pane.
                let parts = path.split(separator: "/")
                if parts.dropLast().contains(where: {
                    $0.hasPrefix(MediaDownload.stagingPrefix)
                        && UUID(uuidString: String($0.dropFirst(MediaDownload.stagingPrefix.count))) != nil
                }) {
                    return false
                }
            }
            return !isIgnorableGitMetadata(path, watchedPath: watchedPath)
        }
    }

    static func isIgnorableGitMetadata(_ path: String, watchedPath: String) -> Bool {
        let root = (watchedPath as NSString).standardizingPath
        let standardized = (path as NSString).standardizingPath
        guard standardized == root || standardized.hasPrefix(root + "/") else { return false }
        let relative = standardized == root ? "" : String(standardized.dropFirst(root.count + 1))
        return relative.split(separator: "/", omittingEmptySubsequences: true).contains(".git")
    }
}

/// Filesystem watching via FSEvents, exposed as an `AsyncStream` of changed paths
/// so a pane can `for await` and auto-refresh. Reports changes anywhere under the
/// directory. Events are coalesced (0.4s latency) and only the newest pending batch
/// is buffered. The stream tears the FSEvents stream down when the consuming task
/// is cancelled (the pane navigates elsewhere or disappears).
enum DirectoryWatcher {
    static func changes(of url: URL) -> AsyncStream<[String]> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            final class Sink {
                let yield: ([String]) -> Void
                init(_ yield: @escaping ([String]) -> Void) { self.yield = yield }
            }

            let sink = Sink { continuation.yield($0) }
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passRetained(sink).toOpaque(),
                retain: nil,
                release: { info in
                    if let info { Unmanaged<Sink>.fromOpaque(info).release() }
                },
                copyDescription: nil
            )

            let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
                guard let info, numEvents > 0 else { return }
                let rawPaths = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                let paths = rawPaths as? [String] ?? []
                Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue().yield(paths)
            }

            let flags = UInt32(
                kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagNoDefer
                    | kFSEventStreamCreateFlagUseCFTypes
            )
            guard
                let stream = FSEventStreamCreate(
                    kCFAllocatorDefault,
                    callback,
                    &context,
                    [url.path] as CFArray,
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                    0.4,
                    flags
                )
            else {
                continuation.finish()
                return
            }

            let queue = DispatchQueue(label: "com.xfinder.fsevents")
            FSEventStreamSetDispatchQueue(stream, queue)
            FSEventStreamStart(stream)

            // FSEventStreamRef is a non-Sendable OpaquePointer; it is only ever
            // touched on `queue`, so capturing it in the teardown is safe.
            nonisolated(unsafe) let capturedStream = stream
            continuation.onTermination = { _ in
                FSEventStreamStop(capturedStream)
                FSEventStreamInvalidate(capturedStream)
                FSEventStreamRelease(capturedStream)
            }
        }
    }
}
