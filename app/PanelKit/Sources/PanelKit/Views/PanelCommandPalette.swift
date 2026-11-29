import SwiftUI

/// The command palette: a field that filters commands, with the results listed below it.
///
/// Over the panels it lists every command that can run. In an empty tab it lists the suggested ones, as a
/// starting point. Up and down move the selection, return runs it and escape dismisses the palette.
///
/// A command that needs further input turns the field into its prompt: the command's title becomes a token and
/// what is typed next goes to the command. Deleting past the start of the text leaves the prompt.
struct PanelCommandPalette: View {
    let sections: [PanelCommandSection]
    let placeholder: String
    /// True for the palette shown in an empty tab, which lists suggestions and stays put.
    let isInline: Bool
    /// The command whose prompt is showing.
    @Binding var promptID: String?
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var selectedID: String?
    /// The row to scroll into view. Only the arrow keys set it, so pointing at a row doesn't move the list.
    @State private var revealedID: String?
    @FocusState private var isFieldFocused: Bool

    /// What the delete key sends on a Mac keyboard. `KeyEquivalent.delete` is the backspace character, which
    /// a hardware keyboard sends instead.
    private static let backspace = KeyEquivalent("\u{7F}")

    private var promptCommand: PanelCommand? {
        guard let promptID else { return nil }
        return sections.lazy.flatMap(\.commands).first { $0.id == promptID && $0.isEnabled && $0.prompt != nil }
    }

    var body: some View {
        let command = promptCommand
        let prompt = command?.prompt?()
        let results = results(for: prompt)
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.paletteRadius, style: .continuous)

