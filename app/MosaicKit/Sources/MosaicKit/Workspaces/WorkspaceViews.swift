import SwiftUI
import MosaicCore
import MosaicProtocol
import PaneKit

// MARK: Icons

extension FileEntry {

    @MainActor
    var icon: PaneIcon {
        kind == .folder ? Self.folderIcon : Self.fileIcon(for: type)
    }

    @MainActor static var folderIcon: PaneIcon { folderIcon() }
    @MainActor static var missingFolderIcon: PaneIcon { icon("Folder/Missing") }
    @MainActor static var missingFileIcon: PaneIcon { icon("File/Missing") }
    @MainActor static var workspaceIcon: PaneIcon { icon("Device/Desktop") }
    /// The icon of the command that opens another folder as a workspace.
    @MainActor static var newWorkspaceIcon: PaneIcon { icon("Device/Desktop New") }
    /// The icon of a paired device, going by what it calls itself: a device's name says what it is unless
    /// its owner has given it another.
    @MainActor
    static func deviceIcon(named name: String) -> PaneIcon {
        if name.localizedCaseInsensitiveContains("iPad") { return icon("Device/Tablet") }
        if name.localizedCaseInsensitiveContains("Mac") { return icon("Device/Desktop") }
        return icon("Device/Phone")
    }
    /// The icon of the command that makes a new file or a new folder.
    @MainActor
    static func newItemIcon(_ kind: NewItem) -> PaneIcon {
        icon(kind == .file ? "File/File New" : "Folder/Folder New")
    }
    /// The icon of a tab to go to.
    @MainActor static var tabIcon: PaneIcon { icon("Feature/Tab") }
    /// The icon of a conversation with a folder's agent.
    @MainActor static var chatIcon: PaneIcon { icon("Feature/Chat") }
    /// The icon of a browser and the web page it shows.
    @MainActor static var browserIcon: PaneIcon { icon("Feature/Browser") }
    @MainActor static var unreachableWorkspaceIcon: PaneIcon { .symbol("desktopcomputer.trianglebadge.exclamationmark") }

    /// - Parameter isProminent: Draws the icon in white, for a dark place such as a pane showing a film.
    @MainActor
    static func folderIcon(isProminent: Bool = false) -> PaneIcon {
        icon("Folder/Folder", isProminent: isProminent)
    }

    /// The icon for a file of a type.
    ///
    /// - Parameter isProminent: Draws the icon in white, for a dark place such as a pane showing a film.
    @MainActor
    static func fileIcon(for type: FileType, isProminent: Bool = false) -> PaneIcon {
        let name = switch type.family {
        case .prose: "File/File"
        case .code: "File/Code"
        case .config: "File/Config"
        case .table: "File/Table"
        case .image: "File/Image"
        case .audio: "File/Audio"
        case .package: type == .stream ? "Feature/Browser" : "Package/Package"
        case .video, .document, .other: "File/File"
        }
        return icon(name, isProminent: isProminent)
    }

    @MainActor
    private static func icon(_ name: String, isProminent: Bool = false) -> PaneIcon {
        .image(Image(isProminent ? "\(name)_Promenent" : name, bundle: .module))
    }
}

// MARK: Folders

/// Lists a folder's contents. Clicking an item opens it in the same pane.
///
/// On the Mac the list in the focused pane also answers the keyboard: the up and down arrows move a selection
/// through the rows, and Return opens the selected one.
///
/// A folder on this device has New File and New Folder in the menu of each row and, on the Mac, of the space
/// around the rows. Either way the item is made in the folder being shown: beside a row, not inside the folder
/// it names.
struct FolderView: View {
    let files: WorkspaceFiles
    let path: String
    let context: PaneContext<Route>

    @Environment(AppState.self) private var state
    /// Nil until the folder has been read. A folder that can't be read is `.failure`.
    @State private var listing: Result<[FileEntry], ListingError>?
    /// The row the keyboard has chosen. Pointing at a row doesn't move it.
    @State private var selection: FolderSelection
    /// Goes up when the selection was put on a row by something other than a key, for the list to scroll the
    /// row into view.
    @State private var reveals = 0

    /// Why a folder couldn't be read: it is gone, the host wasn't let read it, or the host couldn't be asked.
    struct ListingError: Error, Equatable {
        var isMissing = false
        var reason = "This folder couldn’t be read."

        /// - Parameter isLocal: Whether the folder is on this device.
        init(_ error: any Error, isLocal: Bool) {
            switch error {
            case HostError.noSuchFile, HostError.noSuchWorkspace:
                isMissing = true
            case HostError.noPermission:
                reason = "Mosaic doesn’t have permission to see what is in this folder."
            case is SessionError:
                reason = isLocal ? "Mosaic’s host isn’t running." : "The device this folder is on can’t be reached."
            default:
                break
            }
        }
    }

