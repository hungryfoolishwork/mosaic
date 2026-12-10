import Combine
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
///
/// A prompt that searches (`PaneCommandPrompt.search`) is asked for its results each time the palette draws.
/// They can arrive, or change, with no key pressed, so the row return runs is worked out from what is listed
/// now (`selection(_:in:isTyping:)`).
///
/// In a prompt that completes (`PaneCommandPrompt.completes`), Tab puts the text the selected row stands for
/// in the field, which is the row return would run. Everywhere else Tab is left to the field.
///
/// What a key does is worked out when it is pressed, from the palette's state as it is then (`listing`), and
/// never from what the palette had listed or selected when it was last drawn: two keys can arrive between
/// one drawing and the next. Return has a further step. SwiftUI keeps the action a text field was given for
/// return until the field itself next changes, however often the palette around it is drawn again, so that
/// action is often one an earlier drawing made, with the sections and bindings of that time. It only passes
/// return on (`returns`), to the palette as it was last drawn.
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
    /// The row the arrow keys or the pointer last chose, and the text it was chosen in. It may have left the
    /// list since: `listing` works out the row that is selected now.
    @State private var chosen: (id: String, text: String)?
    /// The row to scroll into view. Only the arrow keys set it, so pointing at a row doesn't move the list.
    @State private var revealedID: String?
    /// Each press of return in the field, passed on from the field's own action to the palette as it was
    /// last drawn.
    @State private var returns = PassthroughSubject<Void, Never>()
    @FocusState private var isFieldFocused: Bool

    /// What the delete key sends on a Mac keyboard. `KeyEquivalent.delete` is the backspace character, which
    /// a hardware keyboard sends instead.
    private static let backspace = KeyEquivalent("\u{7F}")
    /// What Tab sends while Shift is held.
    private static let backTab = KeyEquivalent("\u{19}")

    /// A palette standing in for content lists suggestions and stays put.
    private var isInline: Bool { placement != .floating }

    private var promptCommand: PaneCommand? {
        guard let promptID else { return nil }
        return sections.lazy.flatMap(\.commands).first { $0.id == promptID && $0.isEnabled && $0.prompt != nil }
    }

    /// The row that was chosen, for as long as the text is the text it was chosen in. Typing makes the best
    /// match the one to run again, from the letter that is typed and not from when the palette next draws.
    private var chosenID: String? {
        chosen?.text == query ? chosen?.id : nil
    }

    /// The prompt that is showing, the rows that are listed and the row that is selected, as the palette's
    /// state stands when this is asked. `body` draws them, and each key asks again when it is pressed.
    private var listing: (prompt: PaneCommandPrompt?, results: [PaneCommandSection], selectedID: String?) {
        let prompt = promptCommand?.prompt?()
        let results = results(for: prompt)
        return (prompt, results, Self.selection(chosenID, in: results, isTyping: isTyping(for: prompt)))
    }

    var body: some View {
        let command = promptCommand
        let (prompt, results, selectedID) = listing
        let shape = RoundedRectangle(cornerRadius: PaneMetrics.paletteRadius, style: .continuous)

        VStack(spacing: 8) {
            field(command: command, placeholder: prompt?.placeholder ?? placeholder)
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
                    list(results, selectedID: selectedID)
                    ScrollViewReader { proxy in
                        ScrollView { list(results, selectedID: selectedID) }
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
            chosen = nil
        }
        .onChange(of: query) {
            // Typing selects the best match, so return runs it straight away. A prompt that takes the text
            // itself leaves the choice to the arrow keys. A row chosen in the text as it is now was chosen
            // after the typing, and stays. Any other is forgotten, so it doesn't come back with its text.
            if chosen?.text != query { chosen = nil }
            // What a prompt said was about the text as it was.
            if refusal != nil { refusal = nil }
        }
    }

    private func results(for prompt: PaneCommandPrompt?) -> [PaneCommandSection] {
        if let prompt {
            return prompt.results(matching: query)
        }
        return PaneCommandFilter.results(in: sections, matching: query, listing: isInline ? .suggested : .available)
    }

    /// Whether what is in the field is narrowing the list, so the best match is the one to run. Text typed
    /// for a prompt that takes it is not: it is the prompt's.
    private func isTyping(for prompt: PaneCommandPrompt?) -> Bool {
        !query.isEmpty && prompt?.submit == nil
    }

    /// The row that is selected, which is the one return runs: the row that was chosen while it is still
    /// listed and can run, and otherwise the best match for what is being typed. With nothing typed and
    /// nothing chosen, no row is.
    ///
    /// - Parameters:
    ///   - chosen: The ID of the row the arrow keys or the pointer last chose.
    ///   - isTyping: Whether the results are narrowed by text in the field.
    static func selection(_ chosen: String?, in results: [PaneCommandSection], isTyping: Bool) -> String? {
        let commands = results.lazy.flatMap(\.commands).filter(\.isEnabled)
        if let chosen, commands.contains(where: { $0.id == chosen }) { return chosen }
        return isTyping ? commands.first?.id : nil
    }

    // MARK: Field

    /// The field, with the prompt's command ahead of the text as a token.
    ///
    /// None of its actions is handed what is listed or selected: each asks for it when it runs (`listing`).
    private func field(command: PaneCommand?, placeholder: String) -> some View {
        HStack(spacing: 0) {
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
                .onSubmit { returns.send() }
                .onReceive(returns) { submit() }
                .onKeyPress(.downArrow) {
                    moveSelection(by: 1)
                    return .handled
                }
                .onKeyPress(.upArrow) {
                    moveSelection(by: -1)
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
                .onKeyPress(keys: [.tab, Self.backTab]) { press in
                    // Only a prompt that completes has the key. It keeps it with nothing to complete to, and
                    // with Shift held, so the keyboard never leaves a path that is half typed.
                    guard Self.keepsTab(for: promptCommand?.prompt?()) else { return .ignored }
                    if press.key == .tab, !press.modifiers.contains(.shift) {
                        complete()
                    }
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
    private func list(_ results: [PaneCommandSection], selectedID: String?) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(results.enumerated()), id: \.offset) { _, section in
                VStack(alignment: .leading, spacing: 0) {
                    if !section.title.isEmpty {
                        Text(section.title)
                            .foregroundStyle(Color.paneTertiaryLabel)
                            .padding(.vertical, 4)
                    }
                    ForEach(section.commands) { command in
                        row(command, isSelected: selectedID == command.id)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ command: PaneCommand, isSelected: Bool) -> some View {
        Button {
            run(command)
        } label: {
            HStack(spacing: 8) {
                if let icon = command.listIcon {
                    PaneIconView(icon)
                }
                HStack(spacing: 0) {
                    Text(command.title)
                        .foregroundStyle(Color.paneLabel)
                        .lineLimit(1)
                        .layoutPriority(1)
                    if let detail = command.detail {
                        PaneCommandDetail(detail, gap: 8)
                    }
                }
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
            if isSelected {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.06))
                    .padding(.horizontal, -8)
            }
        }
        .onHover { isHovering in
            if isHovering, command.isEnabled { chosen = (command.id, query) }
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

    /// What return does: runs the selected row, or with none selected gives a prompt that takes text what
    /// was typed.
    private func submit() {
        let (prompt, results, selectedID) = listing
        if let command = results.flatMap(\.commands).first(where: { $0.id == selectedID }) {
            run(command)
        } else if let prompt, prompt.submit != nil {
            if onSubmit(prompt, query) {
                query = ""
                chosen = nil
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
        chosen = nil
        onDismiss()
    }

    /// Puts the text the selected row stands for in the field, with the caret after it, so what is typed next
    /// carries on from it. The new text is narrowed by like any other, and its best match is selected.
    private func complete() {
        let (_, results, selectedID) = listing
        guard let completion = Self.completion(of: selectedID, in: results, replacing: query) else { return }
        query = completion
        selection = TextSelection(insertionPoint: completion.endIndex)
    }

    /// Whether Tab is the palette's to answer: only in a prompt that completes with it. In every other prompt,
    /// and with no prompt showing, the key is the field's own.
    static func keepsTab(for prompt: PaneCommandPrompt?) -> Bool {
        prompt?.completes == true
    }

    /// What Tab puts in the field: the completion of the selected row, which is the row return would run.
    /// Nil when no row is selected, when the selected row has nothing to complete to, and when the field
    /// already holds it.
    ///
    /// - Parameters:
    ///   - selected: The ID of the selected row (`selection(_:in:isTyping:)`).
    ///   - text: What is in the field.
    static func completion(of selected: String?, in results: [PaneCommandSection], replacing text: String) -> String? {
        guard let selected,
              let command = results.lazy.flatMap(\.commands).first(where: { $0.id == selected && $0.isEnabled }),
              let completion = command.completion, completion != text
        else { return nil }
        return completion
    }

    /// Moves the selection `offset` rows on from the row that is selected now.
    private func moveSelection(by offset: Int) {
        let (_, results, selectedID) = listing
        guard let moved = Self.selection(movedBy: offset, from: selectedID, in: results) else { return }
        chosen = (moved, query)
        revealedID = moved
    }

    /// The row an arrow key moves the selection to: `offset` rows on from the selected one among the rows
    /// that can run, stopping at either end. With no row selected, down takes the first and up the last.
    /// Nil when there is no row to select.
    static func selection(movedBy offset: Int, from selected: String?, in results: [PaneCommandSection]) -> String? {
        let commands = results.flatMap(\.commands).filter(\.isEnabled)
        guard !commands.isEmpty else { return nil }
        if let current = commands.firstIndex(where: { $0.id == selected }) {
            return commands[min(max(current + offset, 0), commands.count - 1)].id
        }
        return (offset > 0 ? commands.first : commands.last)?.id
    }
}

/// A command's detail in a row of a list, after its title: quieter than the title, and in what room the title
/// leaves. When that is too little for all of it, it keeps its end, which for a path is the part nearest the
/// file. When it is too little to say anything, it is left out, and the title has the row as it would with no
/// detail.
struct PaneCommandDetail: View {
    private let detail: String
    private let gap: CGFloat

    /// - Parameter gap: How far the detail stands from the title, which it brings with it. Put it right
    ///   after the title, with no spacing between them.
    init(_ detail: String, gap: CGFloat) {
        self.detail = detail
        self.gap = gap
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            text.fixedSize().padding(.leading, gap)
            text.frame(idealWidth: Self.leastWidth).padding(.leading, gap)
            Color.clear.frame(width: 0, height: 0)
        }
    }

    private var text: some View {
        Text(detail)
            .foregroundStyle(Color.paneSecondaryLabel)
            .lineLimit(1)
            .truncationMode(.head)
    }

    /// The least room a detail is cut short to fit.
    private static let leastWidth: CGFloat = 48
}
