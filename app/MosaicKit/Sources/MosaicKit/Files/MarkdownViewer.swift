import SwiftUI
import MosaicProtocol
import PaneKit

/// Lays a Markdown file out for reading.
struct MarkdownViewer: FileViewer {
    let id = "markdown"
    let name = "Markdown"
    let symbol = "doc.richtext"
    let keywords = ["rendered", "reading"]

    func fit(for file: FileInfo) -> FileViewerFit? {
        file.type == .markdown && file.isText ? .natural : nil
    }

    func view(for file: OpenFile) -> some View {
        MarkdownFileView(file: file)
    }

    /// Choosing "Reading Theme" lists the themes, with a tick beside the one in use. A menu lists them in a
    /// submenu.
    func commands(in state: AppState) -> [PaneCommand] {
        [PaneCommand(
            id: "markdown.theme", title: "Reading Theme", icon: .symbol("textformat"),
            keywords: ["markdown", "font", "appearance"]
        ) {
            PaneCommandPrompt(placeholder: "Reading theme", sections: [
                PaneCommandSection(commands: MarkdownTheme.all.map { theme in
                    var command = PaneCommand(id: "markdown.theme.\(theme.id)", title: theme.name) {
                        state.markdownTheme = theme
                    }
                    command.isChosen = theme == state.markdownTheme
                    return command
                }),
            ])
        }]
    }

    func menuItems(in state: AppState) -> some View {
        @Bindable var state = state

        Picker("Reading Theme", selection: $state.markdownTheme) {
            ForEach(MarkdownTheme.all) { theme in
                Text(theme.name).tag(theme)
            }
        }
    }
}

private struct MarkdownFileView: View {
    let file: OpenFile

    @Environment(AppState.self) private var state
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    /// A file read and laid out.
    private struct Loaded: Sendable {
        var document: MarkdownDocument
        var isTruncated: Bool

        static func load(_ url: URL) async -> Loaded? {
            guard let contents = await FileText.load(url) else { return nil }
            return Loaded(document: await MarkdownDocument.parsing(contents.text), isTruncated: contents.isTruncated)
        }
    }

    var body: some View {
        // A phone is held closer than a window is sat from.
        let isCompact = horizontalSizeClass == .compact

        FileLoader(file: file, load: Loaded.load) { loaded in
            MarkdownView(
                document: loaded.document, theme: isCompact ? state.markdownTheme.enlarged(by: 2) : state.markdownTheme,
                inset: FileMetrics.inset(for: horizontalSizeClass), link: link, image: image, open: open
            )
            .truncationNotice(loaded.isTruncated)
        }
    }

    // MARK: Links and pictures

    private var references: FileReferences {
        FileReferences(folder: WorkspacePath.parent(of: file.path) ?? WorkspacePath.root)
    }

    private func link(_ url: URL) -> URL? {
        references.link(url)
    }

    /// A link to somewhere in the workspace goes there in this pane. Any other is left to the system.
    private func open(_ url: URL) -> Bool {
        guard let target = FileReferences.path(of: url) else { return false }
        let location = file.files.url(for: target)
        let isFolder = (try? location?.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        // One of Mosaic's packages is a folder on disk and opens as the file it stands for.
        let isPackage = FileType.claimsFolder(named: WorkspacePath.name(of: target))
        file.pane.navigate(to: isFolder && !isPackage ? .folder(target) : .file(target))
        return true
    }

    private func image(_ source: String) -> URL? {
        references.path(ofImage: source).flatMap(file.files.url(for:))
    }
}

/// Where the links and pictures written in a file lead.
struct FileReferences {
    /// The folder holding the file.
    let folder: String

    /// Links to somewhere in the workspace use this scheme, with the workspace path as the URL's path.
    static let scheme = "mosaic-workspace"

    /// A link with a scheme leads where it says. Any other is a path to something in the workspace, and comes
    /// back as a URL that `path(of:)` reads. A link to a place in the same file leads nowhere yet.
    func link(_ url: URL) -> URL? {
        guard url.scheme == nil else { return url }
        let reference = url.path(percentEncoded: false)
        guard !reference.isEmpty, let target = WorkspacePath.resolve(reference, from: folder) else { return nil }
        var components = URLComponents()
        components.scheme = Self.scheme
        components.path = "/" + target
        return components.url
    }

    /// The workspace path a URL from `link` leads to, or nil for any other URL.
    static func path(of url: URL) -> String? {
        guard url.scheme == scheme else { return nil }
        return String(url.path(percentEncoded: false).dropFirst())
    }

    /// The workspace path of a picture, or nil when its source isn't a file in the workspace.
    func path(ofImage source: String) -> String? {
        guard let url = URL(string: source), url.scheme == nil else { return nil }
        return WorkspacePath.resolve(url.path(percentEncoded: false), from: folder)
    }
}
