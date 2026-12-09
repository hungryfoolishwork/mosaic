#if os(iOS)
import SwiftUI

/// Searching the commands on a phone: the commands, what has been typed, and the prompt that is showing.
///
/// It stands in for the command palette. The same search is reached from the field below the list of
/// workspaces and from the button at the bottom of a tab, and both use the system's search field.
///
/// A command that needs further input turns the field into its prompt: the command's title becomes a token and
/// what is typed next goes to the command. Deleting the token leaves the prompt.
///
/// A prompt's note is a line above the results for as long as the prompt is showing. A prompt can also refuse
/// the text it is given. The search then stays as it is, text and all, and what the prompt said is a warning
/// below the note until the text is edited.
@MainActor
struct PaneCompactSearch<Route: PaneRoute> {
    let store: PaneStore<Route>
    let sections: [PaneCommandSection]
    @Binding var query: String

    /// The command whose prompt is showing.
    var promptCommand: PaneCommand? {
        guard let id = store.palettePromptID else { return nil }
        return sections.lazy.flatMap(\.commands).first { $0.id == id && $0.isEnabled && $0.prompt != nil }
    }

    var prompt: PaneCommandPrompt? {
        promptCommand?.prompt?()
    }

    /// What the field says while it is empty.
    var placeholder: String {
        guard let placeholder = prompt?.placeholder, !placeholder.isEmpty else { return "Search" }
        return placeholder
    }

    /// The prompt's command, as the token the field shows ahead of what is typed.
    var tokens: Binding<[PaneCompactSearchToken]> {
        Binding {
            promptCommand.map { [PaneCompactSearchToken(id: $0.id, title: $0.title)] } ?? []
        } set: { tokens in
            if tokens.isEmpty { store.palettePromptID = nil }
        }
    }

    /// What the prompt said when it refused the text in the field.
    var refusal: String? {
        prompt == nil ? nil : store.paletteRefusal
    }

    /// What to list: the prompt's choices, or the commands, narrowed by what has been typed.
    var results: [PaneCommandSection] {
        if let prompt {
            return prompt.results(matching: query)
        }
        return PaneCommandFilter.results(in: Self.suggestedFirst(sections), matching: query)
    }

    /// What an empty tab or pane lists as a place to start.
    var suggestions: [PaneCommandSection] {
        PaneCommandFilter.results(in: sections, matching: "", listing: .suggested)
    }

    /// The sections that are all suggestions, such as a workspace's files, ahead of the rest. A phone shows
    /// only a few rows above its keyboard, and those are the ones most often wanted.
    static func suggestedFirst(_ sections: [PaneCommandSection]) -> [PaneCommandSection] {
        let isSuggested = { (section: PaneCommandSection) in section.commands.allSatisfy(\.isSuggested) }
        return sections.filter(isSuggested) + sections.filter { !isSuggested($0) }
    }

    /// Runs a command and ends the search. Choosing a command that needs input shows its prompt instead.
    /// Inside a prompt, a choice is the input.
    func run(_ command: PaneCommand) {
        guard command.isEnabled else { return }
        if command.prompt != nil, promptCommand == nil {
            store.palettePromptID = command.id
            return
        }
        finish()
        command.action()
    }

    /// What return does: gives a prompt the text it asked for, or runs the best match for what was typed.
    /// Text a prompt refuses stays in the field.
    func submit() {
        if let prompt, prompt.submit != nil {
            if store.submit(query, to: prompt) { query = "" }
        } else if !query.trimmingCharacters(in: .whitespaces).isEmpty,
                  let best = results.flatMap(\.commands).first(where: \.isEnabled) {
            run(best)
        }
    }

    private func finish() {
        query = ""
        store.dismissPalette()
    }
}

/// The command a prompt belongs to, as the search field shows it.
struct PaneCompactSearchToken: Identifiable, Hashable {
    let id: String
    let title: String
}

extension View {

    /// Adds the system's search field for a phone's commands. `isPresented` is whether the field is in use.
    @MainActor
    func paneCompactSearchField<Route: PaneRoute>(
        _ search: PaneCompactSearch<Route>, isPresented: Binding<Bool>
    ) -> some View {
        searchable(
            text: search.$query, tokens: search.tokens, isPresented: isPresented, prompt: Text(search.placeholder)
        ) { token in
            Text(token.title)
        }
        .onSubmit(of: .search) { search.submit() }
        .autocorrectionDisabled()
        .textInputAutocapitalization(.never)
    }
}

