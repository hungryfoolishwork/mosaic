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
            LazyVStack.leading(spacing: 2) {
                ForEach(entries) { entry in
                    Button {
                        context.navigate(to: entry.route)
                    } label: {
                        HStack(spacing: 8) {
                            PaneIconView(entry.icon)
                            Text(entry.name)
                                .font(.small)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .contextMenu {
                        Button("Open in New Tab") { context.open(entry.route, in: .newTab) }
                        Button("Open to the Right") { context.open(entry.route, in: .split(.right)) }
                        Button("Open Below") { context.open(entry.route, in: .split(.down)) }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// What a view loaded, so it loads again when any of it changes.
private struct Load: Hashable {
    var path: String
    var root: URL?
    var revision: Int
}

// MARK: Files

/// Shows a text file. Other kinds of file say they can't be shown yet.
struct FileView: View {
    let files: WorkspaceFiles
    let path: String

    @State private var contents: FileContents?

    var body: some View {
        let name = WorkspacePath.name(of: path)

        Group {
            switch contents {
            case nil:
                Color.clear
            case .text(let text, let isTruncated):
                FileTextView(text: text, isMonospaced: FileFormat(name: name).isMonospaced)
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
            guard !Task.isCancelled else { return }
            contents = loaded
        }
    }
}
