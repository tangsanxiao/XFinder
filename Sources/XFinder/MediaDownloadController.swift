import Combine
import Foundation

@MainActor
protocol MediaContext: AnyObject {
    var lifecycleSafety: AppLifecycleSafety { get }
    var statusMessage: String { get set }
    var lastError: String? { get set }
    var fileOperationRevision: Int { get set }
    func loc(_ zh: String, _ en: String) -> String
}

extension WorkspaceStore: MediaContext {}

@MainActor
final class MediaDownloadController: ObservableObject {
    enum ControlState { case active, pausing, paused, resuming, skipping, cancelling }

    @Published var link = "" {
        didSet {
            batch = MediaDownloadBatch(link)
            if !running && items.count == 1 && pending == nil { items = [] }
        }
    }
    private(set) var batch = MediaDownloadBatch("")
    @Published var selection = MediaSelection()
    @Published var destination: URL?
    @Published private(set) var tools: MediaTools?
    @Published private(set) var checking = false
    @Published private(set) var running = false
    @Published private(set) var controlState: ControlState = .active
    var cancelling: Bool { controlState == .cancelling }
    var paused: Bool { controlState == .paused }
    var saving: Bool { currentIndex.map { items[$0].pending != nil } ?? false }
    var canSkip: Bool {
        items.count > 1 && (job != nil || retryWait != nil) && !saving && (controlState == .active || paused)
    }
    var canTogglePause: Bool {
        job != nil && !saving && (paused || (controlState == .active && progress != nil && progress?.fraction != 1))
    }
    @Published private(set) var progress: MediaProgress? {
        didSet { if let progress, let currentIndex { onProgress?(currentIndex, progress) } }
    }
    var onProgress: ((Int, MediaProgress) -> Void)?
    private(set) var worker: Task<Void, Never>?
    private var scheduled: [Int] = []
    private var submission: Task<Void, Error>?
    private var bridge: MediaSocket?
    private var startingBridge = false
    @Published private(set) var items: [MediaQueueItem] = [] {
        didSet { summary = MediaQueueSummary(items) }
    }
    private(set) var summary = MediaQueueSummary([])
    @Published private(set) var currentIndex: Int?
    private var single: MediaQueueItem? { items.count == 1 ? items.first : nil }
    var result: URL? { single?.result }
    var failure: MediaDownloadError? { single?.failure }
    var pending: PendingMediaSave? { single?.pending }
    var wasCancelled: Bool {
        if case .cancelled = single?.state { return true }
        return false
    }
    var completedCount: Int { summary.completed }
    var hasRemaining: Bool { summary.processed < summary.total }
    private var job: MediaDownloadJob?
    private static let customPathKey = "media.ytdlpPath"
    private let disk: MediaQueueDisk?
    private var loaded = false
    private var savedSelection: MediaSelection?
    @Published private(set) var loading = false
    @Published private(set) var recoveryError: String?
    @Published var stopAfterCurrent = false
    @Published private(set) var diagnostics: [MediaDiagnostic] = [] {
        didSet { tasksWithFailures = Set(diagnostics.compactMap { $0.error == nil ? nil : $0.taskID }) }
    }
    private(set) var tasksWithFailures: Set<UUID> = []
    @Published private(set) var space: MediaSpace?
    @Published private(set) var retrySeconds: Int?
    private var retryWait: Task<Void, Never>?
    private var processFailure: MediaProcessFailure?
    private let readSpace: @Sendable (URL) -> MediaSpace?
    private let retryDelays: [Int]

    init(
        directory: URL? = nil, readSpace: @escaping @Sendable (URL) -> MediaSpace? = MediaSpace.read,
        retryDelays: [Int] = [3, 10]
    ) {
        disk = directory.map { MediaQueueDisk(directory: $0) }
        self.readSpace = readSpace
        self.retryDelays = retryDelays
    }

    func refreshSpace() async {
        guard let destination else { return }
        let current = await Task.detached(priority: .utility) { [readSpace] in readSpace(destination) }.value
        if !Task.isCancelled && self.destination == destination && !running { space = current }
    }

