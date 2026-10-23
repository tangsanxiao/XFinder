import Foundation
import Testing

@testable import XFinder

@MainActor
private final class QuitDocumentFixture: QuitProtectedDocument {
    let quitDocumentName = "fixture.md"
    var isDirty = false
    var isSaving = false
    var hasExternalConflict = false
    var saves = 0
    var onSave: (() async -> Bool)?

    func saveForQuit() async -> Bool {
        saves += 1
        if let onSave { return await onSave() }
        isDirty = false
        return true
    }
}

@MainActor
@Test func quitSafetyTracksNestedOperationsAndReleasesCompletedWork() {
    let safety = AppLifecycleSafety()
    #expect(safety.snapshot.isSafe)
    let first = safety.beginOperation("Copy")
    let second = safety.beginOperation("Compress")
    #expect(safety.snapshot.operations == 2)
    safety.endOperation(first)
    safety.endOperation(first)
    #expect(!safety.snapshot.isSafe)
    safety.endOperation(second)
    #expect(safety.snapshot.isSafe)
}

@MainActor
@Test func quitSafetyReadsLiveDocumentStateWithoutSubscriptions() async {
    let safety = AppLifecycleSafety()
    let document = QuitDocumentFixture()
    safety.register(document)
    safety.register(document)
    document.isDirty = true
    #expect(safety.snapshot.dirtyDocuments == 1)
    #expect(await safety.saveDirtyDocuments())
    #expect(document.saves == 1)
    document.hasExternalConflict = true
    #expect(!safety.snapshot.isSafe)
    #expect(!safety.snapshot.canAttemptSave)
    #expect(await safety.saveDirtyDocuments() == false)
    #expect(document.saves == 1)
    document.hasExternalConflict = false
    document.isSaving = true
    #expect(!safety.snapshot.isSafe)
    #expect(await safety.saveDirtyDocuments() == false)
    safety.unregister(document)
    #expect(safety.snapshot.isSafe)
}

@MainActor
@Test func quitSafetyDoesNotRetainClosedDocuments() {
    let safety = AppLifecycleSafety()
    var document: QuitDocumentFixture? = QuitDocumentFixture()
    document?.isDirty = true
    safety.register(document!)
    #expect(!safety.snapshot.isSafe)
    document = nil
    #expect(safety.snapshot.isSafe)
}

@MainActor
@Test func quitSafetyRechecksOperationsStartedDuringSave() async {
    let safety = AppLifecycleSafety()
    let document = QuitDocumentFixture()
    document.isDirty = true
    document.onSave = {
        document.isDirty = false
        safety.beginOperation("New operation while save suspended")
        return true
    }
    safety.register(document)
    #expect(await safety.saveDirtyDocuments() == false)
    document.onSave = nil
}

@MainActor
@Test func quitSafetyNeverTreatsFailedOrStaleSaveAsSafe() async {
    let safety = AppLifecycleSafety()
    let document = QuitDocumentFixture()
    document.isDirty = true
    document.onSave = { false }
    safety.register(document)
    #expect(await safety.saveDirtyDocuments() == false)
    document.onSave = { true }
    #expect(await safety.saveDirtyDocuments() == false)
    #expect(document.isDirty)
    document.onSave = nil
}

@MainActor
@Test func quitConfirmationCancellationPreservesEditsAndAllowsRetry() async {
    let safety = AppLifecycleSafety()
    let document = QuitDocumentFixture()
    document.isDirty = true
    safety.register(document)
    let cancelled = await safety.prepareToQuit { canSave in
        #expect(canSave)
        return false
    }
    #expect(!cancelled)
    #expect(document.isDirty)
    #expect(document.saves == 0)
    #expect(await safety.prepareToQuit { _ in true })
    #expect(document.saves == 1)
}

@MainActor
@Test func quitConfirmationSuspendsWithoutBlockingOperationCompletionOrDuplicatingPrompt() async {
    let safety = AppLifecycleSafety()
    let operation = safety.beginOperation("Compress")
    let cancelled = await safety.prepareToQuit { canSave in
        #expect(!canSave)
        let repeated = await safety.prepareToQuit { _ in
            Issue.record("A pending confirmation must not be duplicated")
            return true
        }
        #expect(!repeated)
        await Task { @MainActor in safety.endOperation(operation) }.value
        #expect(safety.snapshot.isSafe)
        return false
    }
    #expect(!cancelled)
    #expect(safety.snapshot.isSafe)
    #expect(await safety.prepareToQuit())
}

