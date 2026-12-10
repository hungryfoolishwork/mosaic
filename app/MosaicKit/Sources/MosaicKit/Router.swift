import SwiftUI
import MosaicProtocol

public enum Route: Identifiable, Hashable, Codable, Sendable {
    case settings
    case folder(String)
    /// The file at a path, and the viewer chosen for it in the pane showing it, by the viewer's ID
    /// (`FileViewer.id`). Nil is no choice: the file is shown by the viewer that suits it best, which is how a
    /// file is opened. A viewer that can't show the file, or is no longer one Mosaic has, counts as no choice.
    ///
    /// The choice is part of what the pane shows, so it goes wherever that goes: each entry of the pane's
    /// history has its own, and it is saved and shared with the layout. A route saved before there was a
    /// choice reads as one without, and one without is written as it was then.
    case file(String, viewer: String? = nil)
    /// The conversation with the agent whose folder is at a path.
    case agent(String)
    /// The web page at an address, in a browser. Nil is a browser that hasn't been sent anywhere yet.
    ///
    /// Each page a browser goes to is an entry in its pane's history, so back and forward are the pane's own,
    /// and where the browser has been is saved and shared with the layout as any other pane's is.
    case web(URL?)

    /// Where the route leads. A file's is the same however the file is shown.
    public var path: String {
        switch self {
        case .settings: "settings"
        case .folder(let path): "folder/\(path)"
        case .file(let path, _): "file/\(path)"
        case .agent(let folder): "agent/\(folder)"
        case .web(let url): "web/\(url?.absoluteString ?? "")"
        }
    }

    public var id: String { path }

    /// The workspace path of the folder or file the route shows, or nil for a route that shows neither.
    public var workspacePath: String? {
        switch self {
        // A conversation isn't the folder it is held in.
        case .settings, .agent, .web: nil
        case .folder(let path), .file(let path, _): path
        }
    }

    public var url: URL {
        URL(string: "\(Route.scheme)://\(path)")!
    }

    public static let scheme = Bundle.main.object(forInfoDictionaryKey: "AppURLScheme") as! String
}

@MainActor
@Observable
public final class Router {

    public var path: [Route] = [] {
        didSet { scheduleSave() }
    }

    public var modal: Route? = nil

    public init() {}

    public func push(_ route: Route) {
        path.append(route)
    }

    public func present(_ route: Route) {
        modal = route
    }

    public func dismiss() {
        modal = nil
    }

    public func reset() {
        path.removeAll()
        modal = nil
    }

    public func handle(_ url: URL) {
        guard let host = url.host() else { return }
        switch "\(host)\(url.path())" {
        case "settings":
            present(.settings)
        default:
            break
        }
    }

    // MARK: Persistence

    public func restore(resolve: (String) -> Bool) {
        guard
            let data = UserDefaults.standard.data(forKey: Self.snapshotKey),
            let snapshot = try? JSONDecoder().decode(RouterSnapshot.self, from: data)
        else { return }
        print("Router.restore not implemented: \(snapshot)")
    }

    public func persist() {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults.standard.set(data, forKey: Self.snapshotKey)
    }

    private func scheduleSave() {
        saveDebouncer.run { [weak self] in
            self?.persist()
        }
    }

    private static let snapshotKey = "router.snapshot"
    private let saveDebouncer = Debouncer(delay: .milliseconds(500))

    private var snapshot: RouterSnapshot {
        RouterSnapshot(path: path)
    }
}

public struct RouterSnapshot: Codable {
    public var path: [Route]
}
