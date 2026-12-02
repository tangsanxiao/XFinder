import Foundation

struct MountedLocation: Identifiable, Equatable, Sendable {
    let url: URL
    var id: String { url.path }
    var name: String { url.lastPathComponent }
}

enum MountedLocations {
    static func load() async -> [MountedLocation] {
        let task = Task.detached(priority: .utility) { () -> [MountedLocation] in
            guard !Task.isCancelled else { return [] }
            let urls = FileManager.default.mountedVolumeURLs(
                includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes])
            return visible(from: urls ?? [])
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    static func visible(from urls: [URL]) -> [MountedLocation] {
        var paths = Set<String>()
        return urls.map(\.standardizedFileURL).compactMap { url -> MountedLocation? in
            guard url.isFileURL, url.deletingLastPathComponent().path == "/Volumes",
                paths.insert(url.path).inserted
            else { return nil }
            return MountedLocation(url: url)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
