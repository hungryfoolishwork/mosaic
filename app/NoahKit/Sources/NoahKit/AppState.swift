import Foundation
import NoahProtocol
import PaneKit

@MainActor
@Observable
public final class AppState {

    public var router = Router()

    /// The window's servers, tabs and panes.
    public let panes: PaneStore<Route>

    public convenience init() {
        self.init(panes: Self.restoredPanes() ?? PaneState(workspaces: SampleLibrary.servers.map { Workspace(id: $0) }), persists: true)
    }

    private init(panes state: PaneState<Route>, persists: Bool) {
        var configuration = PaneConfiguration()
        configuration.palettePlaceholder = "Search"
        configuration.frostsBackground = true
        self.panes = PaneStore(state: state, configuration: configuration)
        self.persists = persists
    }

    // MARK: Persistence

    /// Saves the pane layout shortly after it stops changing, so the window comes back as it was left.
    public func savePanes() {
        guard persists else { return }
        let state = panes.state
        saveDebouncer.run {
            guard let data = try? JSONEncoder().encode(state) else { return }
            UserDefaults.standard.set(data, forKey: Self.panesKey)
        }
    }

    private static func restoredPanes() -> PaneState<Route>? {
        guard let data = UserDefaults.standard.data(forKey: panesKey),
              let state = try? JSONDecoder().decode(PaneState<Route>.self, from: data),
              !state.workspaces.isEmpty
        else { return nil }
        return state
    }

    private static let panesKey = "panes.state"
    private let persists: Bool
    private let saveDebouncer = Debouncer(delay: .milliseconds(500))
}

extension AppState {

    /// A window arranged like the design mocks: three tabs, the first split three ways. Nothing is saved.
    public static var preview: AppState {
        let state = AppState(panes: PaneState(workspaces: SampleLibrary.servers.map { Workspace(id: $0) }), persists: false)
        let folder = "Books/World Brain"
        state.panes.open(.file("\(folder)/Forward.md"))
        state.panes.open(.folder(folder))
        state.panes.open(.file("\(folder)/Forward.md"))
        state.panes.open(.file("\(folder)/Chapter 1.md"), in: .split(.down))
        state.panes.open(.file("\(folder)/Chapter 2.md"), in: .split(.right))
        state.panes.focusNeighbor(.left)
        let first = state.panes.tab?.id
        state.panes.open(.file("\(folder)/Chapter 11.md"), in: .newTab)
        state.panes.open(.file("\(folder)/Chapter 21.md"), in: .newTab)
        if let first {
            state.panes.selectTab(first)
        }
        return state
    }
}
