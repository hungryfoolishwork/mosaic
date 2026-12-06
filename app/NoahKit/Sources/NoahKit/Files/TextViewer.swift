import SwiftUI
import NoahEditor
import NoahProtocol

/// Shows a file's text as it is written, to read and to change. Any file that reads as text can be shown
/// this way, which makes it the way to see, and edit, the source of a file another viewer lays out.
///
/// Edits save to the file as the person types (see `FileEditing`). Text that couldn't be written back as it
/// was read is shown and can't be changed, and the pane says why.
struct TextViewer: FileViewer {
    let id = "text"
    let name = "Text"
    let symbol = "doc.plaintext"
    let keywords = ["source", "raw", "plain", "edit", "editor"]

    func fit(for file: FileInfo) -> FileViewerFit? {
        guard file.isText else { return nil }
        switch file.type.family {
        // Text behind something that is usually looked at, not read.
        case .image, .audio, .video, .document, .package: return .alternate
        case .prose, .code, .config, .table, .other: return .natural
        }
    }

    func view(for file: OpenFile) -> some View {
        TextFileView(file: file)
    }
}

/// A file in the editor. The editing belongs to the pane's view of the file: it is made when the file is
/// first shown, hears of every change on disk, and saves what is unsaved when the view goes.
private struct TextFileView: View {
    let file: OpenFile

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// Nil until the file has been looked at.
    @State private var editing: FileEditing?

    var body: some View {
        Group {
            if let editing, editing.isLoaded {
                if editing.hasText {
                    FileEditorView(
                        editing: editing, type: file.info.type, inset: FileMetrics.inset(for: horizontalSizeClass),
                        isFocused: file.pane.isFocused
                    )
                } else {
                    FileUnavailableView(name: file.name)
                }
            } else {
                Color.clear
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Looks at the file when it first shows, and again whenever it changes on disk.
        .task(id: file.version) {
            await handleVersion()
        }
        .onChange(of: scenePhase) { _, phase in
            handleScenePhase(phase)
        }
        .onDisappear {
            handleLeave()
        }
        #if os(macOS)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            handleLeave()
        }
        #endif
    }

    private func handleVersion() async {
        if let editing, editing.url == file.url {
            await editing.diskCheck()
            return
        }
        // The workspace's folder was found somewhere else, and the file with it.
        editing?.leave()
        let opened = FileEditing(url: file.url, isCopy: !file.files.isLocal)
        #if !os(macOS)
        // Nothing watches the folder here, so this is how another pane showing the file hears of a save.
        let folder = WorkspacePath.parent(of: file.path) ?? WorkspacePath.root
        opened.onSave = { [files = file.files] in
            files.noteChanges(in: [folder], rescan: false)
        }
        #endif
        editing = opened
        await opened.diskCheck()
    }

    /// Saved on the way out, so another app finds the file as it was left. Looked at again on the way back,
    /// in case another app changed it.
    private func handleScenePhase(_ phase: ScenePhase) {
        guard let editing else { return }
        if phase == .active {
            Task { await editing.diskCheck() }
        } else {
            editing.flush()
        }
    }

    private func handleLeave() {
        editing?.leave()
    }
}

/// The file's text in the editor, under a banner when saving has stopped, and over a line that says why when
/// the text can't be changed.
///
/// The caret is put in the text by a click and never by the pane coming into use, so a key pressed while
/// looking through files doesn't change one. It goes when the pane stops being the one in use: keys belong
/// to the focused pane, and the text would otherwise go on taking them from behind it.
private struct FileEditorView: View {
    @Bindable var editing: FileEditing
    let type: FileType
    let inset: CGFloat
    let isFocused: Bool

    @State private var editor = EditorState()

    var body: some View {
        VStack(spacing: .zero) {
            FileEditorBanner(editing: editing)
            Editor(text: $editing.text, config: config, state: editor)
        }
        .fileNotice(notice)
        .onChange(of: isFocused) {
            if !isFocused { editor.resignFocus() }
        }
    }

    /// Words are checked as they are typed in prose and not in code, where most of them are names. The arrow
    /// keys with ⌘ and ⇧⌘ move through text and select it, which the window's own shortcuts for going up a
    /// folder and splitting a pane give way to while the caret is in the text.
    private var config: EditorConfig {
        let kind = DocumentKind(filename: editing.url.lastPathComponent)
        let isProse = type.family == .prose
        return EditorConfig(
            kind: kind, theme: theme(for: kind),
            padding: EdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset),
            drawsBackground: false, claimsTextKeys: true, autocorrection: isProse, spellChecking: isProse,
            editable: editing.isEditable
        )
    }

    /// Prose reads better in the text font. Only text with nothing to color can have it: a fixed-width face is
    /// what lets the editor set a word bold without moving the words after it.
    private func theme(for kind: DocumentKind) -> Theme {
        var theme = Theme.defaultTheme
        if kind == .plaintext, !type.isMonospaced {
            theme.font = .systemFont(ofSize: 16)
        }
        return theme
    }

    private var notice: String? {
        switch editing.readOnly {
        case nil:
            nil
        case .truncated:
            "Showing the first \(FileMetrics.readLimit) of this file. It is too long to edit here."
        case .encoding:
            "This file isn’t UTF-8 text, so it can’t be edited here."
        case .locked:
            "This file is read-only."
        case .copy:
            "This file is on another device, so it can’t be edited here yet."
        }
    }
}

/// Said above the text when saving has stopped: the file changed on disk while there were edits here, it is
/// gone, or a save failed.
private struct FileEditorBanner: View {
    let editing: FileEditing

    var body: some View {
        switch editing.status {
        case .changedOnDisk:
            banner("“\(name)” changed on disk while you were editing. Your edits aren’t saved.", systemImage: "exclamationmark.arrow.trianglehead.2.clockwise.rotate.90") {
                Button("Use Disk Version") { handleReload() }
                Button("Keep Mine") { handleKeepMine() }
            }
        case .missing:
            banner(editing.isDirty ? "“\(name)” was moved or deleted. Your edits aren’t saved." : "“\(name)” was moved or deleted.", systemImage: "questionmark.folder") {
                Button("Save Again") { handleKeepMine() }
            }
        case .editing:
            if let error = editing.saveError {
                banner("Couldn’t save: \(error)", systemImage: "exclamationmark.triangle") {
                    Button("Try Again") { handleKeepMine() }
                }
            }
        }
    }

    private var name: String { editing.url.lastPathComponent }

    private func banner(_ text: String, systemImage: String, @ViewBuilder actions: () -> some View) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: .medium) {
                Label(text, systemImage: systemImage)
                Spacer(minLength: .zero)
                actions()
            }
            VStack.leading(spacing: .small) {
                Label(text, systemImage: systemImage)
                HStack(spacing: .medium) { actions() }
            }
        }
        .font(.callout)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .padding(.medium)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 10))
        .padding(.horizontal, .medium)
        .padding(.top, .medium)
    }

    private func handleReload() {
        editing.reload()
    }

    private func handleKeepMine() {
        editing.keepMine()
    }
}