        VStack(spacing: 8) {
            field(command: command, prompt: prompt, results: results)
            if !results.isEmpty {
                // The list is as tall as its rows until it runs out of room, then it scrolls.
                ViewThatFits(in: .vertical) {
                    list(results)
                    ScrollViewReader { proxy in
                        ScrollView { list(results) }
                            .scrollIndicators(.hidden)
                            .onChange(of: revealedID) { _, id in
                                if let id { proxy.scrollTo(id) }
                            }
                    }
                }
            }
        }
        .font(.panel)
        .padding(8)
        .background {
            // Over the panels the palette floats, so it casts a shadow. In an empty tab it sits on the window.
            shape
                .fill(Color.panelSurface)
                .shadow(color: .black.opacity(isInline ? 0 : 0.2), radius: 16, y: 16)
        }
        .panelSurface(shape, outline: .raised)
        .frame(maxWidth: PanelMetrics.paletteWidth)
        .frame(maxHeight: PanelMetrics.paletteMaxHeight, alignment: .top)
        .onAppear {
            query = prompt?.text ?? ""
            isFieldFocused = true
        }
        .onChange(of: promptID) {
            query = promptCommand?.prompt?().text ?? ""
            selectedID = nil
        }
        .onChange(of: query) {
            // Typing selects the best match, so return runs it straight away. A prompt that takes the text
            // itself leaves the choice to the arrow keys.
            let prompt = promptCommand?.prompt?()
            let matches = self.results(for: prompt).flatMap(\.commands)
            selectedID = query.isEmpty || prompt?.submit != nil ? nil : matches.first(where: \.isEnabled)?.id
        }
    }

    private func results(for prompt: PanelCommandPrompt?) -> [PanelCommandSection] {
        if let prompt {
            return PanelCommandFilter.results(in: prompt.sections, matching: query)
        }
        return PanelCommandFilter.results(in: sections, matching: query, listing: isInline ? .suggested : .available)
    }

    // MARK: Field

    private func field(
        command: PanelCommand?, prompt: PanelCommandPrompt?, results: [PanelCommandSection]
    ) -> some View {
        let placeholder = prompt?.placeholder ?? placeholder

        return HStack(spacing: 0) {
            if let command {
                Text(command.title)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, 8)
                    .frame(height: 24)
                    .background(Color.indigo, in: RoundedRectangle(cornerRadius: 4))
                    .fixedSize()
                    .padding(.trailing, 8)
            } else {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.panelSecondaryLabel)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }
            TextField(placeholder, text: $query, prompt: Text(placeholder).foregroundStyle(Color.panelTertiaryLabel))
                .textFieldStyle(.plain)
                .foregroundStyle(Color.panelLabel)
                .focused($isFieldFocused)
                .frame(height: 24)
                .onSubmit { submit(prompt: prompt, results: results) }
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1, in: results)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1, in: results)
                    return .handled
                }
                .onKeyPress(.escape) {
                    // The palette in an empty tab has nowhere to go, so escape only backs out of a prompt.
                    if isInline {
                        guard promptID != nil else { return .ignored }
                        promptID = nil
                    } else {
                        onDismiss()
                    }
                    return .handled
                }
                .onKeyPress(keys: [.delete, Self.backspace]) { _ in
                    guard promptID != nil, query.isEmpty else { return .ignored }
                    promptID = nil
                    return .handled
                }
        }
        .padding(4)
        .background(Color.panelWell, in: RoundedRectangle(cornerRadius: 8))
        // Typing always goes to the palette while it is up. Something else can borrow focus, such as renaming
        // a tab in the tab bar, and the field takes it back when that ends.
        .holdsKeyboardFocus()
    }

    // MARK: Results

    /// Rows are 16 points tall and 8 apart. The gap is drawn as padding inside each row, so a row's frame covers
    /// its highlight and scrolling a row into view shows all of it.
    private func list(_ results: [PanelCommandSection]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(results.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 0) {
                    if !section.title.isEmpty {
                        Text(section.title)
                            .foregroundStyle(Color.panelTertiaryLabel)
                            .padding(.vertical, 4)
                    }
                    ForEach(section.commands) { command in
                        row(command)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ command: PanelCommand) -> some View {
        Button {
            run(command)
        } label: {
            HStack(spacing: 8) {
                if let icon = command.icon {
                    PanelIconView(icon)
                }
                Text(command.title)
                    .foregroundStyle(Color.panelLabel)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let shortcut = command.shortcut {
                    HStack(spacing: 0) {
                        ForEach(Array(PanelShortcutGlyphs.glyphs(for: shortcut).enumerated()), id: \.offset) { _, glyph in
                            Text(glyph).frame(width: 16)
                        }
                    }
                    .foregroundStyle(Color.panelTertiaryLabel)
                }
                // The chevron marks a command that asks for more. Every row keeps its place, so the shortcuts
                // line up whether or not a row has one.
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.panelSecondaryLabel)
                    .frame(width: 16)
                    .opacity(command.prompt == nil ? 0 : 1)
                    .accessibilityHidden(true)
            }
            .frame(height: 16)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!command.isEnabled)
        .opacity(command.isEnabled ? 1 : 0.4)
        .background {
            if selectedID == command.id {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.06))
                    .padding(.horizontal, -8)
            }
        }
        .onHover { isHovering in
            if isHovering, command.isEnabled { selectedID = command.id }
        }
        .id(command.id)
    }

    // MARK: Actions

    private func run(_ command: PanelCommand) {
        guard command.isEnabled else { return }
        // Choosing a command that needs input shows its prompt. Inside a prompt, a choice is the input.
        if command.prompt != nil, promptCommand == nil {
            promptID = command.id
            return
        }
        finish()
        command.action()
    }

    private func submit(prompt: PanelCommandPrompt?, results: [PanelCommandSection]) {
        if let command = results.flatMap(\.commands).first(where: { $0.id == selectedID }) {
            run(command)
        } else if let submit = prompt?.submit {
            let text = query
            finish()
            submit(text)
        }
    }

    private func finish() {
        query = ""
        selectedID = nil
        onDismiss()
    }

    private func moveSelection(by offset: Int, in results: [PanelCommandSection]) {
        let commands = results.flatMap(\.commands).filter(\.isEnabled)
        guard !commands.isEmpty else { return }
        if let current = commands.firstIndex(where: { $0.id == selectedID }) {
            selectedID = commands[min(max(current + offset, 0), commands.count - 1)].id
        } else {
            selectedID = (offset > 0 ? commands.first : commands.last)?.id
        }
        revealedID = selectedID
    }
}
