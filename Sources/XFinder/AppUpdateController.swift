import AppKit
import Combine
import Foundation
import Sparkle

/// One updater per application, not per window or pane.
@MainActor
final class AppUpdateController: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false
    @Published private(set) var automaticallyChecks = false
    @Published private(set) var automaticallyDownloads = false
    @Published private(set) var hasPendingRestart = false
    @Published private(set) var isPreparingRestart = false
    @Published private(set) var isEnabled = false

    private weak var store: WorkspaceStore?
    private var controller: SPUStandardUpdaterController?
    private var observations: Set<AnyCancellable> = []
    private var pendingInstall: (() -> Void)?
    private var didStart = false
    private let waitForPresentationDismissal: @MainActor () async -> Bool

    init(
        store: WorkspaceStore,
        waitForPresentationDismissal: @escaping @MainActor () async -> Bool = {
            await AppUpdateController.waitForModalPresentationToEnd()
        }
    ) {
        self.store = store
        self.waitForPresentationDismissal = waitForPresentationDismissal
        super.init()
    }

    func startIfNeeded() {
        guard !didStart else { return }
        didStart = true
        guard UpdateConfiguration.isEnabled(info: Bundle.main.infoDictionary ?? [:], bundleURL: Bundle.main.bundleURL)
        else { return }
        let controller = SPUStandardUpdaterController(
            startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        self.controller = controller
        let updater = controller.updater
        updater.publisher(for: \.canCheckForUpdates).sink { [weak self] in self?.canCheckForUpdates = $0 }
            .store(in: &observations)
        updater.publisher(for: \.automaticallyChecksForUpdates).sink { [weak self] in self?.automaticallyChecks = $0 }
            .store(in: &observations)
        updater.publisher(for: \.automaticallyDownloadsUpdates).sink { [weak self] in self?.automaticallyDownloads = $0
        }
        .store(in: &observations)
        do {
            try updater.start()
            isEnabled = true
        } catch {
            store?.lastError = error.localizedDescription
        }
    }

    func checkForUpdates() {
        guard canCheckForUpdates else { return }
        controller?.checkForUpdates(nil)
    }

    func setAutomaticChecks(_ value: Bool) {
        controller?.updater.automaticallyChecksForUpdates = value
    }

    func setAutomaticDownloads(_ value: Bool) {
        controller?.updater.automaticallyDownloadsUpdates = value
    }

    func resumeInstallation() {
        Task { await preparePendingInstallation() }
    }

    func preparePendingInstallation() async {
        guard !isPreparingRestart, let store, pendingInstall != nil else { return }
        isPreparingRestart = true
        defer { isPreparingRestart = false }
        store.isSettingsPresented = false
        guard await waitForPresentationDismissal(), store.lastError == nil else {
            reportPendingPresentation(in: store)
            return
        }
        guard await store.lifecycleSafety.prepareToQuit(), store.lifecycleSafety.snapshot.isSafe else { return }
        guard await waitForPresentationDismissal(), store.lastError == nil, store.lifecycleSafety.snapshot.isSafe else {
            reportPendingPresentation(in: store)
            return
        }
        let install = pendingInstall
        pendingInstall = nil
        hasPendingRestart = false
        install?()
    }

    private func reportPendingPresentation(in store: WorkspaceStore) {
        store.statusMessage = store.loc(
            "请关闭提示窗口并处理未保存内容，再从 XFinder 菜单继续安装更新。",
            "Dismiss open dialogs and resolve unsaved changes, then resume installation from the XFinder menu.")
    }

    // Only during an explicit install: AppKit rejects quit events while a sheet is attached.
    static func waitForModalPresentationToEnd() async -> Bool {
        for _ in 0..<100 {
            guard !Task.isCancelled else { return false }
            if !hasModalPresentation { return true }
            do { try await Task.sleep(for: .milliseconds(20)) } catch { return false }
        }
        return false
    }

    private static var hasModalPresentation: Bool {
        NSApplication.shared.modalWindow != nil
            || NSApplication.shared.windows.contains { $0.attachedSheet != nil || $0.sheetParent != nil }
    }

    func postponeInstallation(_ installHandler: @escaping () -> Void) {
        guard let store else { return }
        pendingInstall = installHandler
        hasPendingRestart = true
        store.statusMessage = store.lifecycleSafety.blockedMessage
        store.isSettingsPresented = true
    }

    func updater(
        _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        guard let store else { return false }
        let safe = store.lifecycleSafety.snapshot.isSafe
        guard !safe || store.isSettingsPresented || store.lastError != nil || Self.hasModalPresentation else {
            return false
        }
        postponeInstallation(installHandler)
        if safe && store.lastError == nil { resumeInstallation() }
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        pendingInstall = nil
        hasPendingRestart = false
        // Sparkle owns user-initiated error presentation; keep background failures non-modal.
        store?.statusMessage = error.localizedDescription
    }
}
