import Foundation
import Testing

@testable import XFinder

@Test func creationNamesStayWithinTheChosenDirectory() {
    for name in ["", "  ", ".", "..", "../escape", "a/b", "a:b", "bad\0name", "a\nb"] {
        #expect(PaneCreationLogic.filename(name, kind: .folder) == nil)
        #expect(PaneCreationLogic.filename(name, kind: .markdown) == nil)
    }
    #expect(PaneCreationLogic.filename(" notes ", kind: .markdown) == "notes.md")
    #expect(PaneCreationLogic.filename("notes.md", kind: .markdown) == "notes.md")
    #expect(PaneCreationLogic.filename("notes.MD", kind: .markdown) == "notes.MD")
    #expect(PaneCreationLogic.filename("project", kind: .folder) == "project")
}

@Test func creationTargetsUseTheClickedEntryNotOtherSelections() {
    let pane = URL(fileURLWithPath: "/fixture/project", isDirectory: true)
    let child = pane.appendingPathComponent("nested", isDirectory: true)
    let file = child.appendingPathComponent("notes.md")
    #expect(PaneCreationLogic.directory(for: file, canBrowseInline: false) == child)
    #expect(PaneCreationLogic.directory(for: child, canBrowseInline: true) == child)
    let package = pane.appendingPathComponent("Example.app", isDirectory: true)
    #expect(PaneCreationLogic.directory(for: package, canBrowseInline: false) == pane)
}

@Test func creationRevealAcrossAllViews() {
    let pane = URL(fileURLWithPath: "/fixture/project", isDirectory: true)
    let child = pane.appendingPathComponent("nested", isDirectory: true)
    let deep = child.appendingPathComponent("deep", isDirectory: true)
    let other = URL(fileURLWithPath: "/fixture/project-other", isDirectory: true)
    for mode in [BrowserViewMode.list, .icons, .columns] {
        #expect(!PaneCreationLogic.needsNavigation(to: pane, from: pane, viewMode: mode))
        #expect(PaneCreationLogic.needsNavigation(to: other, from: pane, viewMode: mode))
    }
    #expect(!PaneCreationLogic.needsNavigation(to: child, from: pane, viewMode: .list))
    #expect(!PaneCreationLogic.needsNavigation(to: deep, from: pane, viewMode: .list))
    #expect(PaneCreationLogic.needsNavigation(to: child, from: pane, viewMode: .icons))
    #expect(!PaneCreationLogic.needsNavigation(to: child, from: pane, viewMode: .columns))
    #expect(PaneCreationLogic.needsNavigation(to: deep, from: pane, viewMode: .columns))
}

@Test func columnSelectionPreservesTheDisplayedParent() {
    let pane = URL(fileURLWithPath: "/fixture/project", isDirectory: true)
    let child = pane.appendingPathComponent("nested", isDirectory: true)
    let file = child.appendingPathComponent("new.md")
    #expect(
        PaneCreationLogic.columnDirectory(
            afterSelecting: child, current: pane, canBrowseInline: true, previous: nil) == child)
    #expect(
        PaneCreationLogic.columnDirectory(
            afterSelecting: file, current: pane, canBrowseInline: false, previous: child) == child)
    #expect(
        PaneCreationLogic.columnDirectory(
            afterSelecting: child.appendingPathComponent("new-folder", isDirectory: true),
            current: pane, canBrowseInline: true, previous: child) == child)
    #expect(
        PaneCreationLogic.columnDirectory(
            afterSelecting: pane.appendingPathComponent("root.md"),
            current: pane, canBrowseInline: false, previous: child) == nil)
}

@Test func markdownCreationCanRequestEditingWithoutBreakingSavedWindows() throws {
    let oldRequest = Data(#"{"path":"/fixture/notes.md"}"#.utf8)
    let decoded = try JSONDecoder().decode(MarkdownWindowRequest.self, from: oldRequest)
    #expect(decoded.startsEditing == nil)
    let request = MarkdownWindowRequest(url: decoded.url, startsEditing: true)
    #expect(Set([request, decoded]).count == 1)
    let roundTrip = try JSONDecoder().decode(MarkdownWindowRequest.self, from: JSONEncoder().encode(request))
    #expect(roundTrip.startsEditing == true)
    #expect(roundTrip.url == decoded.url)
}

@MainActor
@Test func paneCreationKeepsDestinationAcrossFocusChangesAndSupportsUndo() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderCreation-\(UUID())")
    defer { try? FileManager.default.removeItem(at: base) }
    let left = base.appendingPathComponent("left", isDirectory: true)
    let right = base.appendingPathComponent("right", isDirectory: true)
    try FileManager.default.createDirectory(at: left, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: right, withIntermediateDirectories: true)
    let store = WorkspaceStore(supportDirectory: base.appendingPathComponent("support"))
    let leftID = UUID()
    let rightID = UUID()
    store.focusedPaneID = leftID
    let request = PaneCreationRequest(kind: .markdown, directory: left, origin: left)
    store.focusedPaneID = rightID
    let file = try await store.createPaneItem(in: request.directory, named: "notes.md", kind: request.kind)
    #expect(file == left.appendingPathComponent("notes.md"))
    #expect(store.focusedPaneID == rightID)
    #expect(!FileManager.default.fileExists(atPath: right.appendingPathComponent("notes.md").path))
    #expect(try Data(contentsOf: file).isEmpty)
    store.undoLastFileOperation()
    #expect(!FileManager.default.fileExists(atPath: file.path))
    store.redoLastFileOperation()
    #expect(FileManager.default.fileExists(atPath: file.path))

    let folder = try await store.createPaneItem(in: right, named: "nested", kind: .folder)
    #expect(folder.path == right.appendingPathComponent("nested").path)
    store.undoLastFileOperation()
    #expect(!FileManager.default.fileExists(atPath: folder.path))
    store.redoLastFileOperation()
    #expect(FileManager.default.fileExists(atPath: folder.path))
}

@MainActor
@Test func creationCollisionsDoNotOverwriteOrRegisterUndo() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderCollision-\(UUID())")
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    let file = base.appendingPathComponent("existing.md")
    try Data("keep me".utf8).write(to: file)
    let folder = base.appendingPathComponent("existing-folder", isDirectory: true)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    let store = WorkspaceStore(supportDirectory: base.appendingPathComponent("support"))
    for (name, kind) in [("existing.md", PaneCreationKind.markdown), ("existing-folder", .folder)] {
        do {
            _ = try await store.createPaneItem(in: base, named: name, kind: kind)
            Issue.record("Creation must fail on a collision")
        } catch {
            #expect(store.lastError != nil)
            #expect(!store.canUndoFileOperation)
        }
    }
    #expect(try String(contentsOf: file, encoding: .utf8) == "keep me")
    #expect(FileManager.default.fileExists(atPath: folder.path))
}

@Test func concurrentCreationNeverOverwrites() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderConcurrent-\(UUID())")
    defer { try? FileManager.default.removeItem(at: base) }
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    for kind in [PaneCreationKind.folder, .markdown] {
        let successes = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    do {
                        _ = try await PaneCreationService.create(in: base, name: "same", kind: kind)
                        return true
                    } catch { return false }
                }
            }
            var count = 0
            for await success in group where success { count += 1 }
            return count
        }
        #expect(successes == 1)
    }
}
