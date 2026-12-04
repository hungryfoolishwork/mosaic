import SwiftUI
import PaneKit

// MARK: Icons

extension FileEntry {

    @MainActor
    var icon: PaneIcon {
        switch kind {
        case .folder: Self.folderIcon
        case .package: Self.icon("Package/Package")
        case .file: Self.fileIcon(for: name)
        }
    }

    @MainActor static var folderIcon: PaneIcon { icon("Folder/Folder") }
    @MainActor static var missingFolderIcon: PaneIcon { icon("Folder/Missing") }
    @MainActor static var missingFileIcon: PaneIcon { icon("File/Missing") }
    @MainActor static var workspaceIcon: PaneIcon { icon("Device/Desktop") }

    /// The icon for a file, going by its extension.
    @MainActor
    static func fileIcon(for name: String) -> PaneIcon {
        switch FileFormat(name: name) {
        case .prose: icon("File/Note")
        case .code: icon("File/Code")
        case .config: icon("File/Config")
        case .table: icon("File/Table")
        case .image: icon("File/Image")
        case .audio: icon("File/Audio")
        case .other: icon("File/File")
        }
    }

    @MainActor
    private static func icon(_ name: String) -> PaneIcon {
        .image(Image(name, bundle: .module))
    }
}

/// The broad kind of a file, going by its extension. It picks the file's icon and how its text is set.
enum FileFormat {
    case prose, code, config, table, image, audio, other

    init(name: String) {
        self = switch (name as NSString).pathExtension.lowercased() {
        case "md", "markdown", "txt", "text", "rtf", "org", "rst": .prose
        case "swift", "c", "h", "m", "mm", "cpp", "hpp", "cc", "go", "rs", "py", "rb", "js", "jsx", "ts", "tsx",
            "java", "kt", "cs", "php", "lua", "sh", "zsh", "bash", "fish", "sql", "html", "htm", "css", "scss",
            "xml", "svg", "vue", "zig", "ex", "exs", "hs", "ml", "clj", "dart", "r", "pl", "metal", "glsl":
            .code
        case "json", "yaml", "yml", "toml", "plist", "xcconfig", "ini", "cfg", "conf", "env", "lock",
            "entitlements", "gitignore", "editorconfig", "resolved":
            .config
        case "csv", "tsv": .table
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "tiff", "tif", "bmp", "ico", "icns": .image
        case "mp3", "wav", "aac", "m4a", "flac", "aiff", "aif", "ogg": .audio
        default: .other
        }
    }

    /// Prose reads better in the text font. Everything else lines up in a fixed-width one.
    var isMonospaced: Bool { self != .prose }

    /// Whether a file is Markdown, going by its extension.
    static func isMarkdown(_ name: String) -> Bool {
        ["md", "markdown", "mdown", "mkd"].contains((name as NSString).pathExtension.lowercased())
    }
}

// MARK: Folders

/// Lists a folder's contents. Clicking an item opens it in the same pane.
struct FolderView: View {
    let files: WorkspaceFiles
    let path: String
    let context: PaneContext<Route>

    /// Nil until the folder has been read. A folder that can't be read is `.failure`.
    @State private var listing: Result<[FileEntry], ListingError>?

    private struct ListingError: Error {}

    var body: some View {
        Group {
            switch listing {
            case nil:
                Color.clear
            case .failure:
                ContentUnavailableView(
                    "Folder Not Found", systemImage: "questionmark.folder",
                    description: Text(files.url(for: path)?.path(percentEncoded: false) ?? path)
                )
            case .success(let entries) where entries.isEmpty:
                ContentUnavailableView("Empty Folder", systemImage: "folder")
            case .success(let entries):
                list(entries)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Reads the folder when it first shows, and again whenever it changes on disk.
        .task(id: Load(path: path, root: files.root, revision: files.revision(of: path))) {
            let entries = await files.loadEntries(in: path)
            guard !Task.isCancelled else { return }
            listing = entries.map { .success($0) } ?? .failure(ListingError())
        }
    }

    private func list(_ entries: [FileEntry]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                    Button {
                        context.navigate(to: entry.route)
                    } label: {
                        // Every other row is shaded, so a name is easy to follow across to its end.
                        FileRow(entry: entry, isShaded: !index.isMultiple(of: 2))
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open in New Tab") { context.open(entry.route, in: .newTab) }
                        Button("Open to the Right") { context.open(entry.route, in: .split(.right)) }
                        Button("Open Below") { context.open(entry.route, in: .split(.down)) }
                    }
                }
            }
            .padding(8)
        }
    }
}

/// One item in a folder: its icon and name, and a chevron to show that it opens.
private struct FileRow: View {
    let entry: FileEntry
    let isShaded: Bool

