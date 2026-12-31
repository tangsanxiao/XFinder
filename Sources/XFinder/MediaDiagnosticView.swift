import SwiftUI

struct MediaDiagnosticView: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var downloads: MediaDownloadController
    let selected: UUID?

    var body: some View {
        let events = downloads.diagnostics.reversed().filter { selected == nil || $0.taskID == selected }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(selected == nil ? store.loc("下载诊断", "Download Log") : store.loc("任务详情", "Task Details"))
                    .font(.headline)
                Spacer()
                Button(store.loc("完成", "Done")) { dismiss() }.keyboardShortcut(.defaultAction)
            }
            Divider()
            if events.isEmpty {
                Text(store.loc("还没有诊断记录", "No diagnostic entries yet"))
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        ForEach(events) { event in
                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text("#\(event.number)").monospacedDigit()
                                    if let site = event.site { Text(site.rawValue).foregroundStyle(.secondary) }
                                    Text(stageName(event.stage))
                                    Text(store.loc("第 \(event.attempt) 次尝试", "Attempt \(event.attempt)"))
                                    Spacer()
                                    Text(event.date.formatted(date: .abbreviated, time: .standard))
                                        .font(.caption).foregroundStyle(.secondary)
                                }.font(.subheadline.weight(.medium))
                                Text(summary(event))
                                    .foregroundStyle(event.error != nil ? Color.red : .primary)
                                    .fixedSize(horizontal: false, vertical: true)
                                Text(metadata(event)).font(.caption).foregroundStyle(.secondary)
                                    .monospacedDigit().fixedSize(horizontal: false, vertical: true)
                            }
                            .textSelection(.enabled)
                            Divider()
                        }
                    }
                    .padding(.trailing, 12)
                }
            }
        }
        .padding(20)
        .frame(width: 550, height: 410)
    }

    private func stageName(_ stage: MediaStage) -> String {
        switch stage {
        case .preflight: store.loc("准备", "Preflight")
        case .resolving: store.loc("解析链接", "Resolving URL")
        case .transferring: store.loc("传输", "Transfer")
        case .processing: store.loc("媒体处理", "Processing")
        case .saving: store.loc("保存", "Saving")
        }
    }

    private func summary(_ event: MediaDiagnostic) -> String {
        switch event.outcome {
        case .saved: return store.loc("已保存", "Saved")
        case .stopped: return store.loc("已停止", "Stopped")
        case .skipped: return store.loc("已跳过", "Skipped")
        case .retained:
            return (event.error ?? .directory).message(store)
                + store.loc(" 文件已保留，可重试保存。", " File retained. Retry saving.")
        case .failed:
            switch event.cause {
            case .dns: return store.loc("域名解析失败，请检查网络或 DNS。", "Name lookup failed. Check your network or DNS.")
            case .timeout: return store.loc("连接超时，请检查网络后重试。", "Connection timed out. Check your network and retry.")
            case .server: return store.loc("服务器暂时不可用，请稍后重试。", "Server temporarily unavailable. Try again later.")
            default: return (event.error ?? .failed).message(store)
            }
        }
    }

    private func metadata(_ event: MediaDiagnostic) -> String {
        var details: [String] = []
        if let code = event.httpStatus { details.append("HTTP \(code)") }
        if let exit = event.exitCode { details.append(store.loc("退出码 \(exit)", "Exit \(exit)")) }
        if let bytes = event.bytes {
            details.append(
                store.loc("当前流 ", "Stream ") + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
        }
        if let free = event.freeBytes {
            details.append(
                store.loc("开始时可用 ", "Free at start ")
                    + ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
        }
        return details.joined(separator: " · ")
    }
}
