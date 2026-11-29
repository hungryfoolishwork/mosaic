import SwiftUI

/// The command palette: a field that filters commands, with the results listed below it.
///
/// Before anything is typed it lists the suggested commands in their sections. Up and down move the selection,
/// return runs it and escape dismisses the palette.
struct PanelCommandPalette: View {
    let sections: [PanelCommandSection]
    let placeholder: String
    /// False for the palette shown in an empty tab, which stays put.
    let isDismissible: Bool
    let onDismiss: () -> Void

    @State private var query = ""
    @State private var selectedID: String?
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        let results = PanelCommandFilter.results(in: sections, matching: query)
        let shape = RoundedRectangle(cornerRadius: PanelMetrics.paletteRadius, style: .continuous)

        VStack(spacing: 8) {
            field(results)
            if !results.isEmpty {
                ViewThatFits(in: .vertical) {
                    list(results)
                    ScrollView { list(results) }
                }
            }
        }
        .font(.panel)
        .padding(8)
        .frame(maxWidth: PanelMetrics.paletteWidth)
        .background {
            shape
                .fill(Color.panelSurface)
                .shadow(color: .black.opacity(0.2), radius: 16, y: 16)
        }
        .panelSurface(shape, isRaised: true)
        .onAppear { isFieldFocused = true }
        .onChange(of: query) {
            // Typing selects the best match, so return runs it straight away.
            let matches = PanelCommandFilter.results(in: sections, matching: query)
            selectedID = query.isEmpty ? nil : matches.first?.commands.first?.id
        }
    }

    // MARK: Field

    private func field(_ results: [PanelCommandSection]) -> some View {
        TextField(placeholder, text: $query, prompt: Text(placeholder).foregroundStyle(.tertiary))
            .textFieldStyle(.plain)
            .focused($isFieldFocused)
            .padding(8)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8).strokeBorder(Color.panelSeparator, lineWidth: 1)
            }
            // Typing always goes to the palette while it is up. Something else can borrow focus, such as
            // renaming a tab, and the field takes it back when that ends.
            .holdsKeyboardFocus()
            .onSubmit { runSelection(in: results) }
            .onKeyPress(.downArrow) {
                moveSelection(by: 1, in: results)
                return .handled
            }
            .onKeyPress(.upArrow) {
                moveSelection(by: -1, in: results)
                return .handled
            }
            .onKeyPress(.escape) {
                guard isDismissible else { return .ignored }
                onDismiss()
                return .handled
            }
    }

    // MARK: Results

    private func list(_ results: [PanelCommandSection]) -> some View {
        VStack(alignment: .leading, spacing: 24) {
            ForEach(results) { section in
                VStack(alignment: .leading, spacing: 8) {
                    if !section.title.isEmpty {
                        Text(section.title)
                            .foregroundStyle(.tertiary)
                    }
                    ForEach(section.commands) { command in
                        row(command)
                    }
                }
            }
        }
        .padding(8)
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
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if let shortcut = command.shortcut {
                    HStack(spacing: 0) {
                        ForEach(Array(PanelShortcutGlyphs.glyphs(for: shortcut).enumerated()), id: \.offset) { _, glyph in
                            Text(glyph).frame(width: 16)
                        }
                    }
                    .foregroundStyle(.tertiary)
                }
            }
            .contentShape(Rectangle().inset(by: -4))
        }
        .buttonStyle(.plain)
        .disabled(!command.isEnabled)
        .opacity(command.isEnabled ? 1 : 0.4)
        .background {
            if selectedID == command.id {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.primary.opacity(0.06))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -4)
            }
        }
        .onHover { isHovering in
            if isHovering, command.isEnabled { selectedID = command.id }
        }
    }

    // MARK: Actions

    private func run(_ command: PanelCommand) {
        guard command.isEnabled else { return }
        query = ""
        selectedID = nil
        onDismiss()
        command.action()
    }

    private func runSelection(in results: [PanelCommandSection]) {
        let commands = results.flatMap(\.commands)
        guard let command = commands.first(where: { $0.id == selectedID }) else { return }
        run(command)
    }

    private func moveSelection(by offset: Int, in results: [PanelCommandSection]) {
        let commands = results.flatMap(\.commands).filter(\.isEnabled)
        guard !commands.isEmpty else { return }
        guard let current = commands.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = (offset > 0 ? commands.first : commands.last)?.id
            return
        }
        selectedID = commands[min(max(current + offset, 0), commands.count - 1)].id
    }
}