    func restore(store: any MediaContext) async {
        guard let disk, !loading, !loaded, !running else { return }
        loading = true
        defer { loading = false }
        do {
            let snapshot = try await disk.restore()
            diagnostics = await disk.diagnostics
            loaded = snapshot?.legacyPID == nil
            recoveryError = loaded ? nil : Self.diskMessage(MediaQueueDisk.Problem.legacyRunning, store: store)
            guard let snapshot else { return }
            destination = snapshot.destination
            selection = snapshot.selection
            savedSelection = selection
            link = snapshot.items.map(\.link).joined(separator: "\n")
            items = snapshot.items
            store.statusMessage = store.loc("已恢复下载队列", "Download queue restored")
        } catch {
            recoveryError = Self.diskMessage(error, store: store)
            store.lastError = recoveryError
        }
    }

    private static func diskMessage(_ error: Error, store: any MediaContext) -> String {
        switch error {
        case MediaQueueDisk.Problem.legacyRunning:
            return store.loc(
                "原版仍在运行。请在原队列结束并退出原版后重新检查。", "The previous app is running. Recheck after it finishes and quits.")
        case MediaQueueDisk.Problem.busy:
            return store.loc("另一实例正在使用队列。", "Another instance owns the queue.")
        default:
            return store.loc("无法读写下载队列，已停止以保护进度。", "Cannot read or write the queue. Stopped to protect progress.")
        }
    }

    func prepare(in directory: URL?, explicit: Bool = false) {
        guard !running, !loading, recoveryError == nil, !items.contains(where: { $0.pending != nil }) else { return }
        if explicit && !items.isEmpty && completedCount == items.count { reset() }
        guard items.count <= 1 else { return }
        if explicit || destination == nil || (link.isEmpty && result == nil && failure == nil) {
            destination = directory ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        }
    }

    func checkTools(customPath: String? = nil) {
        guard !checking, !running else { return }
        checking = true
        let path = customPath ?? UserDefaults.standard.string(forKey: Self.customPathKey)
        Task {
            let found = await Task.detached(priority: .utility) {
                MediaTools.discover(customPath: path) ?? (path == nil ? nil : MediaTools.discover(customPath: nil))
            }.value
            if let customPath, found?.executable.path == customPath {
                UserDefaults.standard.set(customPath, forKey: Self.customPathKey)
            }
            tools = found
            checking = false
        }
    }

    func reset(store: (any MediaContext)? = nil) {
        guard !running else { return }
        link = ""
        selection = MediaSelection()
        items = []
        progress = nil
        savedSelection = nil
        guard let disk, let store else { return }
        let operation = store.lifecycleSafety.beginOperation("Clear media queue")
        loading = true
        Task {
            defer {
                loading = false
                store.lifecycleSafety.endOperation(operation)
            }
            do { try await disk.save(nil) } catch { store.lastError = Self.diskMessage(error, store: store) }
        }
    }

    func start(store: any MediaContext, using tools: MediaTools?) {
        guard !running, !loading, recoveryError == nil, destination != nil, batch.isValid, items.count <= 1,
            result == nil
        else { return }
        if pending == nil {
            guard tools != nil else { return }
            if single?.link != batch.links.first || savedSelection?.kind != selection.kind
                || (selection.kind == .video && savedSelection?.resolution != selection.resolution)
            {
                items = batch.links.enumerated().map { MediaQueueItem(id: $0.offset, link: $0.element) }
            }
        }
        run(Array(items.indices), store: store, tools: tools)
    }

    func retry(_ index: Int? = nil, store: any MediaContext, using tools: MediaTools?) {
        guard !running, !loading, recoveryError == nil else { return }
        let remaining = items.indices.filter { i in
            if index == nil, case .skipped = items[i].state { return false }
            if index == nil, hasRemaining, let failure = items[i].failure,
                failure != .lowSpace && failure != .diskFull
            {
                return false
            }
            return (index == nil || index == i) && items[i].result == nil
        }
        run(remaining, store: store, tools: tools)
    }

