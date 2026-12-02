import Foundation
import Testing

@testable import XFinder

@Test func mountedLocationsShowOnlyDistinctPublicMountPoints() {
    let urls = [
        "/",
        "/System/Volumes/Data",
        "/Volumes",
        "/Volumes/T9",
        "/Volumes/T9/",
        "/Volumes/Backup Disk",
        "/Volumes/T9/subfolder",
    ].map { URL(fileURLWithPath: $0, isDirectory: true) }

    #expect(MountedLocations.visible(from: urls).map(\.name) == ["Backup Disk", "T9"])
}
