import SwiftUI
import MosaicEditor
import MosaicProtocol
import PaneKit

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

    #if os(macOS)
    /// "Vim Mode" turns Vim's keys on and off, with a tick beside it while they are on.
    func commands(in state: AppState) -> [PaneCommand] {
        var command = PaneCommand(
            id: "editor.vimMode", title: "Vim Mode", icon: .symbol("keyboard"),
            keywords: ["vi", "keys", "motions", "modal", "editor"]
        ) {
            state.vimMode.toggle()
        }
        command.isChosen = state.vimMode
        return [command]
    }

    func menuItems(in state: AppState) -> some View {
        @Bindable var state = state

        Toggle("Vim Mode", isOn: $state.vimMode)
    }
    #endif
}

/// A file in the editor. The editing belongs to the pane's view of the file: it is made when the file is
/// first shown, hears of every change on disk, and saves what is unsaved when the view goes.
private struct TextFileView: View {
    let file: OpenFile

    @Environment(AppState.self) private var state
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    /// Nil until the file has been looked at.
    @State private var editing: FileEditing?

    /// Vim's keys for the editor while they are on. Its `:` shows the palette, where the app's commands are.
    private var vim: EditorVim? {
        guard state.vimMode else { return nil }
        let store = file.pane.store
        return EditorVim { store.togglePalette() }
    }

    var body: some View {
        Group {
            if let editing, editing.isLoaded {
                if editing.hasText {
                    FileEditorView(
                        editing: editing, type: file.info.type, inset: FileMetrics.inset(for: horizontalSizeClass),
                        hasKeys: hasKeys, vim: vim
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

    /// Whether keys pressed in the window are for this pane: it is the focused one and can be seen, and
    /// neither the command palette nor a tab's name being edited is in front of it.
    private var hasKeys: Bool {
        let store = file.pane.store
        return file.pane.isFocused && file.pane.isVisible && !store.isPalettePresented && store.renamingTabID == nil
    }

    private func handleVersion() async {
        if let editing, editing.url == file.url {
            await editing.diskCheck()
            return
        }
        // The workspace's folder was found somewhere else, and the file with it.
        editing?.leave()
        let opened = FileEditing(url: file.url, isCopy: !file.files.isLocal, saveDelay: state.saveDelay)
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
/// On the Mac the caret is in the text whenever the pane has the keys and the text can be changed, with no
/// click first: a file that opens in the focused pane, or whose pane becomes the focused one, is typed into
/// straight away (`holdsEditorFocus`). The caret is where it was last, at the start in text that has had
/// none, and nothing scrolls. This gives up what the rule before it was for, which put the caret in the
/// text by a click alone so that a key pressed while looking through files changed none of them. What is
/// kept of that: a key pressed before the caret was in the text types nothing, however long it is held, so
/// the Return that opens a file adds no lines to it (`EditorState.takeFocus`), and text that can't be
/// changed gets a caret only by a click.
///
/// The caret goes when the pane stops having the keys: they belong to the focused pane, or to the palette or
/// the tab's name in front of it, and the text would otherwise go on taking them from behind. It comes back
/// when the pane has them again.
///
/// On iOS the caret is put in the text by a tap and nothing else, because the keyboard that comes with it
/// covers half the file.
private struct FileEditorView: View {
    @Bindable var editing: FileEditing
    let type: FileType
    let inset: CGFloat
    /// Whether keys pressed in the window are for this file's pane.
    let hasKeys: Bool
    /// Vim's keys, when the person has them on.
    let vim: EditorVim?

    @State private var editor = EditorState()

    var body: some View {
        VStack(spacing: .zero) {
            FileEditorBanner(editing: editing)
            Editor(text: $editing.text, config: config, state: editor)
                .holdsEditorFocus(editor, isEnabled: hasKeys && editing.isEditable)
        }
        .fileNotice(notice)
        .onChange(of: hasKeys) {
            if !hasKeys { editor.resignFocus() }
        }
    }

    /// Words are checked as they are typed in prose and not in code, where most of them are names. The arrow
    /// keys with ⌘ and ⇧⌘ move through text and select it, which the window's own shortcuts for going up a
    /// folder and splitting a pane give way to while the caret is in the text. On the Mac that is for as
    /// long as the file's pane is the focused one and its text can be changed, so in such a pane those
    /// shortcuts are the text's alone.
    private var config: EditorConfig {
        let kind = DocumentKind(filename: editing.url.lastPathComponent)
        let isProse = type.family == .prose
        return EditorConfig(
            kind: kind, theme: theme(for: kind),
            padding: EdgeInsets(top: inset, leading: inset, bottom: inset, trailing: inset),
            drawsBackground: false, claimsTextKeys: true, vim: vim, autocorrection: isProse, spellChecking: isProse,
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
