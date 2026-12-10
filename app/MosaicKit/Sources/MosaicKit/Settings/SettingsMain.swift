import SwiftUI
import MosaicProtocol

public struct SettingsMain: View {
    @Environment(AppState.self) private var state
    @Environment(\.dismiss) private var dismiss

    public init() {}

    public var body: some View {
        Form {
            #if os(macOS)
            EditorSection()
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

#if os(macOS)
/// How files are edited.
private struct EditorSection: View {
    @Environment(AppState.self) private var state

    var body: some View {
        @Bindable var state = state

        Section {
            Toggle("Vim Mode", isOn: $state.vimMode)
        } header: {
            Text("Editor")
        } footer: {
            Text("Edit files with Vim’s keys. Escape leaves typing for moving and changing text with commands such as w, dd and ciw.")
        }
    }
}
#endif
