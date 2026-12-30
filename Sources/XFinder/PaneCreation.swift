import Darwin
import SwiftUI

enum PaneCreationKind: Sendable {
    case folder
    case markdown
}

struct PaneCreationRequest: Identifiable {
    let id = UUID()
    let kind: PaneCreationKind
    let directory: URL
    let origin: URL
}

enum PaneCreationLogic {
    static func directory(for url: URL, canBrowseInline: Bool) -> URL {
        canBrowseInline ? url : url.deletingLastPathComponent()
    }

    static func filename(_ name: String, kind: PaneCreationKind) -> String? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != "..",
            !trimmed.contains("/"), !trimmed.contains(":"), !trimmed.contains("\0"),
            !trimmed.contains("\n"), !trimmed.contains("\r")
        else { return nil }
        if kind == .markdown, !trimmed.lowercased().hasSuffix(".md") {
            return trimmed + ".md"
        }
        return trimmed
    }

    static func needsNavigation(to directory: URL, from current: URL, viewMode: BrowserViewMode) -> Bool {
        let target = directory.standardizedFileURL
        let current = current.standardizedFileURL
        guard target != current else { return false }
        switch viewMode {
        case .icons: return true
        case .columns: return target.deletingLastPathComponent() != current
        case .list:
            let prefix = current.path == "/" ? "/" : current.path + "/"
            return !target.path.hasPrefix(prefix)
        }
    }

    /// Column browsing belongs to the displayed directory, not to its selected child.
    static func columnDirectory(afterSelecting url: URL, current: URL, canBrowseInline: Bool, previous: URL?) -> URL? {
        if url.deletingLastPathComponent().standardizedFileURL == current.standardizedFileURL {
            return canBrowseInline ? url : nil
        }
        return previous
    }
}

enum PaneCreationService {
    static func create(in directory: URL, name: String, kind: PaneCreationKind) async throws -> URL {
        try await Task.detached(priority: .userInitiated) {
            guard let filename = PaneCreationLogic.filename(name, kind: kind) else {
                throw CocoaError(.fileWriteInvalidFileName)
            }
            let target = directory.appendingPathComponent(filename)
            switch kind {
            case .markdown:
                try Data().write(to: target, options: .withoutOverwriting)
            case .folder:
                // mkdir fails atomically on an existing entry, including a directory.
                let result = target.withUnsafeFileSystemRepresentation { path in
                    guard let path else { return Int32(-1) }
                    return Darwin.mkdir(path, 0o777)
                }
                guard result == 0 else {
                    if errno == EEXIST { throw CocoaError(.fileWriteFileExists) }
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
            return target
        }.value
    }
}

struct PaneCreationMenu: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.openWindow) private var openWindow
    let directory: URL
    var contextualFolder: Bool?
    let create: (PaneCreationKind) -> Void

    var body: some View {
        Menu {
            Text(directory.lastPathComponent.isEmpty ? "/" : directory.lastPathComponent)
                .help(directory.path)
            PaneCreationMenuItems(create: create)
            Divider()
            Button {
                store.mediaDownloads.prepare(in: directory, explicit: true)
                openWindow(id: "media-download")
            } label: {
                Label(store.loc("下载媒体到此处…", "Download Media Here…"), systemImage: "arrow.down.circle")
            }
        } label: {
            if let contextualFolder {
                Label(
                    contextualFolder
                        ? store.loc("在此文件夹中新建", "New in This Folder")
                        : store.loc("在所在目录新建", "New in Containing Folder"),
                    systemImage: "plus")
            } else {
                Image(systemName: "plus")
                    .frame(width: 26, height: 26)
                    .contentShape(Rectangle())
                    .accessibilityLabel(store.loc("新建", "New"))
            }
        }
    }
}

struct PaneCreationMenuItems: View {
    @EnvironmentObject private var store: WorkspaceStore
    let create: (PaneCreationKind) -> Void

    var body: some View {
        Button {
            create(.markdown)
        } label: {
            Label(store.loc("新建 Markdown", "New Markdown"), systemImage: "doc.badge.plus")
        }
        Button {
            create(.folder)
        } label: {
            Label(store.loc("新建文件夹", "New Folder"), systemImage: "folder.badge.plus")
        }
    }
}

struct PaneCreationSheet: View {
    @EnvironmentObject private var store: WorkspaceStore
    @Environment(\.dismiss) private var dismiss
    let request: PaneCreationRequest
    let create: (String, Bool) async -> String?
    @State private var name = ""
    @State private var error: String?
    @State private var isCreating = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(
                request.kind == .markdown
                    ? store.loc("新建 Markdown", "New Markdown") : store.loc("新建文件夹", "New Folder")
            )
            .font(.headline)
            Text(request.directory.path)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.middle)
                .help(request.directory.path)
                .textSelection(.enabled)
            TextField(store.loc("名称", "Name"), text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .disabled(isCreating)
            if let error {
                Text(error).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(store.loc("取消", "Cancel")) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(isCreating)
                Spacer()
                if isCreating { ProgressView().controlSize(.small) }
                if request.kind == .markdown {
                    Button(store.loc("创建并编辑", "Create and Edit")) { submit(openEditor: true) }
                        .disabled(!canCreate)
                }
                Button(store.loc("创建", "Create")) { submit(openEditor: false) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canCreate)
            }
        }
        .padding(24)
        .frame(width: 420)
        .interactiveDismissDisabled(isCreating)
        .onAppear {
            name = request.kind == .markdown ? "Untitled.md" : store.loc("新建文件夹", "Untitled Folder")
            nameFocused = true
        }
    }

    private var canCreate: Bool {
        !isCreating && PaneCreationLogic.filename(name, kind: request.kind) != nil
    }

    private func submit(openEditor: Bool) {
        guard canCreate else { return }
        isCreating = true
        error = nil
        Task {
            error = await create(name, openEditor)
            isCreating = false
            if error == nil { dismiss() }
        }
    }
}
