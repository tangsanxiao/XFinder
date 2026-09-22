import Foundation
import Testing

@testable import XFinder

private func makeTempDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("XFinderDirSize-\(UUID().uuidString)")
}

@Test func allocatedSizeSumsNestedFiles() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let sub = root.appendingPathComponent("sub")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    // Random bytes defeat transparent compression so allocated ≥ logical size.
    try Data((0..<100_000).map { _ in UInt8.random(in: 0...255) }).write(to: root.appendingPathComponent("a.bin"))
    try Data((0..<50_000).map { _ in UInt8.random(in: 0...255) }).write(to: sub.appendingPathComponent("b.bin"))

    let size = DirectorySizeService.allocatedSize(of: root, limits: .unbounded)
    #expect(size?.isApproximate == false)
    #expect((size?.bytes ?? 0) >= 150_000)
}

@Test func allocatedSizeCountsSubdirectoryOnlyFiles() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let sub = root.appendingPathComponent("nested/deeper")
    try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
    try Data(repeating: 0xAB, count: 200_000).write(to: sub.appendingPathComponent("c.bin"))

    let size = DirectorySizeService.allocatedSize(of: root, limits: .unbounded)
    #expect(size?.isApproximate == false)
    #expect((size?.bytes ?? 0) >= 200_000)
}

@Test func allocatedSizeReturnsNilWhenCancelled() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(repeating: 0x01, count: 1_000).write(to: root.appendingPathComponent("a.bin"))

    #expect(DirectorySizeService.allocatedSize(of: root, limits: .unbounded) { true } == nil)
}

@Test func allocatedSizeHandlesMissingDirectory() {
    let missing = FileManager.default.temporaryDirectory.appendingPathComponent(
        "XFinderDirSize-missing-\(UUID().uuidString)")
    #expect(DirectorySizeService.allocatedSize(of: missing) == nil)
}

@Test func recursiveAllocatedSizeRunsOffCaller() async throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(repeating: 0x02, count: 10_000).write(to: root.appendingPathComponent("a.bin"))

    let size = await DirectorySizeService.recursiveAllocatedSize(of: root, limits: .unbounded)
    #expect(size?.isApproximate == false)
    #expect((size?.bytes ?? 0) >= 10_000)
}

@Test func directorySizePolicySkipsHeavyDirectoryNames() {
    #expect(DirectorySizePolicy.shouldSkipDirectory(named: ".git"))
    #expect(DirectorySizePolicy.shouldSkipDirectory(named: "node_modules"))
    #expect(DirectorySizePolicy.shouldSkipDirectory(named: ".build"))
    #expect(DirectorySizePolicy.shouldSkipDirectory(named: "DerivedData"))
    #expect(DirectorySizePolicy.shouldSkipDirectory(named: "Sources") == false)
    #expect(DirectorySizePolicy.shouldSkipDirectory(named: ".github") == false)
}

@Test func allocatedSizeSkipsNodeModulesContents() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let modules = root.appendingPathComponent("node_modules")
    try FileManager.default.createDirectory(at: modules, withIntermediateDirectories: true)
    try Data((0..<80_000).map { _ in UInt8.random(in: 0...255) }).write(to: modules.appendingPathComponent("dep.bin"))
    try Data((0..<20_000).map { _ in UInt8.random(in: 0...255) }).write(to: root.appendingPathComponent("keep.bin"))

    let size = DirectorySizeService.allocatedSize(of: root, limits: .unbounded)
    #expect(size?.isApproximate == true)
    #expect((size?.bytes ?? 0) >= 20_000)
    #expect((size?.bytes ?? .max) < 80_000)
}

@Test func allocatedSizeStopsAtEntryBudget() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    for index in 0..<6 {
        try Data(repeating: 0x11, count: 64).write(to: root.appendingPathComponent("file-\(index).bin"))
    }

    let size = DirectorySizeService.allocatedSize(
        of: root,
        limits: DirectorySizeLimits(maxEntries: 2, maxDuration: 30)
    )
    #expect(size?.isApproximate == true)
}

@Test func allocatedSizeStopsWhenTimeBudgetIsAlreadySpent() throws {
    let root = makeTempDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try Data(repeating: 0x22, count: 32).write(to: root.appendingPathComponent("a.bin"))

    let size = DirectorySizeService.allocatedSize(
        of: root,
        limits: DirectorySizeLimits(maxEntries: 10_000, maxDuration: 0)
    )
    #expect(size == DirectorySizeResult(bytes: 0, isApproximate: true))
}
