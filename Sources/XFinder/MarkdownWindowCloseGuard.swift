import AppKit
import SwiftUI

/// Preserve SwiftUI's window delegate while intercepting a close that would lose edits.
struct MarkdownWindowCloseGuard: NSViewRepresentable {
    let document: any QuitProtectedDocument
    let safety: AppLifecycleSafety

    func makeCoordinator() -> Coordinator { Coordinator(document: document, safety: safety) }

    func makeNSView(context: Context) -> WindowProbe {
        let view = WindowProbe()
        view.onWindow = { [weak coordinator = context.coordinator] window in coordinator?.attach(to: window) }
        return view
    }

    func updateNSView(_ nsView: WindowProbe, context: Context) {
        context.coordinator.attach(to: nsView.window)
    }

    static func dismantleNSView(_ nsView: WindowProbe, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class WindowProbe: NSView {
        var onWindow: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSWindowDelegate {
        // Only unwrapped synchronously on the main thread for Objective-C forwarding.
        private struct ForwardingTarget: @unchecked Sendable {
            let value: Any?
        }

        private let document: any QuitProtectedDocument
        private let safety: AppLifecycleSafety
        private weak var window: NSWindow?
        private weak var original: (any NSWindowDelegate)?
        private var isPrompting = false

        init(document: any QuitProtectedDocument, safety: AppLifecycleSafety) {
            self.document = document
            self.safety = safety
        }

        func attach(to window: NSWindow?) {
            if self.window === window, window?.delegate === self { return }
            detach()
            guard let window else { return }
            self.window = window
            original = window.delegate
            window.delegate = self
        }

        func detach() {
            if window?.delegate === self { window?.delegate = original }
            window = nil
            original = nil
        }

        override func responds(to selector: Selector!) -> Bool {
            if super.responds(to: selector) { return true }
            guard Thread.isMainThread else { return false }
            return MainActor.assumeIsolated { original?.responds(to: selector) ?? false }
        }

        override func forwardingTarget(for selector: Selector!) -> Any? {
            guard Thread.isMainThread else { return super.forwardingTarget(for: selector) }
            return MainActor.assumeIsolated {
                ForwardingTarget(value: original?.responds(to: selector) == true ? original : nil)
            }.value ?? super.forwardingTarget(for: selector)
        }

        func windowShouldClose(_ sender: NSWindow) -> Bool {
            guard document.isDirty || document.isSaving || document.hasExternalConflict else {
                return original?.windowShouldClose?(sender) ?? true
            }
            guard !isPrompting else { return false }
            isPrompting = true
            Task {
                defer { isPrompting = false }
                let alert = NSAlert()
                alert.messageText = safety.localize("保留 Markdown 修改", "Keep Markdown Changes")
                alert.informativeText = document.quitDocumentName
                alert.addButton(withTitle: safety.localize("取消", "Cancel"))
                if !document.isSaving && !document.hasExternalConflict {
                    alert.addButton(withTitle: safety.localize("保存并关闭", "Save and Close"))
                }
                let response = await alert.beginSheetModal(for: sender)
                guard response == .alertSecondButtonReturn, await document.saveForQuit(),
                    !document.isDirty, !document.isSaving, !document.hasExternalConflict
                else { return }
                sender.performClose(nil)
            }
            return false
        }
    }
}
