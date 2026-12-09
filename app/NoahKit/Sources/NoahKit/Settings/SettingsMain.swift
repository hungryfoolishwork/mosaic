import SwiftUI
import NoahProtocol

public struct SettingsMain: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        Form {
            #if os(macOS)
            AgentsSection()
            DevicesSection()
            // A Mac shows other Macs' workspaces only once it has been paired with one.
            if !state.hosts.isEmpty {
                HostsSection()
            }
            #else
            HostsSection()
            #endif
        }
        .formStyle(.grouped)
    }
}
