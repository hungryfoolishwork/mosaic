import SwiftUI

/// The command palette: a field that filters commands, with the results listed below it.
///
/// Over the panes it lists every command that can run. In an empty tab or pane it lists the suggested ones, as
/// a starting point. Up and down move the selection, return runs it and escape dismisses the palette.
///
/// A command that needs further input turns the field into its prompt: the command's title becomes a token and
/// what is typed next goes to the command. Deleting past the start of the text leaves the prompt.
///
/// A prompt's note is a line under the field for as long as the prompt is showing. A prompt can also refuse the
/// text it is given. The field then keeps the text, and what the prompt said about it is a warning below the
/// note until the text is edited. Neither line is one of the results: the arrow keys and return pass them by.
struct PaneCommandPalette: View {
    /// Where a palette is showing.
    enum Placement {
        /// Over the panes, until it is dismissed.
        case floating
        /// Where an empty tab's panes would be.
        case tab
        /// Where an empty pane's content would be.
        case pane
    }

    let sections: [PaneCommandSection]
    let placeholder: String
    let placement: Placement
    /// Whether this palette takes the keyboard. Of the palettes in a tab's empty panes, only the focused pane's
    /// does.
    var isActive = true
    /// The command whose prompt is showing.
    @Binding var promptID: String?
    /// What the prompt said when it refused the text in the field.
    @Binding var refusal: String?
    /// Gives a prompt the text typed for it and returns whether the prompt took it. A prompt that takes the
    /// text dismisses the palette.
    let onSubmit: (PaneCommandPrompt, String) -> Bool
    let onDismiss: () -> Void

    @State private var query = ""
    /// Where the caret is in the field, which is how it is put back after text that a prompt refused.
    @State private var selection: TextSelection?
    @State private var selectedID: String?
    /// The row to scroll into view. Only the arrow keys set it, so pointing at a row doesn't move the list.
    @State private var revealedID: String?
    @FocusState private var isFieldFocused: Bool

    /// What the delete key sends on a Mac keyboard. `KeyEquivalent.delete` is the backspace character, which
    /// a hardware keyboard sends instead.
    private static let backspace = KeyEquivalent("\u{7F}")

    /// A palette standing in for content lists suggestions and stays put.
    private var isInline: Bool { placement != .floating }

    private var promptCommand: PaneCommand? {
        guard let promptID else { return nil }
        return sections.lazy.flatMap(\.commands).first { $0.id == promptID && $0.isEnabled && $0.prompt != nil }
    }

    var body: some View {
        let command = promptCommand
        let prompt = command?.prompt?()
        let results = results(for: prompt)
        let shape = RoundedRectangle(cornerRadius: PaneMetrics.paletteRadius, style: .continuous)

        VStack(spacing: 8) {
            field(command: command, prompt: prompt, results: results)
            if let prompt, prompt.note != nil || refusal != nil {
                // The note keeps its place under the field, and a refusal comes and goes below it.
                VStack(spacing: 0) {
                    if let note = prompt.note {
                        noteLine(note)
                    }
                    if let refusal {
                        refusalLine(refusal)
                    }
                }
            }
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
        .font(.pane)
        .padding(8)
        .background {
            // Over the panes the palette floats, so it casts a shadow. In an empty tab it sits on the window.
            // In an empty pane the pane is its surface.
            if placement != .pane {
                shape
                    .fill(Color.paneSurface)
                    .shadow(color: .black.opacity(isInline ? 0 : 0.2), radius: 16, y: 16)
                Color.clear
                    .paneSurface(shape, outline: .none)
            }
        }
        .frame(maxWidth: PaneMetrics.paletteWidth)
        .frame(maxHeight: PaneMetrics.paletteMaxHeight, alignment: .top)
        .onAppear {
            query = prompt?.text ?? ""
            // A refusal is of text typed here, and nothing has been yet.
            if refusal != nil { refusal = nil }
            isFieldFocused = isActive
        }
        .onChange(of: isActive) {
            isFieldFocused = isActive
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
            // What a prompt said was about the text as it was.
            if refusal != nil { refusal = nil }
        }
    }

    private func results(for prompt: PaneCommandPrompt?) -> [PaneCommandSection] {
        if let prompt {
            return PaneCommandFilter.results(in: prompt.sections, matching: query)
        }
        return PaneCommandFilter.results(in: sections, matching: query, listing: isInline ? .suggested : .available)
    }

    // MARK: Field

    private func field(
        command: PaneCommand?, prompt: PaneCommandPrompt?, results: [PaneCommandSection]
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
                    .foregroundStyle(Color.paneSecondaryLabel)
                    .frame(width: 24, height: 24)
                    .accessibilityHidden(true)
            }
            TextField(
                placeholder, text: $query, selection: $selection,
                prompt: Text(placeholder).foregroundStyle(Color.paneTertiaryLabel)
            )
                .textFieldStyle(.plain)
                .foregroundStyle(Color.paneLabel)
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
        .background(Color.paneWell, in: RoundedRectangle(cornerRadius: 8))
        // Typing always goes to the palette while it is up. Something else can borrow focus, such as renaming
        // a tab in the tab bar, and the field takes it back when that ends.
        .holdsKeyboardFocus(isEnabled: isActive)
    }