    private func run(_ indices: [Int], store: any MediaContext, tools: MediaTools?, prepared: Bool = false) {
        guard let destination, !indices.isEmpty, tools != nil || indices.allSatisfy({ items[$0].pending != nil })
        else { return }
        let options = selection
        savedSelection = options
        loaded = true
        var queued = items
        for i in indices {
            if queued[i].pending == nil && !prepared { queued[i].state = .waiting }
            if queued[i].diagnosticID == nil { queued[i].diagnosticID = UUID() }
            if disk == nil && queued[i].staging == nil {
                queued[i].staging = destination.appendingPathComponent(
                    MediaDownload.stagingPrefix + UUID().uuidString, isDirectory: true)
            }
        }
        items = queued
        scheduled = indices
        running = true
        progress = nil
        let operation = store.lifecycleSafety.beginOperation("Media download")
        store.statusMessage =
            indices.allSatisfy { items[$0].pending != nil }
            ? store.loc("正在保存…", "Saving…") : store.loc("正在下载媒体…", "Downloading media…")
        worker = Task {
            defer {
                worker = nil
                scheduled = []
                job = nil
                currentIndex = nil
                running = false
                controlState = .active
                stopAfterCurrent = false
                store.lifecycleSafety.endOperation(operation)
            }
            @MainActor func snapshot() -> MediaQueueSnapshot {
                MediaQueueSnapshot(items: items, destination: destination, selection: options)
            }
            if let disk, !prepared {
                do { items = try await disk.begin(snapshot(), indices: indices) } catch {
                    store.lastError = Self.diskMessage(error, store: store)
                    return
                }
            }
            var offset = 0
            while offset < scheduled.count {
                let i = scheduled[offset]
                defer { offset += 1 }
                if cancelling {
                    var stopped = items
                    for j in scheduled[offset...] where stopped[j].pending == nil && stopped[j].result == nil {
                        stopped[j].state = .cancelled
                    }
                    items = stopped
                    do { try await disk?.save(snapshot()) } catch {
                        store.lastError = Self.diskMessage(error, store: store)
                    }
                    break
                }
                guard items[i].result == nil else { continue }
                currentIndex = i
                progress = nil
                let state: MediaQueueItem.State
                do {
                    state = try await attempts(i, destination: destination, tools: tools, options: options)
                    // A concurrent enqueue persists the new tail first. Never overwrite it with an older snapshot.
                    _ = try? await submission?.value
                } catch {
                    store.lastError = Self.diskMessage(error, store: store)
                    return
                }
                if controlState == .skipping, case .cancelled = state {
                    items[i].state = .skipped
                } else {
                    items[i].state = state
                }
                if !cancelling { controlState = .active }
                if case .completed = state {
                    items[i].checkpoint = nil
                    items[i].staging = nil
                    store.fileOperationRevision += 1
                } else if let progress {
                    items[i].checkpoint = progress
                }
                currentIndex = nil
                let event = record(i, state: items[i].state)
                do { try await disk?.save(snapshot(), finished: i, event: event) } catch {
                    store.lastError = Self.diskMessage(error, store: store)
                    return
                }
                if items[i].failure == .lowSpace || items[i].failure == .diskFull {
                    store.lastError = items[i].failure?.message(store)
                    return
                }
                if stopAfterCurrent { break }
            }
            if items.count > 1 {
                let count = "\(completedCount)/\(items.count)"
                store.statusMessage =
                    cancelling || stopAfterCurrent
                    ? store.loc("下载已停止，已完成 \(count)", "Queue stopped, \(count) completed")
                    : store.loc("媒体下载：已完成 \(count)", "Media downloads: \(count) completed")
            } else if let file = result {
                link = ""
                store.statusMessage = store.loc("已下载", "Downloaded") + ": " + file.lastPathComponent
            } else if let failure {
                store.statusMessage = failure.message(store)
            } else {
                store.statusMessage = store.loc("已取消下载", "Download cancelled")
            }
        }
    }

    private var attempt = 1