    /// The view is made afresh each time a pane arrives at a folder, so the selection starts from where the
    /// pane's history says it came from.
    init(files: WorkspaceFiles, path: String, context: PaneContext<Route>) {
        self.files = files
        self.path = path
        self.context = context
        let history = context.store.workspace?.tab(context.tabID)?.pane(context.paneID)?.history
        _selection = State(initialValue: FolderSelection(arrivingIn: path, history: history ?? PaneHistory()))
    }

    var body: some View {
        Group {
            switch listing {
            case nil:
                Color.clear
            case .failure(let error) where error.isMissing:
                ContentUnavailableView(
                    "Folder Not Found", systemImage: "questionmark.folder",
                    description: Text(files.url(for: path)?.path(percentEncoded: false) ?? path)
                )
            case .failure(let error):
                // The folder is there, or may be, so say why it couldn't be read.
                ContentUnavailableView(
                    "Can’t Open Folder", systemImage: "folder.badge.questionmark",
                    description: Text(error.reason)
                )
            case .success(let entries) where entries.isEmpty:
                ContentUnavailableView("Empty Folder", systemImage: "folder")
            case .success(let entries):
                list(entries)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(macOS)
        // The space around the rows has a menu too, and an empty folder is all space. Only on the Mac: a
        // touch that brings up a menu lifts the view the menu is on, which here would be the whole list.
        .contentShape(Rectangle())
        .contextMenu { newItemButtons }
        #endif
        // Reads the folder when it first shows, and again whenever it changes on disk.
        .task(id: Load(path: path, root: files.root, revision: files.revision(of: path))) {
            let loaded: Result<[FileEntry], ListingError>
            do {
                loaded = .success(try await files.listEntries(in: path))
            } catch {
                loaded = .failure(ListingError(error, isLocal: files.isLocal))
            }
            guard !Task.isCancelled else { return }
            let entries = (try? loaded.get()) ?? []
            // The selection keeps its place in a list that has changed.
            selection.follow(entries, from: (try? listing?.get()) ?? [])
            // A folder just made from this pane is the selected row as soon as it is listed.
            if let made = state.newFolder, made.pane == context.paneID, entries.contains(where: { $0.path == made.path }) {
                state.newFolder = nil
                selection = FolderSelection(path: made.path)
                reveals += 1
            }
            listing = loaded
        }
    }

    /// New File and New Folder, for the menu of a row and of the space around the rows. Each asks for the name
    /// in the palette. A folder on another device can't be written to yet, and has neither.
    @ViewBuilder
    private var newItemButtons: some View {
        if files.isLocal {
            Button("New File…") { state.beginNewItem(.file, from: context.paneID) }
            Button("New Folder…") { state.beginNewItem(.folder, from: context.paneID) }
        }
    }

    private func list(_ entries: [FileEntry]) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        let isSelected = entry.path == selection.path
                        Button {
                            context.navigate(to: entry.route)
                        } label: {
                            // Every other row is shaded, so a name is easy to follow across to its end.
                            FileRow(entry: entry, isShaded: !index.isMultiple(of: 2), isSelected: isSelected)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(isSelected ? .isSelected : [])
                        .contextMenu {
                            Button("Open in New Tab") { context.open(entry.route, in: .newTab) }
                            Button("Open to the Right") { context.open(entry.route, in: .split(.right)) }
                            Button("Open Below") { context.open(entry.route, in: .split(.down)) }
                            if files.isLocal {
                                Divider()
                            }
                            newItemButtons
                        }
                    }
                }
                .padding(8)
            }
            .onAppear {
                // Arriving with a row selected, such as the folder just come back from, starts with it in view.
                if let path = selection.path {
                    proxy.scrollTo(path, anchor: .center)
                }
            }
            .onChange(of: reveals) {
                if let path = selection.path {
                    proxy.scrollTo(path)
                }
            }
            // Only the focused pane's list answers, and not while the palette is up over it.
            .onFolderKey(isEnabled: context.isFocused && !context.store.isPalettePresented) { key in
                switch key {
                case .up, .down:
                    selection.move(by: key == .down ? 1 : -1, in: entries)
                    // Without an anchor the list scrolls only as far as it takes to show all of the row.
                    if let path = selection.path {
                        proxy.scrollTo(path)
                    }
                case .open:
                    if let entry = entries.first(where: { $0.path == selection.path }) {
                        context.navigate(to: entry.route)
                    }
                }
            }
        }
    }
}

/// One item in a folder: its icon and name, and a chevron to show that it opens.
private struct FileRow: View {
    let entry: FileEntry
    let isShaded: Bool
    /// Whether this is the row the keyboard has chosen.
    let isSelected: Bool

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
            // The selection's fill stands in for the shading, so it looks the same on either kind of row.
            if isSelected {
                RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.primary.opacity(0.1))
            } else if isShaded {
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
