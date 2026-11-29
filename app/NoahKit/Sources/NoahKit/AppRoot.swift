import SwiftUI
import PanelKit

public struct AppRoot: View {
    @Environment(AppState.self) private var state

    public init() {}

    public var body: some View {
        PanelsView(state.panels, workspaceLabel: serverLabel, commands: commands, describe: describe) { context in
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
        .onChange(of: state.panels.state) {
            state.savePanels()
        }
    }

    private func serverLabel(_ id: String) -> PanelLabel {
        PanelLabel(id, icon: .image(Image("Device/Server", bundle: .module)))
    }

    private func describe(_ route: Route) -> PanelDescription<Route> {
        switch route {
        case .settings:
            return PanelDescription("Settings", icon: .symbol("gear"))
        case .folder(let path), .file(let path):
            guard let item = SampleLibrary.item(path) else {
                return PanelDescription(path, icon: .symbol("questionmark.folder"))
            }
            // Each breadcrumb's menu lists what sits beside it, so any level can jump sideways.
            let ancestors = SampleLibrary.ancestors(of: path).map { ancestor in
                PanelCrumb(ancestor.name, icon: ancestor.icon, route: ancestor.route) {
                    SampleLibrary.siblings(of: ancestor).map(SampleLibrary.menuItem)
                }
            }
            return PanelDescription(item.name, icon: item.icon, ancestors: ancestors) {
                SampleLibrary.siblings(of: item).map(SampleLibrary.menuItem)
            }
        }
    }

    /// Noah's own sections in the command palette, after the built-in shortcuts.
    private func commands() -> [PanelCommandSection] {
        let recents = SampleLibrary.recents.enumerated().map { index, item in
            PanelCommand(
                id: "recent.\(item.path)", title: item.name, icon: item.icon,
                shortcut: KeyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: .command)
            ) {
                state.panels.open(item.route)
            }
        }
        return [PanelCommandSection("Recents", commands: recents)]
    }
}

/// Noah's menu bar commands for the main window.
public struct AppCommands: Commands {

    public init() {}

    public var body: some Commands {
        PanelCommands<Route>()
    }
}
