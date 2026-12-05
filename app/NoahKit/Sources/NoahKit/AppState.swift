import Foundation
import NoahProtocol
import PaneKit

@MainActor
@Observable
public final class AppState {

    public var router = Router()

    /// The window's workspaces, tabs and panes.
    public let panes: PaneStore<Route>

    /// The folders behind the open workspaces, by workspace ID.
    public private(set) var workspaces: [String: WorkspaceFiles] = [:]

    /// The folders of workspaces that were closed, most recent first.
    public private(set) var recentWorkspaces: [WorkspaceFolder] = []

    /// Whether the picker for a new workspace's folder is showing.
    public var isChoosingWorkspace = false

    /// How Markdown files look when they are laid out for reading.
    public var markdownTheme: MarkdownTheme {
        didSet { defaults?.set(markdownTheme.id, forKey: Self.themeKey) }
    }

    /// The viewer the user chose for files of a type, by the type's ID. A type that isn't listed is shown by
    /// the viewer that suits it best.
    public var viewerChoices: [String: String] {
        didSet { defaults?.set(viewerChoices, forKey: Self.viewersKey) }
    }

    /// Which stream has the sound, and when streams are found again.
    let streams = StreamControls()

    /// What was open when the app last quit.
    public convenience init() {
        self.init(restoringFrom: .standard)
    }

    /// What was last saved to `defaults`, which changes are then saved back to.
    convenience init(restoringFrom defaults: UserDefaults) {
        func restored<Value: Decodable>(_ type: Value.Type, forKey key: String) -> Value? {
            defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
        }
        self.init(
            panes: restored(PaneState<Route>.self, forKey: Self.panesKey) ?? PaneState(),
            folders: restored([WorkspaceFolder].self, forKey: Self.foldersKey) ?? [],
            recents: restored([WorkspaceFolder].self, forKey: Self.recentsKey) ?? [],
            titleBarParts: restored(PaneTitleBarParts.self, forKey: Self.titleBarKey) ?? PaneTitleBarParts(),
            defaults: defaults
        )
    }

    /// - Parameters:
    ///   - state: A saved layout. Workspaces in it that have no folder are dropped.
    ///   - folders: The folders of the workspaces to open.
    ///   - titleBarParts: Which parts of a pane's title bar show. Everything, unless some were hidden.
    ///   - defaults: Where changes are saved for the next launch. Nil saves nothing.
    init(
        panes state: PaneState<Route> = PaneState(), folders: [WorkspaceFolder] = [],
        recents: [WorkspaceFolder] = [], titleBarParts: PaneTitleBarParts = PaneTitleBarParts(),
        defaults: UserDefaults?
    ) {
        var configuration = PaneConfiguration()
        configuration.palettePlaceholder = "Search"
        configuration.frostsBackground = true
        // Workspaces are folders the user opens, so there is none to fall back on.
        configuration.defaultWorkspaceID = nil

        var state = state
        state.workspaces.removeAll { workspace in !folders.contains { $0.id == workspace.id } }
        for folder in folders where !state.workspaces.contains(where: { $0.id == folder.id }) {
            state.workspaces.append(Workspace(id: folder.id))
        }
        if !state.workspaces.contains(where: { $0.id == state.selectedWorkspaceID }) {
            state.selectedWorkspaceID = state.workspaces.first?.id
        }

        self.panes = PaneStore(state: state, configuration: configuration, titleBarParts: titleBarParts)
        self.defaults = defaults
        self.recentWorkspaces = recents
        self.markdownTheme = .named(defaults?.string(forKey: Self.themeKey))
        self.viewerChoices = Self.restoredViewerChoices(from: defaults)
        for folder in folders {
            workspaces[folder.id] = WorkspaceFiles(folder: folder)
        }
        // Finding a folder again can update where it is recorded.
        saveWorkspaces()
    }

    // MARK: Workspaces

    /// The folder behind the workspace that is showing.
    public var workspace: WorkspaceFiles? {
        panes.state.selectedWorkspaceID.flatMap { workspaces[$0] }
    }