    private func attempts(
        _ i: Int, destination: URL, tools: MediaTools?, options: MediaSelection
    )
        async throws -> MediaQueueItem.State
    {
        attempt = 1
        while true {
            processFailure = nil
            let stage = items[i].pending == nil ? items[i].staging?.deletingLastPathComponent() : nil
            space = await Task.detached(priority: .utility) { [readSpace] in
                let target = readSpace(destination)
                guard let stage, stage.standardizedFileURL.path != destination.standardizedFileURL.path,
                    let other = readSpace(stage)
                else { return target }
                return [target, other].compactMap { $0 }.min { $0.available < $1.available }
            }.value
            if cancelling || controlState == .skipping { return .cancelled }
            if space?.critical == true {
                if let pending = items[i].pending {
                    return .retained(PendingMediaSave(file: pending.file, staging: pending.staging, reason: .lowSpace))
                }
                return .failed(.lowSpace)
            }
            let state = await execute(items[i], destination: destination, tools: tools, options: options)
            guard case .failed(.network) = state, let failure = processFailure,
                failure.stage != .processing, attempt <= retryDelays.count,
                !cancelling, controlState == .active
            else { return state }
            let event = record(i, state: state)
            if let progress { items[i].checkpoint = progress }
            let delay = retryDelays[attempt - 1]
            retrySeconds = delay
            let wait = Task<Void, Never> { try? await Task.sleep(for: .seconds(delay)) }
            retryWait = wait
            do {
                _ = try? await submission?.value
                try await disk?.save(
                    MediaQueueSnapshot(items: items, destination: destination, selection: options), event: event)
            } catch {
                wait.cancel()
                retryWait = nil
                retrySeconds = nil
                throw error
            }
            await wait.value
            retryWait = nil
            retrySeconds = nil
            if cancelling || controlState == .skipping { return .cancelled }
            attempt += 1
            progress = nil
        }
    }

    private func record(_ i: Int, state: MediaQueueItem.State) -> MediaDiagnostic {
        let outcome: MediaDiagnostic.Outcome
        var reason: MediaDownloadError?
        var stage = processFailure?.stage ?? .preflight
        switch state {
        case .completed:
            outcome = .saved
            stage = .saving
        case .retained(let file):
            outcome = .retained
            reason = file.reason
            stage = .saving
        case .failed(let problem):
            outcome = .failed
            reason = problem
            if problem == .invalidOutput { stage = .processing }
        case .cancelled, .waiting: outcome = .stopped
        case .skipped: outcome = .skipped
        }
        let event = MediaDiagnostic(
            taskID: items[i].diagnosticID ?? UUID(), site: .init(link: items[i].link), number: i + 1, attempt: attempt,
            stage: stage, outcome: outcome, error: reason, cause: processFailure?.cause,
            httpStatus: processFailure?.status,
            exitCode: processFailure?.exitCode,
            bytes: progress?.downloadedBytes ?? items[i].checkpoint?.downloadedBytes,
            freeBytes: space?.available)
        diagnostics = Array((diagnostics + [event]).suffix(MediaDiagnostic.limit))
        return event
    }

    private func execute(
        _ item: MediaQueueItem, destination: URL, tools: MediaTools?, options: MediaSelection
    )
        async -> MediaQueueItem.State
    {
        let task = MediaDownloadJob()
        job = task
        defer { job = nil }
        let report: @Sendable (MediaProgress) -> Void = { [weak self] update in
            Task { @MainActor in
                guard let self, self.job === task, self.controlState == .active else { return }
                self.progress = update
            }
        }
        do {
            let file = try await Task.detached(priority: .utility) {
                if let retry = item.pending {
                    return try task.save(file: retry.file, staging: retry.staging, destination: destination)
                }
                guard let tools else { throw MediaDownloadError.missingTool }
                return try task.run(
                    input: item.link, destination: destination, tools: tools, selection: options, staging: item.staging,
                    progress: report)
            }.value
            return .completed(file)
        } catch let retained as PendingMediaSave {
            return .retained(retained)
        } catch let error as MediaProcessFailure {
            processFailure = error
            return .failed(error.reason)
        } catch is CancellationError {
            return .cancelled
        } catch {
            return .failed(error as? MediaDownloadError ?? .failed)
        }
    }

    func togglePause(store: any MediaContext) {
        guard canTogglePause, let job else { return }
        let target = !paused
        controlState = target ? .pausing : .resuming
        Task { await changePause(target, job: job, store: store) }
    }

