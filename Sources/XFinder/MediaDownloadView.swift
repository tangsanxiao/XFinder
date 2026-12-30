import AppKit
import SwiftUI

@MainActor
final class MediaDownloadController: ObservableObject {
    @Published var link = ""
    @Published var selection = MediaSelection()
    @Published var destination: URL?
    @Published private(set) var tools: MediaTools?
    @Published private(set) var checking = false
    @Published private(set) var running = false
    @Published private(set) var cancelling = false
    @Published private(set) var progress: MediaProgress?
    @Published private(set) var result: URL?
    @Published private(set) var failure: MediaDownloadError?
    @Published private(set) var pending: PendingMediaSave?
    @Published private(set) var wasCancelled = false
    private var job: MediaDownloadJob?
    private static let customPathKey = "media.ytdlpPath"

    func prepare(in directory: URL?, explicit: Bool = false) {
        guard !running, pending == nil else { return }
        if explicit && result != nil { reset() }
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

    func reset() {
        guard !running else { return }
        link = ""
        selection = MediaSelection()
        pending = nil
        failure = nil
        result = nil
        progress = nil
        wasCancelled = false
    }

    func start(store: WorkspaceStore, using tools: MediaTools?) {
        guard !running, let destination, let input = MediaDownload.validatedLink(link),
            pending != nil || tools != nil
        else { return }
        let retry = pending
        let task = MediaDownloadJob()
        let options = selection
        job = task
        running = true
        result = nil
        failure = nil
        progress = nil
        wasCancelled = false
        let operation = store.lifecycleSafety.beginOperation("Media download")
        store.statusMessage = retry == nil ? store.loc("正在下载媒体…", "Downloading media…") : store.loc("正在保存…", "Saving…")
        Task {
            defer {
                job = nil
                running = false
                cancelling = false
                store.lifecycleSafety.endOperation(operation)
            }
            do {
                let report: @Sendable (MediaProgress) -> Void = { [weak self] update in
                    Task { @MainActor in
                        guard let self, self.job === task, !self.cancelling else { return }
                        self.progress = update
                    }
                }
                let file = try await Task.detached(priority: .utility) {
                    if let retry {
                        return try task.save(file: retry.file, staging: retry.staging, destination: destination)
                    }
                    guard let tools else { throw MediaDownloadError.missingTool }
                    return try task.run(
                        input: input, destination: destination, tools: tools, selection: options, progress: report)
                }.value
                result = file
                pending = nil
                link = ""
                store.fileOperationRevision += 1
                store.statusMessage = store.loc("已下载", "Downloaded") + ": " + file.lastPathComponent
            } catch let retained as PendingMediaSave {
                pending = retained
                failure = retained.reason
                store.statusMessage = retained.reason.message(store)
            } catch is CancellationError {
                wasCancelled = true
                store.statusMessage = store.loc("已取消下载", "Download cancelled")
            } catch {
                let problem = error as? MediaDownloadError ?? .failed
                failure = problem
                store.statusMessage = problem.message(store)
            }
        }
    }

    func cancel() {
        guard let job, !cancelling else { return }
        cancelling = true
        job.cancel()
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

    private var valid: Bool { MediaDownload.validatedLink(downloads.link) != nil }
    private var canStart: Bool {
        valid && downloads.destination != nil && (downloads.pending != nil || downloads.tools != nil)
            && !downloads.checking && !downloads.running
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(store.loc("媒体链接", "Media URL")).font(.headline)
                    Spacer()
                    if let link = MediaDownload.validatedLink(downloads.link),
                        let host = URLComponents(string: link)?.host
                    {
                        Text(host).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    }
                }
                HStack {
                    TextField("https://", text: $downloads.link)
                        .textFieldStyle(.roundedBorder)
                        .focused($editing)
                        .onSubmit { start() }
                    Button {
                        if let value = NSPasteboard.general.string(forType: .string) {
                            downloads.link = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        }
                        editing = true
                    } label: {
                        Label(store.loc("粘贴链接", "Paste URL"), systemImage: "doc.on.clipboard")
                            .labelStyle(.iconOnly)
                    }
                    .help(store.loc("粘贴链接", "Paste URL"))
                }
                .disabled(downloads.running || downloads.result != nil || downloads.pending != nil)
                if !downloads.link.isEmpty && !valid {
                    Text(MediaDownloadError.invalidLink.message(store)).foregroundStyle(.red).font(.callout)
                }
            }
            HStack(spacing: 20) {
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
            }
            .disabled(downloads.running || downloads.result != nil || downloads.pending != nil)
            VStack(alignment: .leading, spacing: 7) {
                Text(store.loc("保存到", "Save to")).font(.headline)
                HStack {
                    Label(
                        downloads.destination?.path ?? store.loc("未选择目录", "No folder selected"), systemImage: "folder"
                    )
                    .lineLimit(1).truncationMode(.middle)
                    .help(downloads.destination?.path ?? "")
                    Spacer()
                    Button(store.loc("选择目录…", "Choose Folder…")) { chooseFolder() }
                        .disabled(downloads.running || downloads.result != nil)
                }
            }
            Divider()
            status
            HStack {
                if downloads.pending == nil { toolInfo }
                Spacer()
                if downloads.running {
                    Button(store.loc("取消", "Cancel")) { downloads.cancel() }
                        .disabled(downloads.cancelling)
                } else if let pending = downloads.pending {
                    Button(store.loc("新下载", "New Download")) {
                        downloads.reset()
                        editing = true
                    }
                    Button(store.loc("在 Finder 中显示", "Reveal in Finder")) {
                        NSWorkspace.shared.activateFileViewerSelecting([pending.file])
                    }
                    Button(store.loc("重试保存", "Retry Save")) { start() }
                        .keyboardShortcut(.defaultAction).disabled(!canStart)
                } else if let file = downloads.result {
                    Button(store.loc("新下载", "New Download")) {
                        downloads.reset()
                        editing = true
                    }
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
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
                }
            }
        }
        .padding(22)
        .frame(width: 540)
        .onAppear {
            if downloads.destination == nil {
                downloads.prepare(in: store.paneLocation(for: store.focusedPaneID))
            }
            downloads.checkTools()
            editing = true
        }
    }

    @ViewBuilder private var status: some View {
        if downloads.running {
            VStack(alignment: .leading, spacing: 8) {
                let p = downloads.progress
                HStack {
                    Text(
                        downloads.cancelling
                            ? store.loc("正在取消…", "Cancelling…")
                            : downloads.pending != nil
                                ? store.loc("正在保存…", "Saving…")
                                : p == nil
                                    ? store.loc("正在解析链接…", "Preparing download…")
                                    : p?.fraction == 1
                                        ? store.loc("正在处理媒体…", "Processing media…") : store.loc("下载中", "Downloading"))
                    Spacer()
                    if let speed = p?.speed { Text(speed) }
                    if let eta = p?.eta { Text(store.loc("剩余 ", "ETA ") + eta) }
                    if let fraction = p?.fraction { Text(fraction, format: .percent) }
                }.monospacedDigit()
                ProgressView(value: p?.fraction, total: 1).progressViewStyle(.linear)
            }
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
