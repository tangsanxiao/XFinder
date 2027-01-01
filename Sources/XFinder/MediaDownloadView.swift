import AppKit
import SwiftUI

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
