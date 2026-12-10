import Foundation
import MosaicProtocol

/// Layouts on disk: a file for each workspace, named by the workspace's ID.
public struct LayoutStore: Sendable {
    let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    func all() -> [String: Layout] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var layouts: [String: Layout] = [:]
        for file in files where file.pathExtension == "json" {
            guard let data = try? Data(contentsOf: file),
                  let layout = try? JSONDecoder().decode(Layout.self, from: data) else { continue }
            layouts[file.deletingPathExtension().lastPathComponent] = layout
        }
        return layouts
    }

    func save(_ layout: Layout, for workspace: String) {
        guard let file = file(for: workspace), let data = try? JSONEncoder().encode(layout) else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Written whole or not at all, so a crash can't leave half a layout.
        try? data.write(to: file, options: .atomic)
    }

    func remove(_ workspace: String) {
        guard let file = file(for: workspace) else { return }
        try? FileManager.default.removeItem(at: file)
    }

    /// The host makes workspace IDs itself, but an ID must never be able to name a file somewhere else.
    private func file(for workspace: String) -> URL? {
        guard !workspace.isEmpty, !workspace.contains("/"), !workspace.hasPrefix(".") else { return nil }
        return directory.appending(path: "\(workspace).json")
    }
}