@MainActor
@Test func quitConfirmationRechecksWorkStartedWhileWaiting() async {
    let safety = AppLifecycleSafety()
    let document = QuitDocumentFixture()
    document.isDirty = true
    safety.register(document)
    let operation = UUID()
    #expect(
        await safety.prepareToQuit { _ in
            await Task.yield()
            safety.beginOperation("New copy", id: operation)
            return true
        } == false)
    #expect(document.isDirty)
    #expect(document.saves == 0)
    safety.endOperation(operation)
    #expect(await safety.prepareToQuit { _ in true })
}

@MainActor
@Test func realMarkdownExternalConflictBlocksQuitWithoutOverwriting() async throws {
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderQuit-\(UUID())")
    try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: base) }
    let url = base.appendingPathComponent("document.md")
    try Data("initial".utf8).write(to: url)
    let document = MarkdownDocumentController(url: url)
    let safety = AppLifecycleSafety()
    safety.register(document)
    await document.load()
    document.updateSource("my unsaved changes")
    try Data("external changes".utf8).write(to: url, options: .atomic)
    #expect(await safety.saveDirtyDocuments() == false)
    #expect(document.isDirty)
    #expect(document.hasExternalConflict)
    #expect(try String(contentsOf: url, encoding: .utf8) == "external changes")
    #expect(!safety.snapshot.isSafe)
    await document.load(discardingChanges: true)
    #expect(safety.snapshot.isSafe)
}

@Test func updaterConfigurationRejectsDevelopmentAndUntrustedFeeds() {
    let app = URL(fileURLWithPath: "/Applications/XFinder.app")
    var info: [String: Any] = [
        "XFINDERUpdatesEnabled": true,
        "SUFeedURL": "https://github.com/tangsanxiao/XFinder/releases/latest/download/appcast.xml",
        "SUPublicEDKey": Data(repeating: 7, count: 32).base64EncodedString(),
    ]
    #expect(UpdateConfiguration.isEnabled(info: info, bundleURL: app))
    #expect(!UpdateConfiguration.isEnabled(info: info, bundleURL: URL(fileURLWithPath: "/tmp/XFinder")))
    for invalid in ["http://example.com/feed", "file:///tmp/feed", "https://user:password@example.com/feed", ""] {
        info["SUFeedURL"] = invalid
        #expect(!UpdateConfiguration.isEnabled(info: info, bundleURL: app))
    }
    info["SUFeedURL"] = "https://example.com/feed"
    info["SUPublicEDKey"] = "not a key"
    #expect(!UpdateConfiguration.isEnabled(info: info, bundleURL: app))
    info["SUPublicEDKey"] = Data(repeating: 7, count: 32).base64EncodedString()
    info["XFINDERUpdatesEnabled"] = false
    #expect(!UpdateConfiguration.isEnabled(info: info, bundleURL: app))
}

@MainActor
@Test func realCompressionBlocksQuitUntilProcessCompletion() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderQuitZip-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkspaceStore(supportDirectory: root.appendingPathComponent("support"))
    let source = root.appendingPathComponent("source.txt")
    try Data(repeating: 65, count: 1_048_576).write(to: source)

    let archive = store.compress([source], relativeTo: root, archiveName: "Result", into: root)
    #expect(archive != nil)
    #expect(store.lifecycleSafety.snapshot.operations == 1)
    #expect(!store.lifecycleSafety.snapshot.isSafe)
    #expect(await store.lifecycleSafety.saveDirtyDocuments() == false)

    let deadline = ContinuousClock.now + .seconds(10)
    while !store.lifecycleSafety.snapshot.isSafe && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(store.lifecycleSafety.snapshot.isSafe)
    #expect(store.fileTasks.isEmpty)
    #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("Result.zip").path))
}

@MainActor
@Test func failedCreationReleasesQuitProtection() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderQuitCreate-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkspaceStore(supportDirectory: root.appendingPathComponent("support"))
    do {
        _ = try await store.createPaneItem(
            in: root.appendingPathComponent("missing"), named: "note.md", kind: .markdown)
        Issue.record("Creation should fail for a missing directory")
    } catch {
        #expect(store.lifecycleSafety.snapshot.isSafe)
        #expect(store.lastError != nil)
    }
}

@MainActor
@Test func quitSafetyRechecksDocumentsRegisteredDuringSave() async {
    let safety = AppLifecycleSafety()
    let original = QuitDocumentFixture()
    let newlyEdited = QuitDocumentFixture()
    original.isDirty = true
    safety.register(original)
    original.onSave = {
        await Task.yield()
        original.isDirty = false
        newlyEdited.isDirty = true
        safety.register(newlyEdited)
        return true
    }
    #expect(await safety.saveDirtyDocuments() == false)
    #expect(newlyEdited.isDirty)
    #expect(newlyEdited.saves == 0)
    original.onSave = nil
    #expect(await safety.saveDirtyDocuments())
    #expect(newlyEdited.saves == 1)
}