    // Rows are sized for a pointer on the Mac and for a finger elsewhere.
    #if os(macOS)
    private let height: CGFloat = 32
    private let fontSize: CGFloat = 11
    private let iconSize: CGFloat = 16
    private let spacing: CGFloat = 8
    private let padding: CGFloat = 8
    private let radius: CGFloat = 4
    private let chevronFont = Font.system(size: 11)
    #else
    private let height: CGFloat = 52
    private let fontSize: CGFloat = 16
    private let iconSize: CGFloat = 24
    private let spacing: CGFloat = 12
    private let padding: CGFloat = 12
    private let radius: CGFloat = 12
    private let chevronFont = Font.system(size: 14, weight: .medium)
    #endif

    var body: some View {
        HStack(spacing: spacing) {
            PaneIconView(entry.icon, size: iconSize)
            Text(entry.name)
                .foregroundStyle(Color.primary.opacity(0.85))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(chevronFont)
                .foregroundStyle(Color.primary.opacity(0.5))
                .frame(width: 16, height: 16)
        }
        .font(.system(size: fontSize))
        .padding(.leading, padding)
        .padding(.trailing, padding - 4)
        .frame(height: height)
        .background {
            if isShaded {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(0.03))
            }
        }
        .contentShape(Rectangle())
    }
}

/// What a view loaded, so it loads again when any of it changes.
private struct Load: Hashable {
    var path: String
    var root: URL?
    var revision: Int
}

// MARK: Files

/// Shows a text file. Markdown is laid out for reading, and other text is shown as it is written. Other kinds
/// of file say they can't be shown yet.
struct FileView: View {
    let files: WorkspaceFiles
    let path: String
    let context: PaneContext<Route>

    @Environment(AppState.self) private var state
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var contents: FileContents?
    /// The file laid out for reading, when it is Markdown.
    @State private var document: MarkdownDocument?

    var body: some View {
        let name = WorkspacePath.name(of: path)

        Group {
            switch contents {
            case nil:
                Color.clear
            case .text(let text, let isTruncated):
                reader(for: text)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if isTruncated {
                            Text("Showing the first \(Int64(FileContents.limit).formatted(.byteCount(style: .file))) of this file.")
                                .font(.xsmall)
                                .foregroundStyle(.secondary)
                                .padding(8)
                                .frame(maxWidth: .infinity)
                                .background(.bar)
                        }
                    }
            case .unsupported:
                ContentUnavailableView(
                    "Can't Show This File", systemImage: "doc",
                    description: Text("\(name) isn't text.")
                )
            case .missing:
                ContentUnavailableView(
                    "File Not Found", systemImage: "questionmark.folder",
                    description: Text(files.url(for: path)?.path(percentEncoded: false) ?? path)
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // A change to the file shows up as a change in the folder holding it.
        .task(id: Load(path: path, root: files.root, revision: files.revision(of: WorkspacePath.parent(of: path) ?? ""))) {
            let loaded = await files.loadContents(of: path)
            var parsed: MarkdownDocument?
            if case .text(let text, _) = loaded, FileFormat.isMarkdown(name) {
                parsed = await MarkdownDocument.parsing(text)
            }
            guard !Task.isCancelled else { return }
            contents = loaded
            document = parsed
        }
    }

    @ViewBuilder
    private func reader(for text: String) -> some View {
        // A phone is held closer than a window is sat from, and has less room to give to margins.
        let isCompact = horizontalSizeClass == .compact
        let inset: CGFloat = isCompact ? 20 : 32

        if let document, !state.showsMarkdownSource {
            MarkdownView(
                document: document, theme: isCompact ? state.markdownTheme.enlarged(by: 2) : state.markdownTheme,
                inset: inset, link: link, image: image, open: open
            )
        } else {
            // Markdown shown as written is source, and lines up like any other.
            let isSource = document != nil
            FileTextView(
                text: text, isMonospaced: isSource || FileFormat(name: WorkspacePath.name(of: path)).isMonospaced,
                inset: inset
            )
        }
    }

    // MARK: Links and pictures

    private var references: FileReferences {
        FileReferences(folder: WorkspacePath.parent(of: path) ?? WorkspacePath.root)
    }

    private func link(_ url: URL) -> URL? {
        references.link(url)
    }

    /// A link to somewhere in the workspace goes there in this pane. Any other is left to the system.
    private func open(_ url: URL) -> Bool {
        guard let target = FileReferences.path(of: url) else { return false }
        let isFolder = (try? files.url(for: target)?.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        context.navigate(to: isFolder ? .folder(target) : .file(target))
        return true
    }

    private func image(_ source: String) -> URL? {
        references.path(ofImage: source).flatMap(files.url(for:))
    }
}

/// Where the links and pictures written in a file lead.
struct FileReferences {
    /// The folder holding the file.
    let folder: String

    /// Links to somewhere in the workspace use this scheme, with the workspace path as the URL's path.
    static let scheme = "noah-workspace"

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
