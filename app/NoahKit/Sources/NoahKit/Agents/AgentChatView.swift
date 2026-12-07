import SwiftUI
import NoahProtocol
import PaneKit

/// A conversation with a folder's agent: what was said, the answers the agent offers, the tools it asks to
/// use, and a field to write in.
struct AgentChatView: View {
    @Bindable var chat: AgentChat
    /// What the agent is called: its folder's name.
    let name: String
    let context: PaneContext<Route>

    @FocusState private var isWriting: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: Metrics.spacing) {
                    if chat.hasEarlier {
                        Button("Show Earlier Messages") {
                            Task { await chat.loadEarlier() }
                        }
                        .buttonStyle(.plain)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.bottom, 8)
                    }
                    ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, message in
                        if Self.startsNewStretch(message, after: index > 0 ? chat.messages[index - 1] : nil) {
                            Text(message.date, format: Self.timeFormat(for: message.date))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .padding(.top, index > 0 ? 8 : 0)
                                .padding(.bottom, 4)
                        }
                        if let approval = message.approval {
                            ApprovalCard(message: message, approval: approval, canDecide: chat.isRunning) { allow in
                                Task { await chat.decide(message, allow: allow) }
                            }
                        } else {
                            MessageBubble(message: message)
                        }
                    }
                    if !chat.choices.isEmpty {
                        ChoiceButtons(choices: chat.choices, isEnabled: chat.isRunning) { choice in
                            Task { await chat.send(choice) }
                        }
                    }
                }
                .padding(16)
                .frame(maxWidth: .infinity)
            }
            // Opens at the newest message, and stays there as more arrive.
            .defaultScrollAnchor(.bottom)
            .overlay {
                if chat.isLoaded, chat.messages.isEmpty {
                    ContentUnavailableView(
                        "No Messages", systemImage: "bubble.left",
                        description: Text(chat.isRunning ? "Write to \(name) below." : "Nothing has been said to \(name) yet.")
                    )
                }
            }
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: context.isFocused, initial: true) { _, isFocused in
            #if os(macOS)
            // The pane is for writing in, so having the focus means the field has it.
            if isFocused, chat.isRunning { isWriting = true }
            #endif
        }
    }

    /// What is under the conversation: the field, or why there isn't one.
    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let activity = chat.activity {
                Text(activity)
                    .lineLimit(1)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("\(name) is busy: \(activity)")
            } else if let failure = chat.failure {
                Text(failure)
                    .foregroundStyle(.secondary)
            }
            if chat.isRunning {
                field
            } else if !chat.isReachable {
                Text("The Mac \(name) is on can’t be reached.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Metrics.fieldHeight)
            } else {
                notRunning
            }
        }
        .font(.callout)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .padding(.bottom, 12)
    }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField("Message", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...8)
                .focused($isWriting)
                .onSubmit(send)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: Metrics.fieldHeight)
                .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: Metrics.fieldHeight / 2))
            Button("Send", systemImage: "arrow.up.circle.fill", action: send)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .font(.system(size: 28))
                .foregroundStyle(canSend ? Color.agentAccent : Color.primary.opacity(0.2))
                .frame(height: Metrics.fieldHeight)
                .disabled(!canSend)
        }
    }

    /// In place of the field when no session speaks for the folder: how to start one.
    private var notRunning: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(name) isn’t running. Start a session in its folder, in a terminal on its Mac:")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text(Self.startCommand)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                Spacer(minLength: 8)
                Button.copy { Pasteboard.copy(Self.startCommand) }
                    .controlSize(.small)
            }
            .padding(.horizontal, 12)
            .frame(minHeight: Metrics.fieldHeight)
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10))
        }
    }

    private var canSend: Bool {
        !chat.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func send() {
        guard canSend else { return }
        Task { await chat.sendDraft() }
        isWriting = true
    }

    /// Whether a message gets the time above it: the first one, and any that comes a while after the last.
    static func startsNewStretch(_ message: ChatMessage, after previous: ChatMessage?) -> Bool {
        guard let previous else { return true }
        return message.date.timeIntervalSince(previous.date) > 15 * 60
    }

    /// The time alone for today's messages, and the day with it for older ones.
    private static func timeFormat(for date: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(date)
            ? .dateTime.hour().minute()
            : .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()
    }

    /// What starts a session as the folder's agent, picking its last conversation back up.
    static let startCommand = "noah-claude --continue"

    enum Metrics {
        static let spacing: CGFloat = 8
        static let fieldHeight: CGFloat = 36
        /// How far a bubble stays from the side it doesn't belong to.
        static let inset: CGFloat = 80
        static let radius: CGFloat = 16
    }
}

