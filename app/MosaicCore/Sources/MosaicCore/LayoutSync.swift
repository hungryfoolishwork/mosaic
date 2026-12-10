import Foundation
import MosaicProtocol

/// Keeps this client's arrangement of each workspace and the host's the same.
///
/// A change made here is offered to the host, which takes it only if nobody else changed that workspace
/// first. When somebody did, theirs replaces this client's.
@MainActor
public final class LayoutSync {
    private let session: any Session
    private let adopt: (_ workspace: String, _ data: Data) -> Void
    /// What the host last said each workspace's layout is.
    private var known: [String: Layout] = [:]
    /// What this client has changed a workspace's layout to, until the host has answered.
    private var wanted: [String: Data] = [:]
    private var sending: Set<String> = []

    /// - Parameter adopt: Called when the host's layout for a workspace replaces this client's.
    public init(session: any Session, adopt: @escaping (_ workspace: String, _ data: Data) -> Void) {
        self.session = session
        self.adopt = adopt
    }

    /// The revision of a workspace's layout this client has, or zero when the host has none.
    public func revision(of workspace: String) -> Int {
        known[workspace]?.revision ?? 0
    }

    /// Starts again from the host's snapshot, after attaching. Every layout that isn't the one this client
    /// last had from the host is adopted, and what the client changed in that workspace while it was detached
    /// is dropped. A layout that is still the one it had is left alone: nobody else changed it, so what this
    /// client did in the meantime is still a change made from the host's layout, and can be offered.
    public func reset(to layouts: [String: Layout]) {
        wanted = [:]
        let before = known
        known = layouts
        for (workspace, layout) in layouts where before[workspace] != layout {
            adopt(workspace, layout.data)
        }
    }

    /// A change another client made, as the session's events reported it.
    public func note(_ layout: Layout, for workspace: String) {
        guard layout.revision > revision(of: workspace) else { return }
        known[workspace] = layout
        // Whatever this client was about to offer was made from a layout that is no longer the host's.
        wanted[workspace] = nil
        adopt(workspace, layout.data)
    }

    /// Forgets the workspaces that are no longer open.
    public func keep(only workspaces: Set<String>) {
        known = known.filter { workspaces.contains($0.key) }
        wanted = wanted.filter { workspaces.contains($0.key) }
    }

    /// This client's arrangement of a workspace, after a change here.
    public func offer(_ data: Data, for workspace: String) {
        guard data != known[workspace]?.data else {
            wanted[workspace] = nil
            return
        }
        wanted[workspace] = data
        // One request at a time for each workspace. Changes made while it is out are sent as one, after it.
        guard sending.insert(workspace).inserted else { return }
        Task { await send(workspace) }
    }

    private func send(_ workspace: String) async {
        defer { sending.remove(workspace) }
        while let data = wanted[workspace] {
            guard let (layout, accepted) = try? await session.arrange(data, for: workspace, basedOn: revision(of: workspace)) else {
                // Detached, or the workspace has closed. The next snapshot settles it.
                wanted[workspace] = nil
                return
            }
            if wanted[workspace] == data {
                wanted[workspace] = nil
            }
            // An event may have brought the same layout already.
            guard layout.revision > revision(of: workspace) else { continue }
            known[workspace] = layout
            if !accepted {
                wanted[workspace] = nil
                adopt(workspace, layout.data)
            }
        }
    }
}
