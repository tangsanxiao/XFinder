import AppKit
import SwiftUI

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
    @Published private(set) var progress: MediaProgress?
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

    func restore(store: WorkspaceStore) async {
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

    private static func diskMessage(_ error: Error, store: WorkspaceStore) -> String {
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

    func reset(store: WorkspaceStore? = nil) {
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

    func start(store: WorkspaceStore, using tools: MediaTools?) {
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

    func retry(_ index: Int? = nil, store: WorkspaceStore, using tools: MediaTools?) {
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

    private func run(_ indices: [Int], store: WorkspaceStore, tools: MediaTools?) {
        guard let destination, !indices.isEmpty, tools != nil || indices.allSatisfy({ items[$0].pending != nil })
        else { return }
        let options = selection
        savedSelection = options
        loaded = true
        var queued = items
        for i in indices {
            if queued[i].pending == nil { queued[i].state = .waiting }
            if queued[i].diagnosticID == nil { queued[i].diagnosticID = UUID() }
            if disk == nil && queued[i].staging == nil {
                queued[i].staging = destination.appendingPathComponent(
                    MediaDownload.stagingPrefix + UUID().uuidString, isDirectory: true)
            }
        }
        items = queued
        running = true
        progress = nil
        let operation = store.lifecycleSafety.beginOperation("Media download")
        store.statusMessage =
            indices.allSatisfy { items[$0].pending != nil }
            ? store.loc("正在保存…", "Saving…") : store.loc("正在下载媒体…", "Downloading media…")
        Task {
            defer {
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
            if let disk {
                do { items = try await disk.begin(snapshot(), indices: indices) } catch {
                    store.lastError = Self.diskMessage(error, store: store)
                    return
                }
            }
            for (offset, i) in indices.enumerated() {
                if cancelling {
                    var stopped = items
                    for j in indices[offset...] where stopped[j].pending == nil && stopped[j].result == nil {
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

    func togglePause(store: WorkspaceStore) {
        guard canTogglePause, let job else { return }
        let target = !paused
        controlState = target ? .pausing : .resuming
        Task {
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

extension MediaDownloadError {
    @MainActor func message(_ store: WorkspaceStore) -> String {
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

struct MediaDownloadButton: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.openWindow) private var openWindow
    @ObservedObject var downloads: MediaDownloadController

    var body: some View {
        let title = store.loc("媒体下载", "Media Download")
        PaneToolbarActionButton(
            systemImage: downloads.running ? "arrow.down.circle.fill" : "arrow.down.circle",
            accessibilityLabel: title, tooltip: title
        ) {
            downloads.prepare(in: store.paneLocation(for: store.focusedPaneID))
            openWindow(id: "media-download")
        }
    }
}

struct MediaDownloadView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @ObservedObject var downloads: MediaDownloadController
    @FocusState private var editing: Bool
    @State private var logVisible = false
    @State private var selectedLog: UUID?

    private var isQueue: Bool { downloads.items.count > 1 }
    private var valid: Bool { downloads.batch.isValid }
    private var canStart: Bool {
        valid && downloads.destination != nil && (downloads.pending != nil || downloads.tools != nil)
            && !downloads.checking && !downloads.running
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if isQueue {
                queue
                    .disabled(downloads.recoveryError != nil)
            } else {
                input
            }
            HStack(spacing: 12) {
                Picker(store.loc("类型", "Type"), selection: $downloads.selection.kind) {
                    Text(store.loc("视频", "Video")).tag(MediaSelection.Kind.video)
                    Text(store.loc("仅音频", "Audio only")).tag(MediaSelection.Kind.audio)
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
                if downloads.selection.kind == .video {
                    Picker(store.loc("清晰度", "Quality"), selection: $downloads.selection.resolution) {
                        ForEach(MediaSelection.Resolution.allCases, id: \.self) { quality in
                            Text(
                                quality == .best
                                    ? store.loc("最佳可用", "Best available")
                                    : store.loc("最高 \(quality.rawValue)p", "Up to \(quality.rawValue)p")
                            )
                            .tag(quality)
                        }
                    }
                }
                Spacer(minLength: 0)
                Picker(selection: $downloads.selection.fragments) {
                    ForEach(MediaSelection.FragmentCount.allCases, id: \.self) { count in
                        Text(store.loc("\(count.rawValue) 路", "\(count.rawValue)")).tag(count)
                    }
                } label: {
                    Label(store.loc("并行分片", "Parallel fragments"), systemImage: "bolt").labelStyle(.iconOnly)
                }
                .frame(width: 94)
                .help(
                    store.loc("分片并发数，仅适用于支持的 DASH 和 HLS 流。", "Parallel fragments for supported DASH and HLS streams."))
            }
            .disabled(isQueue || downloads.running || downloads.result != nil || downloads.pending != nil)
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(store.loc("保存到", "Save to")).font(.headline)
                    Spacer()
                    Button {
                        selectedLog = nil
                        logVisible = true
                    } label: {
                        Label(store.loc("下载诊断", "Download Log"), systemImage: "list.bullet.rectangle")
                    }.buttonStyle(.link)
                }
                HStack {
                    Label(
                        downloads.destination?.path ?? store.loc("未选择目录", "No folder selected"), systemImage: "folder"
                    )
                    .lineLimit(1).truncationMode(.middle)
                    .help(downloads.destination?.path ?? "")
                    Spacer()
                    Button(store.loc("选择目录…", "Choose Folder…")) { chooseFolder() }
                        .disabled(
                            downloads.running || downloads.result != nil
                                || (isQueue && downloads.completedCount == downloads.items.count))
                }
                if let space = downloads.space, space.isLow(for: downloads.running ? downloads.progress : nil) {
                    let size = ByteCountFormatter.string(fromByteCount: space.available, countStyle: .file)
                    Label(
                        store.loc(
                            "下载磁盘可用空间较低（\(size)），合并音视频需要额外空间。",
                            "Low disk space (\(size) free). Merging audio and video needs extra space."),
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.callout).foregroundStyle(space.critical ? Color.red : .orange)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
            Divider()
            if let issue = downloads.recoveryError {
                HStack {
                    Label(issue, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                    Spacer()
                    Button(store.loc("重新检查", "Recheck")) { Task { await downloads.restore(store: store) } }
                }
            }
            if isQueue && downloads.running {
                Toggle(store.loc("完成当前项后暂停队列", "Pause queue after this item"), isOn: $downloads.stopAfterCurrent)
                    .disabled(downloads.cancelling)
            }
            status
            HStack {
                if downloads.pending == nil { toolInfo }
                Spacer()
                if downloads.running {
                    Button {
                        downloads.togglePause(store: store)
                    } label: {
                        Label(
                            downloads.paused ? store.loc("继续", "Resume") : store.loc("暂停", "Pause"),
                            systemImage: downloads.paused ? "play.fill" : "pause.fill")
                    }
                    .disabled(!downloads.canTogglePause)
                    if isQueue {
                        Button {
                            downloads.skip()
                        } label: {
                            Label(store.loc("跳过", "Skip"), systemImage: "forward.end.fill")
                        }
                        .help(store.loc("跳过当前任务，继续下一项", "Skip this item and continue with the next"))
                        .disabled(!downloads.canSkip)
                    }
                    Button(isQueue ? store.loc("停止队列", "Stop Queue") : store.loc("取消", "Cancel")) { downloads.cancel() }
                        .disabled(downloads.cancelling)
                } else if isQueue {
                    newDownload
                    if downloads.completedCount + downloads.summary.skipped < downloads.items.count {
                        Button(
                            downloads.hasRemaining
                                ? store.loc("继续队列", "Resume Queue") : store.loc("重试失败项", "Retry Failed")
                        ) {
                            downloads.retry(store: store, using: downloads.tools)
                        }
                        .disabled(
                            downloads.tools == nil
                                && downloads.items.contains {
                                    $0.result == nil && $0.pending == nil
                                }
                        )
                        .keyboardShortcut(.defaultAction)
                    }
                } else if let pending = downloads.pending {
                    newDownload
                    Button(store.loc("在 Finder 中显示", "Reveal in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([pending.file])
                    }
                    Button(store.loc("重试保存", "Retry Save")) { start() }
                        .keyboardShortcut(.defaultAction).disabled(!canStart)
                } else if let file = downloads.result {
                    newDownload
                    Button(store.loc("在 Finder 中显示", "Reveal in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([file])
                    }.keyboardShortcut(.defaultAction)
                } else {
                    Button {
                        start()
                    } label: {
                        Label(
                            downloads.failure == nil ? store.loc("下载", "Download") : store.loc("重试", "Retry"),
                            systemImage: "arrow.down.to.line")
                    }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .disabled(!canStart)
                }
            }
            .disabled(downloads.recoveryError != nil)
        }
        .padding(22)
        .frame(width: 630)
        .disabled(downloads.loading)
        .sheet(isPresented: $logVisible) {
            MediaDiagnosticView(downloads: downloads, selected: selectedLog)
        }
        .task(id: downloads.destination) { await downloads.refreshSpace() }
        .task {
            await downloads.restore(store: store)
            if downloads.destination == nil {
                downloads.prepare(in: store.paneLocation(for: store.focusedPaneID))
            }
            downloads.checkTools()
            editing = !isQueue
        }
    }

    private var newDownload: some View {
        Button(store.loc("新下载", "New Download")) {
            downloads.reset(store: store)
            editing = true
        }
    }

    private var input: some View {
        let batch = downloads.batch
        return VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(store.loc("媒体链接", "Media URLs")).font(.headline)
                Spacer()
                if batch.isValid {
                    if batch.duplicates == 0, let link = batch.links.first, batch.links.count == 1,
                        let host = URLComponents(string: link)?.host
                    {
                        Text(host).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    } else if batch.links.count == 1 {
                        Text(store.loc("1 个任务", "1 download")).foregroundStyle(.secondary)
                    } else {
                        Text(store.loc("\(batch.links.count) 个任务", "\(batch.links.count) downloads"))
                            .foregroundStyle(.secondary)
                    }
                }
                Button {
                    if let value = NSPasteboard.general.string(forType: .string) {
                        downloads.link = value.trimmingCharacters(in: .whitespacesAndNewlines)
                    }
                    editing = true
                } label: {
                    Label(store.loc("粘贴链接", "Paste URLs"), systemImage: "doc.on.clipboard").labelStyle(.iconOnly)
                }
                .help(store.loc("粘贴链接", "Paste URLs"))
            }
            TextEditor(text: $downloads.link)
                .font(.body)
                .focused($editing)
                .scrollContentBackground(.hidden)
                .frame(height: 86)
                .padding(6)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(
                    RoundedRectangle(cornerRadius: 6).stroke(editing ? Color.accentColor : Color.secondary.opacity(0.4))
                )
                .overlay(alignment: .topLeading) {
                    if downloads.link.isEmpty {
                        Text(store.loc("粘贴一个或多个链接，每行一个", "Paste one or more URLs, one per line"))
                            .foregroundStyle(.tertiary).padding(.horizontal, 11).padding(.vertical, 6)
                            .allowsHitTesting(false)
                    }
                }
                .accessibilityLabel(store.loc("媒体链接", "Media URLs"))
            if let issue = batch.issue {
                Group {
                    switch issue {
                    case .tooLarge: Text(store.loc("链接内容不能超过 64 KB。", "URLs must fit within 64 KB."))
                    case .tooMany: Text(store.loc("每次最多输入 100 条链接。", "Enter up to 100 URLs at a time."))
                    case .invalidLine(let line):
                        Text(store.loc("第 \(line) 行不是有效的 HTTP(S) 链接。", "Invalid HTTP(S) URL on line \(line)."))
                    }
                }.font(.callout).foregroundStyle(.red)
            } else {
                duplicateNotice
                if !batch.advisoryIndices.isEmpty {
                    let count = batch.advisoryIndices.count
                    Label(
                        store.loc(
                            "\(count) 个 Apple Music 或专辑页面可能不支持下载。",
                            "\(count) Apple Music or album pages may not support downloads."),
                        systemImage: "exclamationmark.triangle"
                    )
                    .foregroundStyle(.orange).font(.callout)
                }
            }
        }
        .disabled(downloads.running || downloads.result != nil || downloads.pending != nil)
    }

    @ViewBuilder private var duplicateNotice: some View {
        let count = downloads.batch.duplicates
        if count > 0 {
            Label(
                store.loc(
                    "已合并 \(count) 条重复链接。YouTube 同一视频的不同时间点只下载一次完整内容。",
                    "Duplicates merged: \(count). YouTube timestamps count as one full video."),
                systemImage: "square.on.square"
            )
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var queue: some View {
        let summary = downloads.summary
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(store.loc("下载队列", "Download Queue")).font(.headline)
                let count = "\(summary.processed)/\(summary.total)"
                Text(store.loc("已处理 \(count)", "\(count) processed"))
                if downloads.batch.duplicates > 0 {
                    let merged = downloads.batch.duplicates
                    Text(store.loc("已合并 \(merged)", "\(merged) merged")).foregroundStyle(.secondary)
                }
                Spacer()
                Text(store.loc("成功 \(summary.completed)", "\(summary.completed) saved")).foregroundStyle(.secondary)
                if summary.failed > 0 {
                    Text(store.loc("失败 \(summary.failed)", "\(summary.failed) failed")).foregroundStyle(.red)
                }
                if summary.skipped > 0 {
                    Text(store.loc("跳过 \(summary.skipped)", "\(summary.skipped) skipped")).foregroundStyle(.secondary)
                }
                Text(summary.fraction, format: .percent.precision(.fractionLength(0)))
            }.monospacedDigit()
            ProgressView(value: summary.fraction).progressViewStyle(.linear)
                .accessibilityLabel(store.loc("队列进度", "Queue progress"))
            ScrollViewReader { reader in
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(downloads.items) { item in
                            queueRow(item)
                            Divider()
                        }
                    }
                }
                .frame(height: CGFloat(min(5, downloads.items.count)) * 52)
                .onChange(of: downloads.currentIndex) { index in
                    if let index { reader.scrollTo(index) }
                }
            }
        }
    }

    private func queueRow(_ item: MediaQueueItem) -> some View {
        let active = downloads.currentIndex == item.id
        return HStack(spacing: 10) {
            Text("\(item.id + 1)").monospacedDigit().foregroundStyle(.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: item.result?.lastPathComponent ?? item.link)
                    .lineLimit(1).truncationMode(.middle).help(item.result?.path ?? item.link)
                Group {
                    if active {
                        Text(currentStatus).foregroundStyle(Color.accentColor)
                    } else if let error = item.failure {
                        Text(error.message(store)).foregroundStyle(.red).help(error.message(store))
                    } else if item.result != nil {
                        Label(
                            item.reused ? store.loc("已有文件", "Already saved") : store.loc("已完成", "Completed"),
                            systemImage: "checkmark.circle"
                        ).foregroundStyle(.green)
                    } else if case .cancelled = item.state {
                        Text(store.loc("已停止", "Stopped")).foregroundStyle(.secondary)
                    } else if case .skipped = item.state {
                        Text(store.loc("已跳过", "Skipped")).foregroundStyle(.secondary)
                    } else if let bytes = item.checkpoint?.downloadedBytes {
                        Text(
                            store.loc("已保留 ", "Retained ")
                                + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
                        )
                        .foregroundStyle(.secondary)
                    } else if downloads.batch.advisoryIndices.contains(item.id) {
                        Text(store.loc("等待中，可能不支持此页面", "Waiting, page may not be supported")).foregroundStyle(.orange)
                    } else {
                        Text(store.loc("等待中", "Waiting")).foregroundStyle(.secondary)
                    }
                }.font(.caption).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let key = item.diagnosticID, downloads.tasksWithFailures.contains(key) {
                Button {
                    selectedLog = key
                    logVisible = true
                } label: {
                    Label(store.loc("任务详情", "Task Details"), systemImage: "info.circle").labelStyle(.iconOnly)
                }.help(store.loc("任务详情", "Task Details"))
            }
            if let file = item.result ?? item.pending?.file, !active {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                } label: {
                    Label(store.loc("在 Finder 中显示", "Reveal in Finder"), systemImage: "magnifyingglass")
                        .labelStyle(.iconOnly)
                }.help(file.path)
            }
            if !downloads.running && item.result == nil {
                let title = item.pending == nil ? store.loc("重试", "Retry") : store.loc("重试保存", "Retry Save")
                Button {
                    downloads.retry(item.id, store: store, using: downloads.tools)
                } label: {
                    Label(title, systemImage: "arrow.clockwise")
                }.help(title).disabled(downloads.tools == nil && item.pending == nil)
            }
        }
        .frame(height: 51)
        .padding(.trailing, 10)
    }

    private var currentStatus: String {
        switch downloads.controlState {
        case .cancelling: return store.loc("正在停止…", "Stopping…")
        case .skipping: return store.loc("正在跳过…", "Skipping…")
        case .paused: return store.loc("已暂停", "Paused")
        case .pausing: return store.loc("正在暂停…", "Pausing…")
        case .resuming: return store.loc("正在继续…", "Resuming…")
        case .active:
            if let delay = downloads.retrySeconds {
                return store.loc("网络异常，\(delay) 秒后自动重试", "Network error. Retrying after \(delay)s")
            }
            if downloads.saving { return store.loc("正在保存…", "Saving…") }
            guard let p = downloads.progress else { return store.loc("正在解析链接…", "Preparing download…") }
            return p.fraction == 1 ? store.loc("正在处理媒体…", "Processing media…") : store.loc("下载中", "Downloading")
        }
    }

    private func streamSize(_ progress: MediaProgress) -> String? {
        guard let bytes = progress.downloadedBytes else { return nil }
        var label = store.loc("当前流：", "Current stream: ")
        label += ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        if let total = progress.totalBytes {
            label += progress.estimated ? " / ≈" : " / "
            label += ByteCountFormatter.string(fromByteCount: total, countStyle: .file)
        }
        return label
    }

    private func progressHeader(_ progress: MediaProgress?) -> some View {
        HStack {
            if isQueue, let index = downloads.currentIndex { Text("#\(index + 1)") }
            Text(currentStatus)
            Spacer()
            if downloads.controlState == .active && progress?.fraction != 1 && downloads.retrySeconds == nil {
                if let speed = progress?.speed { Text(speed) }
                if let eta = progress?.eta { Text(store.loc("剩余 ", "ETA ") + eta) }
            }
            if let fraction = progress?.fraction { Text(fraction, format: .percent) }
        }.monospacedDigit()
    }

    private var runningStatus: some View {
        let progress = downloads.progress
        return VStack(alignment: .leading, spacing: 8) {
            progressHeader(progress)
            ProgressView(value: progress?.fraction, total: 1).progressViewStyle(.linear)
            if let progress, let size = streamSize(progress) {
                Text(size).font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var status: some View {
        if downloads.running {
            runningStatus
        } else if let file = downloads.result {
            Label(file.lastPathComponent, systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green).lineLimit(2).truncationMode(.middle).help(file.path)
        } else if let error = downloads.failure {
            Label(error.message(store), systemImage: "exclamationmark.triangle").foregroundStyle(.red)
            if let pending = downloads.pending {
                Text(
                    store.loc(
                        "已保留下载文件，可更换目录后重试保存。", "Download retained. You can choose another folder and retry saving."))
                Text(pending.file.path).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1).truncationMode(.middle).help(pending.file.path).textSelection(.enabled)
            }
        } else if downloads.wasCancelled {
            Text(store.loc("已取消下载", "Download cancelled")).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var toolInfo: some View {
        if downloads.checking {
            ProgressView().controlSize(.small)
        } else if let tools = downloads.tools {
            Label(
                tools.bundled
                    ? store.loc("内置 yt-dlp + FFmpeg", "Built-in yt-dlp + FFmpeg")
                    : (tools.hasFFmpeg ? "yt-dlp + FFmpeg" : "yt-dlp"), systemImage: "checkmark.circle"
            )
            .font(.caption).foregroundStyle(.secondary).help(tools.executable.path)
        } else {
            VStack(alignment: .leading) {
                Text(store.loc("未找到 yt-dlp", "yt-dlp not found")).foregroundStyle(.orange)
                HStack {
                    Link(
                        store.loc("安装说明", "Installation"),
                        destination: URL(string: "https://github.com/yt-dlp/yt-dlp/wiki/Installation")!)
                    Button(store.loc("选择 yt-dlp…", "Locate yt-dlp…")) { chooseTool() }
                    Button(store.loc("重新检测", "Check Again")) { downloads.checkTools() }
                }.controlSize(.small)
            }
        }
    }

    private func start() {
        guard canStart else { return }
        downloads.start(store: store, using: downloads.tools)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = downloads.destination
        panel.prompt = store.loc("选择", "Choose")
        if panel.runModal() == .OK, let url = panel.url { downloads.destination = url }
    }

    private func chooseTool() {
        let panel = NSOpenPanel()
        panel.message = store.loc("请选择可信的 yt-dlp 可执行文件。", "Choose a trusted yt-dlp executable.")
        panel.showsHiddenFiles = true
        if panel.runModal() == .OK, let url = panel.url, ["yt-dlp", "yt-dlp_macos"].contains(url.lastPathComponent) {
            downloads.checkTools(customPath: url.path)
        }
    }
}
