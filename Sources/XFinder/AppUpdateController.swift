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

    init(store: WorkspaceStore) {
        self.store = store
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
        guard !isPreparingRestart, let store, pendingInstall != nil else { return }
        isPreparingRestart = true
        Task {
            defer { isPreparingRestart = false }
            guard await store.lifecycleSafety.prepareToQuit(), store.lifecycleSafety.snapshot.isSafe else { return }
            let install = pendingInstall
            pendingInstall = nil
            hasPendingRestart = false
            install?()
        }
    }

    func updater(
        _ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
        untilInvokingBlock installHandler: @escaping () -> Void
    ) -> Bool {
        guard let store, !store.lifecycleSafety.snapshot.isSafe else { return false }
        pendingInstall = installHandler
        hasPendingRestart = true
        store.statusMessage = store.lifecycleSafety.blockedMessage
        store.isSettingsPresented = true
        return true
    }

    func updater(_ updater: SPUUpdater, didAbortWithError error: any Error) {
        pendingInstall = nil
        hasPendingRestart = false
        // Sparkle owns user-initiated error presentation; keep background failures non-modal.
        store?.statusMessage = error.localizedDescription
    }
}
