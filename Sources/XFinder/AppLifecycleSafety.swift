import AppKit
import Foundation

@MainActor
protocol QuitProtectedDocument: AnyObject {
    var quitDocumentName: String { get }
    var isDirty: Bool { get }
    var isSaving: Bool { get }
    var hasExternalConflict: Bool { get }
    func saveForQuit() async -> Bool
}

struct QuitSafetySnapshot: Equatable {
    let operations: Int
    let savingDocuments: Int
    let conflictedDocuments: Int
    let dirtyDocuments: Int

    var isSafe: Bool {
        operations == 0 && savingDocuments == 0 && conflictedDocuments == 0 && dirtyDocuments == 0
    }

    var canAttemptSave: Bool {
        operations == 0 && savingDocuments == 0 && conflictedDocuments == 0
    }
}

/// Read live state only at a quit/update boundary. No polling or per-keystroke publication.
@MainActor
final class AppLifecycleSafety {
    private struct DocumentReference {
        weak var document: (any QuitProtectedDocument)?
    }

    private var documents: [ObjectIdentifier: DocumentReference] = [:]
    private var operations: [UUID: String] = [:]
    private var isPreparing = false
    var localize: (String, String) -> String = { _, english in english }
    var onBlocked: ((String) -> Void)?

    func register(_ document: any QuitProtectedDocument) {
        documents = documents.filter { $0.value.document != nil }
        documents[ObjectIdentifier(document)] = DocumentReference(document: document)
    }

    func unregister(_ document: any QuitProtectedDocument) {
        documents[ObjectIdentifier(document)] = nil
    }

    @discardableResult
    func beginOperation(_ title: String, id: UUID = UUID()) -> UUID {
        operations[id] = title
        return id
    }

    func endOperation(_ id: UUID) {
        operations[id] = nil
    }

    var snapshot: QuitSafetySnapshot {
        let current = liveDocuments
        return QuitSafetySnapshot(
            operations: operations.count,
            savingDocuments: current.filter(\.isSaving).count,
            conflictedDocuments: current.filter(\.hasExternalConflict).count,
            dirtyDocuments: current.filter(\.isDirty).count
        )
    }

    var blockedMessage: String {
        localize(
            "请先完成文件操作，并保存或处理 Markdown 修改和冲突，再退出或安装更新。",
            "Finish file operations and save or resolve Markdown edits and conflicts before quitting or installing updates."
        )
    }

    private var liveDocuments: [any QuitProtectedDocument] {
        documents.values.compactMap(\.document)
    }

    /// Recheck after every suspension: another window can edit or start work while saving.
    func saveDirtyDocuments() async -> Bool {
        guard snapshot.canAttemptSave else { return false }
        for document in liveDocuments where document.isDirty {
            guard snapshot.canAttemptSave, await document.saveForQuit() else { return false }
        }
        return snapshot.isSafe
    }

    func prepareToQuit(confirm: ((Bool) async -> Bool)? = nil) async -> Bool {
        guard !isPreparing else { return false }
        isPreparing = true
        defer { isPreparing = false }
        if snapshot.isSafe { return true }
        onBlocked?(blockedMessage)
        let canSave = snapshot.canAttemptSave
        let confirmed: Bool
        if let confirm {
            confirmed = await confirm(canSave)
        } else {
            confirmed = await confirmQuitWithSheet(canSave: canSave)
        }
        guard confirmed else { return false }
        let saved = await saveDirtyDocuments()
        if !saved { onBlocked?(blockedMessage) }
        return saved
    }

    private func confirmQuitWithSheet(canSave: Bool) async -> Bool {
        let parent =
            NSApp.keyWindow ?? NSApp.mainWindow
            ?? NSApp.windows.first(where: { $0.isVisible && $0.canBecomeMain })
        guard let window = parent,
            window.attachedSheet == nil, NSApp.modalWindow == nil
        else { return false }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = localize("暂缓退出或更新", "Quit or Update Paused")
        alert.informativeText = blockedMessage
        alert.addButton(withTitle: localize("取消", "Cancel"))
        if canSave {
            alert.addButton(withTitle: localize("保存全部并继续", "Save All and Continue"))
        }
        // A nested runModal loop can starve MainActor completion handlers and hide the alert in full screen.
        return await withCheckedContinuation { continuation in
            alert.beginSheetModal(for: window) { response in
                continuation.resume(returning: canSave && response == .alertSecondButtonReturn)
            }
        }
    }
}

@MainActor
final class XFinderApplicationDelegate: NSObject, NSApplicationDelegate {
    var safety: AppLifecycleSafety?
    private var isAwaitingReply = false

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let safety, !safety.snapshot.isSafe else { return .terminateNow }
        guard !isAwaitingReply else { return .terminateLater }
        isAwaitingReply = true
        Task {
            let ready = await safety.prepareToQuit()
            isAwaitingReply = false
            sender.reply(toApplicationShouldTerminate: ready && safety.snapshot.isSafe)
        }
        return .terminateLater
    }
}