    /// Opens a folder as a workspace and shows what is in it. A folder that is already open is switched to.
    public func openWorkspace(at picked: URL) {
        let url = picked.standardizedFileURL
        if let open = workspaces.values.first(where: { $0.folder.url == url }) {
            panes.selectWorkspace(open.id)
            return
        }
        // Access to a folder from the picker comes with the picker's own URL, so that is the one to open and
        // to bookmark. The workspace keeps the access for as long as it is open.
        let access = FolderAccess(picked)
        let folder = WorkspaceFolder(url: picked)
        add(WorkspaceFiles(folder: folder, access: access))
    }

    /// Opens a recently closed workspace again.
    public func reopenWorkspace(_ folder: WorkspaceFolder) {
        if let open = workspaces.values.first(where: { $0.folder.url == folder.url }) {
            recentWorkspaces.removeAll { $0.id == folder.id }
            panes.selectWorkspace(open.id)
            saveWorkspaces()
            return
        }
        add(WorkspaceFiles(folder: folder))
    }

    /// Closes a workspace and its tabs. Nothing on disk changes. Without an ID, closes the one that is showing.
    public func closeWorkspace(_ id: String? = nil) {
        guard let id = id ?? panes.state.selectedWorkspaceID, let files = workspaces.removeValue(forKey: id) else { return }
        files.close()
        panes.removeWorkspace(id)
        recentWorkspaces.removeAll { $0.url == files.folder.url }
        recentWorkspaces.insert(files.folder, at: 0)
        recentWorkspaces = Array(recentWorkspaces.prefix(Self.recentsLimit))
        saveWorkspaces()
    }

    private func add(_ files: WorkspaceFiles) {
        let folder = files.folder
        recentWorkspaces.removeAll { $0.id == folder.id || $0.url == folder.url }
        workspaces[folder.id] = files
        panes.addWorkspace(folder.id)
        panes.open(.folder(WorkspacePath.root))
        saveWorkspaces()
    }

    // MARK: Persistence

    /// Saves the pane layout shortly after it stops changing, so the window comes back as it was left.
    public func savePanes() {
        guard defaults != nil else { return }
        saveDebouncer.run { [weak self] in
            self?.savePanesNow()
        }
    }

    func savePanesNow() {
        save(panes.state, forKey: Self.panesKey)
    }

    /// Saves which parts of a pane's title bar show, so the choice made from the bar's menu outlasts the launch.
    public func saveTitleBarParts() {
        save(panes.titleBarParts, forKey: Self.titleBarKey)
    }

    private func saveWorkspaces() {
        // Listed in the pane store's order, which is the order they were opened in.
        let folders = panes.workspaces.compactMap { workspaces[$0.id]?.folder }
        save(folders, forKey: Self.foldersKey)
        save(recentWorkspaces, forKey: Self.recentsKey)
    }

    /// The saved choices of viewer. Showing Markdown as written used to be a setting of its own, and is read
    /// as the choice it now is when nothing newer was saved.
    private static func restoredViewerChoices(from defaults: UserDefaults?) -> [String: String] {
        if let saved = defaults?.dictionary(forKey: viewersKey) as? [String: String] {
            return saved
        }
        return defaults?.bool(forKey: sourceKey) == true ? [FileType.markdown.id: "text"] : [:]
    }

    private func save(_ value: some Encodable, forKey key: String) {
        guard let defaults, let data = try? JSONEncoder().encode(value) else { return }
        defaults.set(data, forKey: key)
    }

    private static let panesKey = "panes.state"
    private static let titleBarKey = "panes.titleBar"
    private static let foldersKey = "workspaces.open"
    private static let recentsKey = "workspaces.recent"
    private static let themeKey = "markdown.theme"
    private static let viewersKey = "viewers.choices"
    private static let sourceKey = "markdown.showsSource"
    private static let recentsLimit = 8
    private let defaults: UserDefaults?
    private let saveDebouncer = Debouncer(delay: .milliseconds(500))
}

extension AppState {

    /// A window arranged like the design mocks: three tabs, the first split three ways, over a folder of
    /// sample files. Nothing is saved.
    public static var preview: AppState {
        let state = AppState(defaults: nil)
        state.openWorkspace(at: SampleWorkspace.make())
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
