import MosaicProtocol
import PaneKit
import SwiftUI

/// The agents this Mac's host keeps, wherever their folders are, and the way to be rid of one.
struct AgentsSection: View {
    @Environment(AppState.self) private var state
    @State private var removing: AgentFolder?

    var body: some View {
        Section {
            ForEach(state.agentFolders) { agent in
                SettingsRow(icon: FileEntry.chatIcon, title: AppState.agentName(for: agent.name), detail: agent.shownPath) {
                    status(of: agent)
                    SettingsRowMenu {
                        // A session that is running goes on speaking for its folder, so it is ended first.
                        Button("Remove…", role: .destructive) { removing = agent }
                            .disabled(agent.isRunning)
                    }
                }
            }
            if state.agentFolders.isEmpty {
                Text("None yet.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Agents")
        } footer: {
            Text("An agent is a folder that a Claude Code session started with “mosaic claude” speaks for. Removing an agent deletes its conversation. The folder and the files in it are left as they are.")
        }
        .confirmationDialog(
            "Remove “\(removing.map { AppState.agentName(for: $0.name) } ?? "")”?",
            isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } },
            titleVisibility: .visible, presenting: removing
        ) { agent in
            Button("Remove", role: .destructive) {
                Task { await state.forgetAgent(agent) }
            }
        } message: { _ in
            Text("Its conversation will be deleted. The folder and the files in it are left as they are.")
        }
    }

    @ViewBuilder
    private func status(of agent: AgentFolder) -> some View {
        if let status = agent.status() {
            HStack(spacing: 5) {
                if agent.isRunning {
                    Circle()
                        .fill(.green)
                        .frame(width: 7, height: 7)
                }
                Text(status)
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
    }
}

extension AgentFolder {

    /// A few words on whether the agent is at work, or when it last was. Nil for one that has never said or
    /// been told anything.
    func status(now: Date = .now, calendar: Calendar = .current) -> String? {
        if isRunning { return "Active" }
        guard let lastActive else { return nil }
        if calendar.isDate(lastActive, inSameDayAs: now) { return "Last active today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
           calendar.isDate(lastActive, inSameDayAs: yesterday) {
            return "Last active yesterday"
        }
        // The year is said only when it isn't this one.
        let sameYear = calendar.isDate(lastActive, equalTo: now, toGranularity: .year)
        let format = Date.FormatStyle.dateTime.month(.abbreviated).day()
        return "Last active \(lastActive.formatted(sameYear ? format : format.year()))"
    }

    /// The folder's path, with the home folder written as a tilde.
    var shownPath: String {
        (path as NSString).abbreviatingWithTildeInPath
    }
}

/// A row in the settings: an icon, a title over a line of detail, and whatever goes at the far end.
struct SettingsRow<Trailing: View>: View {
    let icon: PaneIcon
    let title: String
    let detail: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        // Everything sits on the row's middle line, which a labeled row's two halves don't.
        HStack(spacing: 10) {
            PaneIconView(icon, size: 16)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                // A long path keeps both of its ends, which are what tell one folder from another.
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing
        }
    }
}

/// The "•••" button at the far end of a settings row, with what can be done to the row in its menu.
struct SettingsRowMenu<Items: View>: View {
    @ViewBuilder var items: Items

    var body: some View {
        // A bordered menu button loses its border along with its arrow, so the button draws its own: the
        // size and tint of a small bordered button.
        Menu {
            items
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 33, height: 20)
                .background(.primary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More")
    }
}