    /// A prompt's own line, such as where a new item will go. It is quieter than a row and is not one, so it
    /// can't be pointed at, selected or run.
    private func noteLine(_ note: PaneLabel) -> some View {
        HStack(spacing: 8) {
            if let icon = note.icon {
                PaneIconView(icon)
            }
            Text(note.title)
                .foregroundStyle(Color.paneSecondaryLabel)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 16)
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    /// What a prompt said about the text it refused. It is a line of its own between the field and the results,
    /// not a row, so it can't be pointed at, selected or run.
    private func refusalLine(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 12))
                .foregroundStyle(Color.orange)
                .frame(width: 16)
                .accessibilityHidden(true)
            Text(message)
                .foregroundStyle(Color.paneLabel)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    // MARK: Results

    /// Rows are 16 points tall and 8 apart. The gap is drawn as padding inside each row, so a row's frame covers
    /// its highlight and scrolling a row into view shows all of it.
    private func list(_ results: [PaneCommandSection]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(results.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 0) {
                    if !section.title.isEmpty {
                        Text(section.title)
                            .foregroundStyle(Color.paneTertiaryLabel)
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

    private func row(_ command: PaneCommand) -> some View {
        Button {
            run(command)
        } label: {
            HStack(spacing: 8) {
                if let icon = command.listIcon {
                    PaneIconView(icon)
                }
                Text(command.title)
                    .foregroundStyle(Color.paneLabel)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let shortcut = command.shortcut {
                    HStack(spacing: 0) {
                        ForEach(Array(PaneShortcutGlyphs.glyphs(for: shortcut).enumerated()), id: \.offset) { _, glyph in
                            Text(glyph).frame(width: 16)
                        }
                    }
                    .foregroundStyle(Color.paneTertiaryLabel)
                }
                // The chevron marks a command that asks for more. Every row keeps its place, so the shortcuts
                // line up whether or not a row has one.
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.paneSecondaryLabel)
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

    private func run(_ command: PaneCommand) {
        guard command.isEnabled else { return }
        // Choosing a command that needs input shows its prompt. Inside a prompt, a choice is the input.
        if command.prompt != nil, promptCommand == nil {
            promptID = command.id
            return
        }
        finish()
        command.action()
    }

    private func submit(prompt: PaneCommandPrompt?, results: [PaneCommandSection]) {
        if let command = results.flatMap(\.commands).first(where: { $0.id == selectedID }) {
            run(command)
        } else if let prompt, prompt.submit != nil {
            if onSubmit(prompt, query) {
                query = ""
                selectedID = nil
            } else {
                // Text that is refused stays as it is, to be put right. Return selects all of a field's text
                // on a Mac, where the next key would replace it, so the caret goes back after the text. The
                // field selects its text once this has returned, so the caret is moved after that.
                Task { @MainActor in
                    selection = TextSelection(insertionPoint: query.endIndex)
                }
            }
        }
    }

    private func finish() {
        query = ""
        selectedID = nil
        onDismiss()
    }

    private func moveSelection(by offset: Int, in results: [PaneCommandSection]) {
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
