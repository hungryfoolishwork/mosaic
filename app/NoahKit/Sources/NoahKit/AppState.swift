import Foundation
import NoahProtocol
import PanelKit

@MainActor
@Observable
public final class AppState {

    public var router = Router()

    /// The window's servers, tabs and panels.
    public let panels: PanelStore<Route>

    public convenience init() {
        self.init(panels: Self.restoredPanels() ?? PanelState(workspaces: SampleLibrary.servers.map { Workspace(id: $0) }), persists: true)
    }

    private init(panels state: PanelState<Route>, persists: Bool) {
        var configuration = PanelConfiguration()
        configuration.palettePlaceholder = "Ask anything"
        self.panels = PanelStore(state: state, configuration: configuration)
        self.persists = persists
    }

    // MARK: Persistence

    /// Saves the panel layout shortly after it stops changing, so the window comes back as it was left.
    public func savePanels() {
        guard persists else { return }
        let state = panels.state
        saveDebouncer.run {
            guard let data = try? JSONEncoder().encode(state) else { return }
            UserDefaults.standard.set(data, forKey: Self.panelsKey)
        }
    }

    private static func restoredPanels() -> PanelState<Route>? {
        guard let data = UserDefaults.standard.data(forKey: panelsKey),
              let state = try? JSONDecoder().decode(PanelState<Route>.self, from: data),
              !state.workspaces.isEmpty
        else { return nil }
        return state
    }

    private static let panelsKey = "panels.state"
    private let persists: Bool
    private let saveDebouncer = Debouncer(delay: .milliseconds(500))
}

extension AppState {

    /// A window arranged like the design mocks: three tabs, the first split three ways. Nothing is saved.
    public static var preview: AppState {
        let state = AppState(panels: PanelState(workspaces: SampleLibrary.servers.map { Workspace(id: $0) }), persists: false)
        let folder = "Books/World Brain"
        state.panels.open(.file("\(folder)/Forward.md"))
        state.panels.open(.folder(folder))
        state.panels.open(.file("\(folder)/Forward.md"))
        state.panels.open(.file("\(folder)/Chapter 1.md"), in: .split(.down))
        state.panels.open(.file("\(folder)/Chapter 2.md"), in: .split(.right))
        state.panels.focusNeighbor(.left)
        let first = state.panels.tab?.id
        state.panels.open(.file("\(folder)/Chapter 11.md"), in: .newTab)
        state.panels.open(.file("\(folder)/Chapter 21.md"), in: .newTab)
        if let first {
            state.panels.selectTab(first)
        }
        return state
    }
}
