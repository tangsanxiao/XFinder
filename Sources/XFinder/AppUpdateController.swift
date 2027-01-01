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
    private var checkURL: URL?
    private var checkTask: Task<Void, Never>?
    private var transfer: Task<Void, Never>?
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

    func updater(_ updater: SPUUpdater, mayPerform updateCheck: SPUUpdateCheck) throws {
        checkTask?.cancel()
        checkURL = nil
        guard Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String == UpdateTransport.feed.absoluteString,
            let relay = UpdateRelay(filename: "appcast.xml")
        else { return }
        checkURL = relay.url
        checkTask = Task {
            do { try await relay.serve() } catch { /* Sparkle presents the check failure. */  }
        }
    }

    func feedURLString(for updater: SPUUpdater) -> String? {
        checkURL?.absoluteString
    }

    func updater(_ updater: SPUUpdater, willDownloadUpdate item: SUAppcastItem, with request: NSMutableURLRequest) {
        guard let store, let url = item.fileURL?.absoluteURL, request.url?.absoluteString == url.absoluteString,
            let enclosure = item.propertiesDictionary["enclosure"] as? [String: Any],
            let signature = enclosure["sparkle:edSignature"] as? String,
            let archive = UpdateArchive(
                url: url, build: item.versionString, length: item.contentLength, signature: signature),
            let relay = UpdateRelay(filename: url.lastPathComponent)
        else { return }
        request.url = relay.url
        request.timeoutInterval = 240
        transfer?.cancel()
        let safety = store.lifecycleSafety
        let operation = safety.beginOperation(store.loc("下载应用更新", "Download application update"))
        transfer = Task {
            defer { safety.endOperation(operation) }
            let transport = UpdateTransport(onRetry: { [weak store] attempt in
                await MainActor.run {
                    guard !Task.isCancelled, let store else { return }
                    store.statusMessage = store.loc(
                        "更新下载中断，正在切换入口重试（\(attempt)/5）…",
                        "Update interrupted. Retrying via the alternate source (\(attempt)/5)…")
                }
            })
            do {
                try await relay.serve(
                    transport: transport, archive: archive,
                    directory: URL.cachesDirectory.appendingPathComponent("XFinder/Updates"))
            } catch {
                if !Task.isCancelled, error as? UpdateTransferError != .disconnected {
                    store.statusMessage = store.loc(
                        "更新下载中断，请重新检查更新。", "Update interrupted. Check for updates to retry.")
                }
            }
        }
    }

    // Let Sparkle cancel its client first. Closing the stream in userDidCancelDownload
    // makes URLSession report a truncated download and displays a spurious error alert.
    func updater(_ updater: SPUUpdater, didFinishUpdateCycleFor updateCheck: SPUUpdateCheck, error: Error?) {
        checkURL = nil
        checkTask?.cancel()
        checkTask = nil
        transfer?.cancel()
        transfer = nil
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
