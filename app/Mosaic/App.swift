import SwiftUI
import MosaicKit

@main
struct MainApp: App {
    @Environment(\.openWindow) var openWindow

    // Launch with `-preview` to start from the sample layout in the design mocks instead of the saved one.
    @State var state = ProcessInfo.processInfo.arguments.contains("-preview") ? AppState.preview : AppState()

    var body: some Scene {
        // One window for now: the pane state lives in AppState, so a second window would mirror the first.
        Window("Mosaic", id: "main") {
            AppRoot()
                .frame(minWidth: 480, minHeight: 360)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 766, height: 960)
        .environment(state)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button.settings {
                    openWindow(id: "settings")
                }
                .keyboardShortcut(",", modifiers: [.command])
            }
            AppCommands(state)
        }

        Window("Settings", id: "settings") {
            SettingsMain()
                .frame(minWidth: 512, idealWidth: 512, minHeight: 512, idealHeight: 512)
        }
        .environment(state)
        .defaultSize(width: 512, height: 512)
        .windowResizability(.contentSize)
        .keyboardShortcut(",", modifiers: [.command])
    }
}
