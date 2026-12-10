import SwiftUI
import MosaicProtocol
import PaneKit

/// A way of showing a file in a pane.
///
/// A viewer says which files it can show, and draws one when asked. It reads what it needs from the file
/// itself, so one viewer can take a string and another hand the file's location to the system. To add a
/// viewer, write a type that conforms and list it in `FileViewers.all`.
@MainActor
protocol FileViewer {
    associatedtype Content: View
    associatedtype MenuItems: View = EmptyView

    /// Saved with a pane's choice of viewer (`Route.file`), so it has to stay the same between versions.
    var id: String { get }
    /// What "Show As" calls the viewer.
    var name: String { get }
    var symbol: String { get }
    /// Extra words the palette matches the viewer by.
    var keywords: [String] { get }

    /// How well the viewer suits a file, or nil when it can't show the file at all.
    func fit(for file: FileInfo) -> FileViewerFit?

    /// How the pane looks while the viewer is showing a file in it.
    var paneStyle: FilePaneStyle { get }

    @ViewBuilder func view(for file: OpenFile) -> Content

    /// The viewer's commands, for the palette while the focused pane is showing a file with it.
    func commands(in state: AppState) -> [PaneCommand]

    /// The viewer's items in the View menu, listed while the focused pane is showing a file with it.
    @ViewBuilder func menuItems(in state: AppState) -> MenuItems
}

extension FileViewer {
    var keywords: [String] { [] }

    var paneStyle: FilePaneStyle { .standard }

    func commands(in state: AppState) -> [PaneCommand] { [] }

    func erasedView(for file: OpenFile) -> AnyView {
        AnyView(view(for: file))
    }

    func erasedMenuItems(in state: AppState) -> AnyView {
        AnyView(menuItems(in: state))
    }
}

extension FileViewer where MenuItems == EmptyView {
    func menuItems(in state: AppState) -> EmptyView { EmptyView() }
}

/// How well a viewer suits a file.
enum FileViewerFit {
    /// The viewer is made for files like this one.
    case natural
    /// The viewer can show the file, as another way of looking at it.
    case alternate
}

/// How a pane looks around what a viewer shows: its title bar and the surface behind it.
struct FilePaneStyle {
    /// Draws the pane for a light or a dark setting whatever the window's is. Nil follows the window.
    var colorScheme: ColorScheme?
    /// The color behind the pane, in place of the usual surface.
    var surface: Color?

    /// A pane like any other.
    static let standard = FilePaneStyle()
    /// A black pane, for a picture that moves. It is black in a light window too, as a screen is.
    static let screen = FilePaneStyle(colorScheme: .dark, surface: .black)
}

/// A file a viewer has been asked to show.
@MainActor
struct OpenFile {
    let files: WorkspaceFiles
    /// Where the file is in its workspace.
    let path: String
    let url: URL
    let info: FileInfo
    /// Goes up each time the file may have changed on disk.
    let revision: Int
    /// The pane the file is in, for a viewer that navigates.
    let pane: PaneContext<Route>

    var name: String { WorkspacePath.name(of: path) }

    /// Changes whenever the file should be read again. Give it to `task(id:)`.
    var version: Version { Version(url: url, revision: revision) }

    struct Version: Hashable {
        var url: URL
        var revision: Int
    }
}

/// The viewers Mosaic has.
@MainActor
enum FileViewers {

    /// Every viewer. Of the viewers that suit a file equally well, the one listed first shows it.
    static let all: [any FileViewer] = [
        MarkdownViewer(), ImageViewer(), StreamViewer(), TextViewer(), QuickLookViewer(),
    ]

    /// The viewers that can show a file, the one that shows it by default first.
    static func viewers(for file: FileInfo) -> [any FileViewer] {
        let fits = all.compactMap { viewer in viewer.fit(for: file).map { (viewer: viewer, fit: $0) } }
        return fits.filter { $0.fit == .natural }.map(\.viewer) + fits.filter { $0.fit == .alternate }.map(\.viewer)
    }
}

/// A file in a pane, and the ways there are to show it.
@MainActor
struct ShownFile {
    let path: String
    let info: FileInfo
    /// Every viewer that can show the file, the default first.
    let viewers: [any FileViewer]
    /// The viewer showing it.
    let viewer: any FileViewer
}

extension AppState {

    /// How a file is shown in a pane: by the viewer chosen there, or by the first that suits it. Nil when no
    /// viewer can show it.
    ///
    /// - Parameter choice: The viewer the pane's route names (`Route.file`). One that can't show the file,
    ///   such as a choice made before the file stopped being text, is passed over for the default.
    func shownFile(at path: String, info: FileInfo, viewer choice: String? = nil) -> ShownFile? {
        let viewers = FileViewers.viewers(for: info)
        let chosen = choice.flatMap { id in viewers.first { $0.id == id } }
        guard let viewer = chosen ?? viewers.first else { return nil }
        return ShownFile(path: path, info: info, viewers: viewers, viewer: viewer)
    }

    /// The file in the focused pane, as that pane shows it. Nil when the pane shows something else, or
    /// hasn't looked at its file yet.
    var focusedFile: ShownFile? {
        guard case .file(let path, let viewer) = panes.focusedPane?.route, let info = workspace?.info(for: path) else {
            return nil
        }
        return shownFile(at: path, info: info, viewer: viewer)
    }

    /// Shows the focused pane's file with another of its viewers. Only that pane changes: the same file in
    /// another pane, and every other file of its type, is shown as it was.
    ///
    /// The choice replaces what the pane shows without adding to its history, so going back to the file
    /// later finds it shown the way it was left.
    func show(_ file: ShownFile, with viewerID: String) {
        guard file.viewers.contains(where: { $0.id == viewerID }),
              case .file(file.path, _) = panes.focusedPane?.route else { return }
        // The default needs no record, so a later change to the defaults is followed.
        panes.replaceRoute(.file(file.path, viewer: viewerID == file.viewers.first?.id ? nil : viewerID))
    }

    /// What the palette lists for the file in the focused pane: its viewer's own commands, then the other ways
    /// to show it. One of Mosaic's packages can also be opened as the folder it is on disk.
    func fileCommands(for file: ShownFile) -> [PaneCommand] {
        var others = file.viewers.filter { $0.id != file.viewer.id }.map { viewer in
            PaneCommand(
                id: "file.showAs.\(viewer.id)", title: "Show as \(viewer.name)", icon: .symbol(viewer.symbol),
                keywords: viewer.keywords
            ) {
                self.show(file, with: viewer.id)
            }
        }
        if file.info.type.isOwnPackage {
            others.append(PaneCommand(
                id: "file.packageContents", title: "Show Package Contents", icon: FileEntry.folderIcon,
                keywords: ["folder", "config"]
            ) {
                self.panes.open(.folder(file.path))
            })
        }
        return file.viewer.commands(in: self) + others
    }
}