/// What a search has found, filling the screen above the field.
struct PaneCompactSearchResults<Route: PaneRoute>: View {
    let search: PaneCompactSearch<Route>

    var body: some View {
        let results = search.results

        ScrollView {
            VStack(spacing: 0) {
                if let note = search.prompt?.note {
                    noteLine(note)
                }
                if let refusal = search.refusal {
                    refusalLine(refusal)
                }
                PaneCompactCommandList(sections: results, run: search.run)
            }
            .padding(.vertical, 8)
        }
        .scrollDismissesKeyboard(.interactively)
        .overlay {
            if results.isEmpty, !search.query.isEmpty, search.refusal == nil {
                ContentUnavailableView.search(text: search.query)
            }
        }
        .background(Color.paneSurface, ignoresSafeAreaEdges: .all)
    }

    /// A prompt's own line, such as where a new item will go, ahead of the results. It is quieter than a row
    /// and is not one: it can't be tapped.
    private func noteLine(_ note: PaneLabel) -> some View {
        HStack(spacing: 10) {
            if let icon = note.icon {
                PaneIconView(icon, size: PaneCompactMetrics.rowIconSize)
            }
            Text(note.title)
                .foregroundStyle(Color.paneSecondaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(PaneCompactMetrics.rowFont)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }

    /// What a prompt said about the text it refused, below the note and ahead of the results. It is not a
    /// row: it can't be tapped.
    private func refusalLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
                .frame(width: PaneCompactMetrics.rowIconSize)
                .accessibilityHidden(true)
            Text(message)
                .foregroundStyle(Color.paneLabel)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(PaneCompactMetrics.rowFont)
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// The search as a screen of its own, which is how a tab shows it. The field is in use from the start, and
/// leaving the field leaves the screen.
struct PaneCompactSearchScreen<Route: PaneRoute>: View {
    let search: PaneCompactSearch<Route>

    @State private var isFieldPresented = false

    var body: some View {
        NavigationStack {
            PaneCompactSearchResults(search: search)
                .toolbarVisibility(.hidden, for: .navigationBar)
                .paneCompactSearchField(search, isPresented: $isFieldPresented)
                .toolbar {
                    DefaultToolbarItem(kind: .search, placement: .bottomBar)
                }
        }
        .task {
            // The field can't be put to use until the screen it belongs to has arrived.
            try? await Task.sleep(for: .milliseconds(100))
            isFieldPresented = true
        }
        .onChange(of: isFieldPresented) {
            if !isFieldPresented { search.store.dismissPalette() }
        }
    }
}

/// Commands as rows sized for a finger, one section after another with a line between them.
struct PaneCompactCommandList: View {
    let sections: [PaneCommandSection]
    let run: (PaneCommand) -> Void

    var body: some View {
        LazyVStack(spacing: 0) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                if index > 0 {
                    Color.paneSeparator
                        .frame(height: 1)
                        .padding(.horizontal, 15)
                        .padding(.vertical, 8)
                        .accessibilityHidden(true)
                }
                ForEach(section.commands) { command in
                    row(command)
                }
            }
        }
    }

    private func row(_ command: PaneCommand) -> some View {
        Button {
            run(command)
        } label: {
            HStack(spacing: 10) {
                if let icon = command.listIcon {
                    PaneIconView(icon, size: PaneCompactMetrics.rowIconSize)
                }
                HStack(spacing: 0) {
                    Text(command.title)
                        .foregroundStyle(Color.paneLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .layoutPriority(1)
                    if let detail = command.detail {
                        PaneCommandDetail(detail, gap: 10)
                    }
                }
                Spacer(minLength: 0)
                // The chevron marks a command that asks for more.
                if command.prompt != nil {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(Color.paneTertiaryLabel)
                        .accessibilityHidden(true)
                }
            }
            .font(PaneCompactMetrics.rowFont)
            .padding(.horizontal, 14)
            .frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!command.isEnabled)
        .opacity(command.isEnabled ? 1 : 0.4)
    }
}
#endif
