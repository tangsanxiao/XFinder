import Foundation

struct DirectorySizeResult: Equatable, Sendable {
    var bytes: Int64
    /// True when heavy directories were skipped or the entry/time budget stopped the walk.
    var isApproximate: Bool
}

struct DirectorySizeLimits: Equatable, Sendable {
    var maxEntries: Int
    var maxDuration: TimeInterval

    static let `default` = DirectorySizeLimits(maxEntries: 10_000, maxDuration: 1)

    /// No practical cap. Tests use this so a small fixture is not marked approximate by the clock.
    static let unbounded = DirectorySizeLimits(maxEntries: Int.max, maxDuration: .greatestFiniteMagnitude)
}

enum DirectorySizePolicy {
    /// Directory names whose contents are never summed. The directory entry itself is visited
    /// so the enumerator can skip its descendants; the status-bar total is then approximate.
    static let skippedDirectoryNames: Set<String> = [".git", "node_modules", ".build", "DerivedData"]

    static func shouldSkipDirectory(named name: String) -> Bool {
        skippedDirectoryNames.contains(name)
    }
}

/// Recursive on-disk size of a directory's contents (regular files only).
/// The walk runs off the main thread, skips dependency/VCS/build trees and package
/// contents, and stops at an entry or time budget. A cancelled walk reports nil.
enum DirectorySizeService {
    static func recursiveAllocatedSize(
        of url: URL,
        limits: DirectorySizeLimits = .default
    ) async -> DirectorySizeResult? {
        let worker = Task.detached(priority: .utility) {
            allocatedSize(of: url, limits: limits) { Task.isCancelled }
        }
        return await withTaskCancellationHandler {
            await worker.value
        } onCancel: {
            worker.cancel()
        }
    }

    /// Synchronous worker — `FileManager.DirectoryEnumerator` cannot iterate
    /// across await boundaries, so the whole walk stays in one sync function
    /// that async callers wrap in a task. `shouldStop` is polled per entry;
    /// a stopped walk reports nil instead of a misleading partial sum.
    static func allocatedSize(
        of url: URL,
        limits: DirectorySizeLimits = .default,
        shouldStop: () -> Bool = { false }
    ) -> DirectorySizeResult? {
        if shouldStop() { return nil }
        let rootKeys: Set<URLResourceKey> = [.isDirectoryKey, .volumeIsLocalKey]
        guard let rootValues = try? url.resourceValues(forKeys: rootKeys),
            rootValues.isDirectory == true
        else { return nil }
        // A network root is not walked; the status bar shows no total instead of hanging on the share.
        if rootValues.volumeIsLocal == false { return nil }

        let keys: Set<URLResourceKey> = [
            .isRegularFileKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .totalFileAllocatedSizeKey,
            .volumeIsLocalKey,
        ]
        guard
            let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsPackageDescendants]
            )
        else { return nil }

        let started = Date()
        var total: Int64 = 0
        var scanned = 0
        var skippedHeavyDirectory = false
        // `skipDescendants()` is ignored by fast enumeration, so step the enumerator explicitly.
        while let fileURL = enumerator.nextObject() as? URL {
            if shouldStop() { return nil }
            if scanned >= limits.maxEntries || Date().timeIntervalSince(started) >= limits.maxDuration {
                return DirectorySizeResult(bytes: total, isApproximate: true)
            }
            scanned += 1
            guard let values = try? fileURL.resourceValues(forKeys: keys) else { continue }
            if values.isSymbolicLink == true { continue }
            if values.volumeIsLocal == false {
                enumerator.skipDescendants()
                continue
            }
            if values.isDirectory == true {
                if DirectorySizePolicy.shouldSkipDirectory(named: fileURL.lastPathComponent) {
                    enumerator.skipDescendants()
                    skippedHeavyDirectory = true
                }
                continue
            }
            guard values.isRegularFile == true else { continue }
            total += Int64(values.totalFileAllocatedSize ?? 0)
        }
        if shouldStop() { return nil }
        return DirectorySizeResult(bytes: total, isApproximate: skippedHeavyDirectory)
    }
}
