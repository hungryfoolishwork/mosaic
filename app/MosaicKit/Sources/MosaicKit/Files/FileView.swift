import SwiftUI
import MosaicProtocol
import PaneKit

/// Shows a file with the viewer its pane chose for it, or whichever suits it. This looks at the file to find
/// what kind it is and leaves the rest to the viewer.
struct FileView: View {
    let files: WorkspaceFiles
    let path: String
    /// The pane's choice of viewer, by ID, or nil when it has made none (`Route.file`).
    let viewer: String?
    let context: PaneContext<Route>

    @Environment(AppState.self) private var state
    /// Nil until the file has been looked at.
    @State private var inspection: Inspection?

    private enum Inspection {
        case missing
        case found(FileInfo)
    }

    /// A change to the file shows up as a change in the folder holding it. A change inside a package shows
    /// up as a change in the package, which is a folder too.
    private var revision: Int {
        files.revision(of: WorkspacePath.parent(of: path) ?? WorkspacePath.root) + files.revision(of: path)
    }

    var body: some View {
        Group {
            switch inspection {
            case nil:
                Color.clear
            case .missing:
                ContentUnavailableView(
                    "File Not Found", systemImage: "questionmark.folder",
                    description: Text(files.url(for: path)?.path(percentEncoded: false) ?? path)
                )
            case .found(let info):
                if let url = files.url(for: path), let shown = state.shownFile(at: path, info: info, viewer: viewer) {
                    let file = OpenFile(files: files, path: path, url: url, info: info, revision: revision, pane: context)
                    // A file shown another way starts over.
                    shown.viewer.erasedView(for: file)
                        .id(shown.viewer.id)
                } else {
                    FileUnavailableView(name: WorkspacePath.name(of: path))
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Looks at the file when it first shows, and again whenever it changes on disk.
        .task(id: Load(path: path, root: files.root, revision: revision)) {
            let info = await files.inspect(path)
            guard !Task.isCancelled else { return }
            inspection = info.map { .found($0) } ?? .missing
        }
    }

    private struct Load: Hashable {
        var path: String
        var root: URL?
        var revision: Int
    }
}

/// Stands in for a file that can't be shown.
struct FileUnavailableView: View {
    let name: String

    var body: some View {
        ContentUnavailableView(
            "Can’t Show This File", systemImage: "doc", description: Text("\(name) can’t be shown.")
        )
    }
}

/// Reads what a viewer shows from its file, off the main thread, and again whenever the file changes on disk.
/// What was read stays up until the next reading is ready, so a file that changes doesn't blink.
struct FileLoader<Value: Sendable, Content: View>: View {
    let file: OpenFile
    /// Reads the file. Nil when it can't be shown after all.
    let load: @Sendable (URL) async -> Value?
    @ViewBuilder let content: (Value) -> Content

    @State private var loaded: Loaded?

    private enum Loaded {
        case value(Value)
        case failed
    }

    var body: some View {
        Group {
            switch loaded {
            case nil:
                Color.clear
            case .value(let value):
                content(value)
            case .failed:
                FileUnavailableView(name: file.name)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: file.version) {
            let value = await load(file.url)
            guard !Task.isCancelled else { return }
            loaded = value.map { .value($0) } ?? .failed
        }
    }
}

/// A file's text, as much of it as is read.
struct FileText: Hashable, Sendable {
    var text: String
    /// Whether the file is longer than what was read.
    var isTruncated: Bool

    /// Reads a file's text off the main thread. Nil when the file isn't text or is gone.
    @concurrent
    static func load(_ url: URL) async -> FileText? {
        guard case .text(let text, let isTruncated) = FileContents.read(url) else { return nil }
        return FileText(text: text, isTruncated: isTruncated)
    }
}

extension View {

    /// Says below the view that a file was too long to read whole.
    func truncationNotice(_ isTruncated: Bool) -> some View {
        fileNotice(isTruncated ? "Showing the first \(FileMetrics.readLimit) of this file." : nil)
    }

    /// Says something about the file below the view. Nil says nothing.
    func fileNotice(_ notice: String?) -> some View {
        safeAreaInset(edge: .bottom, spacing: 0) {
            if let notice {
                Text(notice)
                    .font(.xsmall)
                    .foregroundStyle(.secondary)
                    .padding(8)
                    .frame(maxWidth: .infinity)
                    .background(.bar)
            }
        }
    }
}

/// Sizes the viewers share.
enum FileMetrics {

    /// The space around what a file shows. A phone has less room to give to margins.
    static func inset(for horizontalSizeClass: UserInterfaceSizeClass?) -> CGFloat {
        horizontalSizeClass == .compact ? 20 : 32
    }

    /// The most of a file that is read, as it is said to the person.
    static var readLimit: String {
        Int64(FileContents.limit).formatted(.byteCount(style: .file))
    }
}