extension Color {
    /// The blue of what the owner wrote, and of the answers an agent offers.
    static let agentAccent = Color.hex(0x0088FF)
}

// MARK: Messages

/// One message: the owner's on the trailing side, the agent's on the leading.
private struct MessageBubble: View {
    let message: ChatMessage

    @Environment(\.colorScheme) private var colorScheme

    private var isOwn: Bool { message.author == .user }
    /// Barely there on white. On black it needs more to show at all.
    private var agentFill: Color { Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.03) }

    var body: some View {
        HStack(spacing: 0) {
            if isOwn { Spacer(minLength: AgentChatView.Metrics.inset) }
            Text(Self.styled(message.text))
                .font(.body)
                .foregroundStyle(isOwn ? Color.white : Color.primary.opacity(0.85))
                .tint(isOwn ? Color.white : Color.agentAccent)
                .textSelection(.enabled)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(
                    isOwn ? Color.agentAccent : agentFill, in: .rect(cornerRadius: AgentChatView.Metrics.radius)
                )
            if !isOwn { Spacer(minLength: AgentChatView.Metrics.inset) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(isOwn ? "You: \(message.text)" : message.text)
    }

    /// A message's Markdown, as far as it goes within a line: emphasis, code and links. A reply is a few
    /// sentences, and the line breaks in it are kept as they were written.
    static func styled(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

/// The answers an agent offers under its question. Tapping one sends it as the next message.
private struct ChoiceButtons: View {
    let choices: [String]
    let isEnabled: Bool
    let choose: (String) -> Void

    var body: some View {
        HStack(spacing: 0) {
            // Side by side while they fit, and one under another when they don't.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 4) { buttons }
                VStack(alignment: .leading, spacing: 4) { buttons }
            }
            Spacer(minLength: 0)
        }
    }

    private var buttons: some View {
        ForEach(choices, id: \.self) { choice in
            Button {
                choose(choice)
            } label: {
                Text(choice)
                    .lineLimit(2)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .foregroundStyle(Color.agentAccent)
                    .background(Color.agentAccent.opacity(0.1), in: .rect(cornerRadius: AgentChatView.Metrics.radius))
                    .contentShape(.rect(cornerRadius: AgentChatView.Metrics.radius))
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
        }
    }
}

/// A tool the agent wants to use, with the buttons that answer it while it is waiting.
private struct ApprovalCard: View {
    let message: ChatMessage
    let approval: Approval
    /// Whether a session is there to be told the answer.
    let canDecide: Bool
    let decide: (_ allow: Bool) -> Void

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Label(approval.tool, systemImage: "hammer")
                    .font(.callout.weight(.semibold))
                if !message.text.isEmpty {
                    Text(message.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !approval.preview.isEmpty {
                    Text(approval.preview)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(6)
                        .textSelection(.enabled)
                }
                if approval.state == .pending {
                    HStack(spacing: 4) {
                        Button("Allow") { decide(true) }
                            .buttonStyle(AnswerButtonStyle(isProminent: true))
                        Button("Deny") { decide(false) }
                            .buttonStyle(AnswerButtonStyle(isProminent: false))
                    }
                    .disabled(!canDecide)
                } else {
                    Text(Self.word(for: approval.state))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            .foregroundStyle(Color.primary.opacity(0.85))
            .padding(12)
            .frame(maxWidth: 420, alignment: .leading)
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: AgentChatView.Metrics.radius))
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .contain)
    }

    static func word(for state: Approval.State) -> String {
        switch state {
        case .pending: "Waiting"
        case .allowed: "Allowed"
        case .denied: "Denied"
        case .expired: "No longer waiting"
        }
    }
}

/// Allow and Deny: the shape of the answers an agent offers, with Allow filled in.
private struct AnswerButtonStyle: ButtonStyle {
    let isProminent: Bool

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.medium)
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .foregroundStyle(isProminent ? Color.white : Color.agentAccent)
            .background(
                isProminent ? Color.agentAccent : Color.agentAccent.opacity(0.1),
                in: .rect(cornerRadius: AgentChatView.Metrics.radius)
            )
            .contentShape(.rect(cornerRadius: AgentChatView.Metrics.radius))
            .opacity(configuration.isPressed ? 0.7 : isEnabled ? 1 : 0.4)
    }
}
