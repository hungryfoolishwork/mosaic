import SwiftUI

/// The command palette: a field that filters commands, with the results listed below it.
///
/// Over the panes it lists every command that can run. In an empty tab or pane it lists the suggested ones, as
/// a starting point. Up and down move the selection, return runs it and escape dismisses the palette.
///
/// A command that needs further input turns the field into its prompt: the command's title becomes a token and
/// what is typed next goes to the command. Deleting past the start of the text leaves the prompt.
///
/// On a phone the palette is compact: its rows are sized for a finger, and the field sits below the list, next
/// to the keyboard. See `isCompact`.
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
    /// Lays the palette out for a phone: the list above the field, sections divided by a line instead of a
    /// heading, and no shortcut glyphs. The first section is the one nearest the field. A compact palette
    /// standing in for content waits to be tapped before it brings up the keyboard.
    var isCompact = false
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

    /// A palette standing in for content lists suggestions and stays put.
    private var isInline: Bool { placement != .floating }

    private var metrics: Metrics { isCompact ? .compact : .regular }

    /// Whether the field takes the keyboard as soon as the palette shows.
    private var focusesOnAppear: Bool { isActive && !(isCompact && isInline) }

    /// The sizes that differ between a palette for a pointer and one for a finger.
    private struct Metrics {
        var font: Font
        var iconSize: CGFloat
        /// The height of a row's content. `rowPadding` is added above and below it.
        var rowHeight: CGFloat
        var rowPadding: CGFloat
        var rowSpacing: CGFloat
        var sectionSpacing: CGFloat
        var fieldHeight: CGFloat
        var fieldRadius: CGFloat
        var padding: CGFloat
        var radius: CGFloat

        static let regular = Metrics(
            font: .pane, iconSize: 16, rowHeight: 16, rowPadding: 4, rowSpacing: 8, sectionSpacing: 16,
            fieldHeight: 24, fieldRadius: 8, padding: 8, radius: PaneMetrics.paletteRadius
        )
        static let compact = Metrics(
            font: .system(size: 16), iconSize: 24, rowHeight: 24, rowPadding: 10, rowSpacing: 12, sectionSpacing: 8,
            fieldHeight: 36, fieldRadius: 22, padding: 12, radius: 30
        )
    }

    private var promptCommand: PaneCommand? {
        guard let promptID else { return nil }
        return sections.lazy.flatMap(\.commands).first { $0.id == promptID && $0.isEnabled && $0.prompt != nil }
    }

    var body: some View {
        let command = promptCommand
        let prompt = command?.prompt?()
        let results = results(for: prompt)
        let metrics = metrics
        let shape = RoundedRectangle(cornerRadius: metrics.radius, style: .continuous)

        VStack(spacing: 8) {
            if !isCompact {
                field(command: command, prompt: prompt, results: results)
            }
            if !results.isEmpty {
                // The list is as tall as its rows until it runs out of room, then it scrolls.
                ViewThatFits(in: .vertical) {
                    list(results)
                    ScrollViewReader { proxy in
                        ScrollView { list(results) }
                            .scrollIndicators(.hidden)
                            // A compact list starts at the end nearest the field.
                            .defaultScrollAnchor(isCompact ? .bottom : .top)
                            .onChange(of: revealedID) { _, id in
                                if let id { proxy.scrollTo(id) }
                            }
                    }
                }
            }
            if isCompact {
                field(command: command, prompt: prompt, results: results)
            }
        }
        .font(metrics.font)
        .padding(metrics.padding)
        .background {
            // Over the panes the palette floats, so it casts a shadow. In an empty tab it sits on the window.
            // In an empty pane the pane is its surface, as is the screen for either on a phone.
            if placement == .floating || (placement == .tab && !isCompact) {
                shape
                    .fill(Color.paneSurface)
                    .shadow(color: .black.opacity(isInline ? 0 : 0.2), radius: 16, y: isCompact ? 8 : 16)
                Color.clear
                    .paneSurface(shape, outline: .none)
            }
        }
        // A compact palette is as wide and as tall as the room it is given.
        .frame(maxWidth: isCompact ? .infinity : PaneMetrics.paletteWidth)
        .frame(maxHeight: isCompact ? nil : PaneMetrics.paletteMaxHeight, alignment: .top)
        .onAppear {
            query = prompt?.text ?? ""
            isFieldFocused = focusesOnAppear
        }
        .onChange(of: isActive) {
            isFieldFocused = focusesOnAppear
        }
        .onChange(of: promptID) {
            query = promptCommand?.prompt?().text ?? ""
            selectedID = nil
            // A prompt asks for typing, so it brings up the keyboard even where the palette waits for a tap.
            if isCompact, promptID != nil, isActive {
                isFieldFocused = true
            }
        }
        .onChange(of: query) {
            // Typing selects the best match, so return runs it straight away. A prompt that takes the text
            // itself leaves the choice to the arrow keys.
            let prompt = promptCommand?.prompt?()
            let matches = self.results(for: prompt).flatMap(\.commands)
            selectedID = query.isEmpty || prompt?.submit != nil ? nil : matches.first(where: \.isEnabled)?.id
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

        let metrics = metrics

        return HStack(spacing: 0) {
            if let command {
                Text(command.title)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .padding(.horizontal, isCompact ? 12 : 8)
                    .frame(height: metrics.fieldHeight)
                    .background(Color.indigo, in: RoundedRectangle(cornerRadius: isCompact ? metrics.fieldHeight / 2 : 4))
                    .fixedSize()
                    .padding(.trailing, 8)
            } else {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(Color.paneSecondaryLabel)
                    .frame(width: isCompact ? 32 : 24, height: metrics.fieldHeight)
                    .accessibilityHidden(true)
            }
            TextField(placeholder, text: $query, prompt: Text(placeholder).foregroundStyle(Color.paneTertiaryLabel))
                .textFieldStyle(.plain)
                .foregroundStyle(Color.paneLabel)
                .focused($isFieldFocused)
                .frame(height: metrics.fieldHeight)
                #if os(iOS)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .submitLabel(prompt?.submit == nil ? .go : .done)
                #endif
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
        .background(Color.paneWell, in: RoundedRectangle(cornerRadius: metrics.fieldRadius))
        // Typing always goes to the palette while it is up. Something else can borrow focus, such as renaming
        // a tab in the tab bar, and the field takes it back when that ends.
        .holdsKeyboardFocus(isEnabled: isActive)
    }

    // MARK: Results

    /// Rows are 16 points tall and 8 apart. The gap is drawn as padding inside each row, so a row's frame covers
    /// its highlight and scrolling a row into view shows all of it.
    ///
    /// A compact list has its sections in reverse, so the first is nearest the field below, and tells them
    /// apart with a line instead of a heading.
    private func list(_ results: [PaneCommandSection]) -> some View {
        let sections = isCompact ? results.reversed() : results

        return VStack(alignment: .leading, spacing: metrics.sectionSpacing) {
            ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
                if isCompact, index > 0 {
                    Color.paneSeparator
                        .frame(height: 1)
                        .accessibilityHidden(true)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if !isCompact, !section.title.isEmpty {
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
        .padding(.horizontal, isCompact ? 14 : 8)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func row(_ command: PaneCommand) -> some View {
        Button {
            run(command)
        } label: {
            HStack(spacing: metrics.rowSpacing) {
                if let icon = command.icon {
                    PaneIconView(icon, size: metrics.iconSize)
                }
                Text(command.title)
                    .foregroundStyle(Color.paneLabel)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // A phone has no keys to press, so it leaves the shortcuts out.
                if let shortcut = command.shortcut, !isCompact {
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
                    .font(.system(size: isCompact ? 13 : 10, weight: .medium))
                    .foregroundStyle(Color.paneSecondaryLabel)
                    .frame(width: 16)
                    .opacity(command.prompt == nil ? 0 : 1)
                    .accessibilityHidden(true)
            }
            .frame(height: metrics.rowHeight)
            .padding(.vertical, metrics.rowPadding)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!command.isEnabled)
        .opacity(command.isEnabled ? 1 : 0.4)
        .background {
            if selectedID == command.id {
                RoundedRectangle(cornerRadius: isCompact ? 12 : 6)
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