@MainActor
@Test func realEmptyMarkdownSavesBeforeQuitBecomesSafe() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderQuitEmpty-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let url = root.appendingPathComponent("empty.md")
    try Data().write(to: url)
    let document = MarkdownDocumentController(url: url)
    let safety = AppLifecycleSafety()
    safety.register(document)
    await document.load()
    #expect(document.phase == .ready)
    document.updateSource("# Saved before updating\n")
    #expect(!safety.snapshot.isSafe)
    #expect(await safety.saveDirtyDocuments())
    #expect(try String(contentsOf: url, encoding: .utf8) == "# Saved before updating\n")
    #expect(safety.snapshot.isSafe)
}

@MainActor
@Test func cancelledCompressionRetainsProtectionUntilTermination() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderQuitCancel-\(UUID())")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkspaceStore(supportDirectory: root.appendingPathComponent("support"))
    let source = root.appendingPathComponent("source.txt")
    try Data(repeating: 65, count: 4_194_304).write(to: source)
    #expect(store.compress([source], relativeTo: root, archiveName: "Cancelled", into: root) != nil)
    let task = try #require(store.fileTasks.first)
    store.cancelFileTask(id: task.id)

    // Cancellation requests termination; the completion handler must release protection.
    #expect(store.lifecycleSafety.snapshot.operations == 1)
    let deadline = ContinuousClock.now + .seconds(10)
    while !store.lifecycleSafety.snapshot.isSafe && ContinuousClock.now < deadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    #expect(store.lifecycleSafety.snapshot.isSafe)
    #expect(store.fileTasks.isEmpty)
    #expect(FileManager.default.fileExists(atPath: source.path))
}

@MainActor
@Test func updateRestartWaitsForSettingsDismissalAndPreservesRetry() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderRestart-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkspaceStore(supportDirectory: root)
    var dismissed = false
    var installs = 0
    let updater = AppUpdateController(store: store) {
        #expect(!store.isSettingsPresented)
        return dismissed
    }
    updater.postponeInstallation { installs += 1 }
    #expect(store.isSettingsPresented)
    await updater.preparePendingInstallation()
    #expect(installs == 0)
    #expect(updater.hasPendingRestart)
    dismissed = true
    await updater.preparePendingInstallation()
    #expect(installs == 1)
    #expect(!updater.hasPendingRestart)
    await updater.preparePendingInstallation()
    #expect(installs == 1)
}

@MainActor
@Test func updateRestartRechecksSafetyAfterPresentationDismissal() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderRestartRace-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkspaceStore(supportDirectory: root)
    let document = QuitDocumentFixture()
    store.lifecycleSafety.register(document)
    var installs = 0
    var dismissals = 0
    let updater = AppUpdateController(store: store) {
        await Task.yield()
        dismissals += 1
        if dismissals == 2 { document.isDirty = true }
        return true
    }
    updater.postponeInstallation { installs += 1 }
    await updater.preparePendingInstallation()
    #expect(installs == 0)
    #expect(updater.hasPendingRestart)
    #expect(!updater.isPreparingRestart)
}

@MainActor
@Test func updateRestartDismissesSettingsBeforePreparingDirtyDocuments() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderRestartOrder-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkspaceStore(supportDirectory: root)
    let document = QuitDocumentFixture()
    document.isDirty = true
    store.lifecycleSafety.register(document)
    var dismissals = 0
    var installs = 0
    let updater = AppUpdateController(store: store) {
        #expect(!store.isSettingsPresented)
        dismissals += 1
        // Model an autosave completing while the settings sheet is being dismissed.
        document.isDirty = false
        return true
    }
    updater.postponeInstallation { installs += 1 }
    await updater.preparePendingInstallation()
    #expect(dismissals == 2)
    #expect(installs == 1)
}

@MainActor
@Test func updateRestartDoesNotConsumeCallbackWhileErrorIsPending() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("XFinderRestartError-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let store = WorkspaceStore(supportDirectory: root)
    var installs = 0
    let updater = AppUpdateController(store: store, waitForPresentationDismissal: { true })
    updater.postponeInstallation { installs += 1 }
    store.lastError = "Fixture save failure"
    await updater.preparePendingInstallation()
    #expect(installs == 0)
    #expect(updater.hasPendingRestart)
    store.lastError = nil
    await updater.preparePendingInstallation()
    #expect(installs == 1)
}
