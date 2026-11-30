import SwiftUI
import PaneKit

public struct AppRoot: View {
    @Environment(AppState.self) private var state

    public init() {}

    public var body: some View {
        PanesView(state.panes, workspaceLabel: serverLabel, commands: commands, describe: describe) { context in
            switch context.route {
            case .settings:
                SettingsMain()
            case .folder(let path), .file(let path):
                if let item = SampleLibrary.item(path) {
                    if item.kind == .file {
                        SampleFileView(item: item)
                    } else {
                        SampleFolderView(item: item, context: context)
                    }
                } else {
                    ContentUnavailableView("Not Found", systemImage: "questionmark.folder", description: Text(path))
                }
            }
        }
        .onChange(of: state.panes.state) {
            state.savePanes()
        }
    }

    private func serverLabel(_ id: String) -> PaneLabel {
        PaneLabel(id, icon: .image(Image("Device/Desktop", bundle: .module)))
    }

    private func describe(_ route: Route) -> PaneDescription<Route> {
        switch route {
        case .settings:
            return PaneDescription("Settings", icon: icon(route))
        case .folder(let path), .file(let path):
            guard let item = SampleLibrary.item(path) else {
                return PaneDescription(path, icon: icon(route))
            }
            // Each breadcrumb's menu lists what sits beside it, so any level can jump sideways.
            let ancestors = SampleLibrary.ancestors(of: path).map { ancestor in
                PaneCrumb(ancestor.name, icon: ancestor.icon, route: ancestor.route) {
                    SampleLibrary.siblings(of: ancestor).map(SampleLibrary.menuItem)
                }
            }
            return PaneDescription(item.name, icon: item.icon, ancestors: ancestors) {
                SampleLibrary.siblings(of: item).map(SampleLibrary.menuItem)
            }
        }
    }

    private func icon(_ route: Route) -> PaneIcon {
        switch route {
        case .settings:
            .symbol("gear")
        case .folder:
            .image(.init("Folder/Missing", bundle: .module))
        case .file:
            .image(.init("File/Missing", bundle: .module))
        }
    }

    /// Noah's own sections in the command palette, after the built-in commands. All of them are suggested, so
    /// a new tab starts with ways to make something or get back to something.
    private func commands() -> [PaneCommandSection] {
        let create = [
            PaneCommand(
                id: "file.new", title: "New File", icon: .image(Image("File/File New", bundle: .module)),
                shortcut: KeyboardShortcut("n", modifiers: .command), isSuggested: true
            ) {
                state.panes.open(SampleLibrary.create(.file).route)
            },
            PaneCommand(
                id: "folder.new", title: "New Folder", icon: .image(Image("Folder/Folder New", bundle: .module)),
                shortcut: KeyboardShortcut("n", modifiers: [.command, .shift]), isSuggested: true
            ) {
                state.panes.open(SampleLibrary.create(.folder).route)
            },
            PaneCommand(
                id: "folder.open", title: "Open Folder", icon: .image(Image("Folder/Folder", bundle: .module)),
                shortcut: KeyboardShortcut("o", modifiers: .command), isSuggested: true
            ) {
                // The folder is chosen in the palette, by typing part of its name.
                let folders = SampleLibrary.folders.map { folder in
                    PaneCommand(id: "folder.open.\(folder.path)", title: folder.name, icon: folder.icon) {
                        state.panes.open(folder.route)
                    }
                }
                return PaneCommandPrompt(placeholder: "Folder name", sections: [PaneCommandSection(commands: folders)])
            },
        ]
        let recents = SampleLibrary.recents.enumerated().map { index, item in
            PaneCommand(
                id: "recent.\(item.path)", title: item.name, icon: item.icon,
                shortcut: KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command),
                isSuggested: true
            ) {
                state.panes.open(item.route)
            }
        }
        return [PaneCommandSection(commands: create), PaneCommandSection("Recents", commands: recents)]
    }
}

/// Noah's menu bar commands for the main window.
public struct AppCommands: Commands {

    public init() {}

    public var body: some Commands {
        PaneCommands<Route>()
    }
}