    private func changePause(_ target: Bool, job: MediaDownloadJob, store: any MediaContext) async {
        let changed = await job.setPaused(target)
        guard self.job === job, controlState == (target ? .pausing : .resuming) else { return }
        if changed {
            controlState = target ? .paused : .active
            store.statusMessage =
                target ? store.loc("下载已暂停", "Download paused") : store.loc("已继续下载", "Download resumed")
        } else {
            controlState = target ? .active : .paused
            store.lastError = store.loc("无法更改当前下载的暂停状态。", "Cannot change the pause state of this download.")
        }
    }

    func skip() {
        guard canSkip else { return }
        controlState = .skipping
        retryWait?.cancel()
        job?.cancel()
    }

    func cancel() {
        guard running, !cancelling else { return }
        controlState = .cancelling
        retryWait?.cancel()
        job?.cancel()
    }
}

extension MediaDownloadController {
    func startBridge(store: WorkspaceStore, show: @escaping @MainActor @Sendable () -> Void) async {
        guard !startingBridge, bridge == nil else { return }
        startingBridge = true
        defer { startingBridge = false }
        let handler: MediaSocket.Handler = { [weak store] command in
            guard let store else { return MediaReply(event: "error", error: .appNotRunning) }
            let controller = store.mediaDownloads
            var tools = controller.tools
            if tools == nil && [.enqueue, .retry, .resume].contains(command.action) {
                tools = await Task.detached { MediaTools.discover(customPath: nil) }.value
            }
            let result = await controller.handle(command, store: store, using: tools)
            if result.error == nil && command.action == .enqueue { show() }
            return result
        }
        do {
            bridge = try await Task.detached(priority: .utility) {
                try MediaSocket(standalone: false, handler: handler)
            }.value
        } catch {
            store.statusMessage = store.loc("命令行下载接口不可用", "Media CLI unavailable")
        }
    }

    func control(_ action: MediaCommand.Action, store: any MediaContext, using tools: MediaTools?) async throws {
        guard !loading, recoveryError == nil else { throw MediaCommandError.busy }
        switch action {
        case .pause where !running: throw MediaCommandError.notRunning
        case .pause where running, .resume where running:
            let target = action == .pause
            if paused == target, paused || controlState == .active { return }
            guard canTogglePause, let job else { throw MediaCommandError.busy }
            controlState = target ? .pausing : .resuming
            await changePause(target, job: job, store: store)
            guard paused == target, running else { throw MediaCommandError.busy }
        case .skip:
            guard canSkip else { throw MediaCommandError.busy }
            skip()
        case .cancel:
            guard running else { throw MediaCommandError.notRunning }
            cancel()
        case .retry, .resume:
            guard !running else { throw MediaCommandError.busy }
            let indices = items.indices.filter { i in
                if action == .retry { return items[i].failure != nil }
                switch items[i].state {
                case .waiting, .cancelled, .failed(.diskFull), .failed(.lowSpace): return true
                default: return false
                }
            }
            guard !indices.isEmpty else { throw MediaCommandError.nothingToDo }
            guard tools != nil || indices.allSatisfy({ items[$0].pending != nil }) else {
                throw MediaCommandError.missingTools
            }
            guard savedSelection == selection else { throw MediaCommandError.queueConflict }
            run(indices, store: store, tools: tools)
        default: throw MediaCommandError.invalidArguments
        }
    }

    func submit(_ request: MediaCommand, store: any MediaContext, using tools: MediaTools) async throws -> Int {
        guard let disk, !loading, recoveryError == nil, !cancelling, !running || currentIndex != nil else {
            throw MediaCommandError.busy
        }
        let batch = MediaDownloadBatch(request.input)
        guard batch.isValid, let folder = request.destination else { throw MediaCommandError.invalidArguments }
        guard !items.isEmpty || link.isEmpty else { throw MediaCommandError.unsavedInput }
        let finished = !running && completedCount + summary.skipped == items.count
        let matches = destination?.standardizedFileURL.path == folder.path && selection == request.selection
        // A standalone invocation owns its batch. A GUI enqueue preserves compatible rows.
        let replace = items.isEmpty || (finished && request.action == .download)
        guard replace || (matches && savedSelection == selection) else { throw MediaCommandError.queueConflict }
        var next: [MediaQueueItem] = replace ? [] : items
        let start = next.count
        var seen = Set(next.map { MediaDownloadBatch.identity($0.link) })
        for value in batch.links where seen.insert(MediaDownloadBatch.identity(value)).inserted {
            next.append(MediaQueueItem(id: next.count, link: value, diagnosticID: UUID()))
        }
        guard next.count <= MediaDownloadBatch.maxLinks,
            next.map(\.link).joined(separator: "\n").utf8.count <= MediaDownloadBatch.maxBytes
        else { throw MediaCommandError.queueFull }
        let indices = Array(start..<next.count)
        if request.action == .download && !finished { throw MediaCommandError.queueConflict }
        if indices.isEmpty { return 0 }
        let snapshot = MediaQueueSnapshot(items: next, destination: folder, selection: request.selection)
        let operation = store.lifecycleSafety.beginOperation("Enqueue media")
        loading = true
        defer {
            submission = nil
            loading = false
            store.lifecycleSafety.endOperation(operation)
        }
        let task = Task { @MainActor in
            let prepared = try await disk.begin(snapshot, indices: indices, requireDestination: true)
            if running {
                items.append(contentsOf: prepared.dropFirst(start))
                scheduled.append(contentsOf: indices)
            } else {
                destination = folder
                selection = request.selection
                savedSelection = selection
                self.tools = tools
                link = prepared.map(\.link).joined(separator: "\n")
                items = prepared
                if finished { run(indices, store: store, tools: tools, prepared: true) }
            }
            store.statusMessage = store.loc("已加入下载队列", "Added to download queue") + ": " + String(indices.count)
        }
        submission = task
        do { try await task.value } catch {
            store.lastError = Self.diskMessage(error, store: store)
            throw MediaCommandError.journal
        }
        return indices.count
    }
}

extension MediaDownloadError {
    @MainActor func message(_ store: any MediaContext) -> String {
        switch self {
        case .invalidLink: return store.loc("请输入有效的 HTTP 或 HTTPS 链接。", "Enter a valid HTTP or HTTPS URL.")
        case .missingTool: return store.loc("无法启动 yt-dlp，请检查安装。", "Could not launch yt-dlp. Check the installation.")
        case .directory:
            return store.loc(
                "无法写入目标目录，请检查磁盘连接或更换目录。", "Cannot write to this folder. Check the drive or choose another folder.")
        case .permission: return store.loc("目录只读或没有写入权限。", "This folder is read-only or write access was denied.")
        case .diskFull: return store.loc("磁盘可用空间不足。", "Not enough free disk space.")
        case .lowSpace:
            return store.loc(
                "可用空间不足 256 MiB，队列已停止。请释放空间或更换目录。",
                "Less than 256 MiB free. Queue stopped. Free space or change folders.")
        case .rateLimited: return store.loc("站点限制请求频率，请稍后再试。", "Rate limited by the site. Try again later.")
        case .incompatibleVolume:
            return store.loc(
                "此磁盘不支持该文件或操作，请更换目录。", "This drive does not support this file or operation. Choose another folder.")
        case .nameConflict: return store.loc("同名文件过多，请更换目录。", "Too many files with this name. Choose another folder.")
        case .saveCancelled: return store.loc("已取消保存。", "Save cancelled.")
        case .unavailable: return store.loc("媒体或所需格式不可用。", "The media or requested format is unavailable.")
        case .unsupported: return store.loc("yt-dlp 不支持该链接。", "This URL is not supported by yt-dlp.")
        case .authentication: return store.loc("站点拒绝访问或需要登录。", "The site denied access or requires sign-in.")
        case .network: return store.loc("连接失败，请检查网络后重试。", "Connection failed. Check your network and retry.")
        case .invalidOutput: return store.loc("没有找到有效的音视频文件。", "No valid audio or video file was produced.")
        case .failed: return store.loc("下载失败，请检查链接或更新 yt-dlp。", "Download failed. Check the link or update yt-dlp.")
        }
    }
}
