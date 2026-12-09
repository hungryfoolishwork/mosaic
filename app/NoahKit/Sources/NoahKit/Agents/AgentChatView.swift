import SwiftUI
import NoahProtocol
import PaneKit

/// A conversation with a folder's agent: what was said, the answers the agent offers, the tools it asks to
/// use, and a field to write in.
///
/// It is drawn two ways. On a Mac it follows the `macOS/Message` component of the mocks: small bubbles in a
/// pane that is one of several. On a phone or a tablet it follows "Pane · Agent" on the mocks' Mobile page:
/// bubbles the size of the system's, and a glass field the conversation scrolls under.
struct AgentChatView: View {
    @Bindable var chat: AgentChat
    /// What the agent is called: its folder's name.
    let name: String
    let context: PaneContext<Route>

    @FocusState private var isWriting: Bool
    #if os(macOS)
    /// Where the caret is in the message.
    @State private var selection: TextSelection?
    /// Whether the field is being given the keyboard because its pane came into use, until it has it.
    @State private var resumesWriting = false
    #endif

    var body: some View {
        layout
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onChange(of: context.isFocused, initial: true) { _, isFocused in
                // A pane that is no longer the one in use gives up the keyboard: on a Mac to whatever is in
                // the pane that is, such as a file's text, and on a phone because it was swiped away.
                if !isFocused { isWriting = false }
                #if os(macOS)
                // The pane is for writing in, so having the focus means the field has it.
                // A click in the field has given it the keyboard already, with the caret where the click was.
                if isFocused, chat.isRunning, !isWriting {
                    resumesWriting = true
                    isWriting = true
                } else {
                    resumesWriting = false
                }
                #endif
            }
            #if os(macOS)
            .onChange(of: isWriting) {
                guard isWriting, resumesWriting else { return }
                resumesWriting = false
                // A field selects all it holds when it is given the keyboard, and the next key would replace
                // a message that was being written. It goes on from the end instead.
                selection = TextSelection(insertionPoint: chat.draft.endIndex)
            }
            #endif
    }

    /// The conversation over the field. Where the field is glass it floats, and the conversation scrolls
    /// under it.
    @ViewBuilder
    private var layout: some View {
        #if os(iOS)
        conversation
            .scrollDismissesKeyboard(.interactively)
            .safeAreaBar(edge: .bottom, spacing: 0) { footer }
        #else
        VStack(spacing: 0) {
            conversation
            footer
        }
        #endif
    }

    private var conversation: some View {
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
                        Timestamp(date: message.date)
                            .padding(.top, index > 0 ? 8 : 0)
                            .padding(.bottom, Metrics.timestampGap)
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
    }

    /// What is under the conversation: the field, or why there isn't one.
    @ViewBuilder
    private var footer: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if let activity = chat.activity {
                    Text(activity)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("\(name) is busy: \(activity)")
                } else if let failure = chat.failure {
                    Text(failure)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, Metrics.margin)
            if chat.isRunning {
                field
                    .padding(.horizontal, fieldMargin)
            } else if !chat.isReachable {
                Text("The Mac \(name) is on can’t be reached.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: Metrics.fieldHeight)
                    .padding(.horizontal, Metrics.margin)
            } else {
                notRunning
                    .padding(.horizontal, Metrics.margin)
            }
        }
        .font(.callout)
        .padding(.top, 6)
        .padding(.bottom, footerBottom)
    }

    #if os(iOS)
    /// Whether there is a button to send with: while the field is being written in, and while it holds
    /// something that was written.
    private var showsSend: Bool { isWriting || canSend }

    /// How far the field stays from the sides. It moves out to make room for the button.
    private var fieldMargin: CGFloat { showsSend ? 8 : Metrics.margin }

    /// The space under the field. The pane's bar comes after it, or the keyboard, which wants a little more.
    private var footerBottom: CGFloat { isWriting ? 12 : 6 }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $chat.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.body)
                .lineLimit(1...8)
                .focused($isWriting)
                .onSubmit(send)
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .frame(minHeight: Metrics.fieldHeight)
                // The whole of the glass takes a tap, not only the line of text in it.
                .contentShape(.rect)
                .onTapGesture { isWriting = true }
                .glassEffect(.regular.interactive(), in: .rect(cornerRadius: Metrics.fieldHeight / 2))
            if showsSend {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 19, weight: .medium))
                        .foregroundStyle(canSend ? Color.white : Color.primary.opacity(0.25))
                        .frame(width: Metrics.fieldHeight, height: Metrics.fieldHeight)
                        .contentShape(.circle)
                }
                .buttonStyle(.plain)
                .glassEffect(canSend ? .regular.tint(.agentAccent).interactive() : .regular, in: .circle)
                .disabled(!canSend)
                .accessibilityLabel("Send")
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.25), value: showsSend)
        .animation(.snappy(duration: 0.25), value: canSend)
    }
    #else
    private var fieldMargin: CGFloat { Metrics.margin }
    private var footerBottom: CGFloat { 12 }

    private var field: some View {
        HStack(alignment: .bottom, spacing: 6) {
            TextField("Message", text: $chat.draft, selection: $selection, axis: .vertical)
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
    #endif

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
    static func timeFormat(for date: Date) -> Date.FormatStyle {
        Calendar.current.isDateInToday(date)
            ? .dateTime.hour().minute()
            : .dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute()
    }

    /// The day a message was written on, as it is said: today, yesterday, the weekday for the days before
    /// that, and the date once a week has gone by.
    static func day(of date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let days = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)
        ).day ?? 0
        var format = Date.FormatStyle(
            locale: calendar.locale ?? .autoupdatingCurrent, calendar: calendar, timeZone: calendar.timeZone
        )
        switch days {
        case 0:
            return "Today"
        case 1:
            return "Yesterday"
        case 2...6:
            format = format.weekday(.wide)
        default:
            format = format.weekday(.abbreviated).month(.abbreviated).day()
            if !calendar.isDate(date, equalTo: now, toGranularity: .year) {
                format = format.year()
            }
        }
        return date.formatted(format)
    }

    /// What starts a session as the folder's agent, picking its last conversation back up.
    static let startCommand = "noah-claude --continue"

    enum Metrics {
        static let spacing: CGFloat = 8
        /// How far the conversation and what is under it stay from the sides.
        static let margin: CGFloat = 16
        #if os(iOS)
        static let fieldHeight: CGFloat = 48
        /// How far a bubble stays from the side it doesn't belong to.
        static let inset: CGFloat = 32
        static let radius: CGFloat = 24
        /// The space inside a bubble, around its text.
        static let padding = CGSize(width: 16, height: 12)
        /// How strong an agent's words are, as a share of the label color.
        static let textOpacity = 1.0
        /// The space between a time and the message under it, on top of the space between messages.
        static let timestampGap: CGFloat = 0
        #else
        static let fieldHeight: CGFloat = 36
        /// How far a bubble stays from the side it doesn't belong to.
        static let inset: CGFloat = 80
        static let radius: CGFloat = 16
        /// The space inside a bubble, around its text.
        static let padding = CGSize(width: 12, height: 8)
        /// How strong an agent's words are, as a share of the label color.
        static let textOpacity = 0.85
        /// The space between a time and the message under it, on top of the space between messages.
        static let timestampGap: CGFloat = 4
        #endif
    }
}

extension Color {
    /// The blue of what the owner wrote, and of the answers an agent offers.
    static let agentAccent = Color.hex(0x0088FF)
}

// MARK: Messages

/// When a stretch of messages began.
private struct Timestamp: View {
    let date: Date

    var body: some View {
        #if os(iOS)
        // The day stands out and the time follows it, as in Messages.
        HStack(spacing: 4) {
            Text(AgentChatView.day(of: date))
                .fontWeight(.bold)
            Text(date, format: .dateTime.hour().minute())
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .combine)
        #else
        Text(date, format: AgentChatView.timeFormat(for: date))
            .font(.footnote)
            .foregroundStyle(.secondary)
        #endif
    }
}

/// One message: the owner's on the trailing side, the agent's on the leading.
private struct MessageBubble: View {
    let message: ChatMessage

    @Environment(\.colorScheme) private var colorScheme

    private var isOwn: Bool { message.author == .user }
    private var agentFill: Color {
        #if os(iOS)
        // The grays of a message that was received, in Messages.
        colorScheme == .dark ? Color.hex(0x262629) : Color.hex(0xE9E9EB)
        #else
        // Barely there on white. On black it needs more to show at all.
        Color.primary.opacity(colorScheme == .dark ? 0.1 : 0.03)
        #endif
    }

    var body: some View {
        HStack(spacing: 0) {
            if isOwn { Spacer(minLength: AgentChatView.Metrics.inset) }
            Text(Self.styled(message.text))
                .font(.body)
                .foregroundStyle(isOwn ? Color.white : Color.primary.opacity(AgentChatView.Metrics.textOpacity))
                .tint(isOwn ? Color.white : Color.agentAccent)
                .textSelection(.enabled)
                .padding(.horizontal, AgentChatView.Metrics.padding.width)
                .padding(.vertical, AgentChatView.Metrics.padding.height)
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
                    .padding(.horizontal, AgentChatView.Metrics.padding.width)
                    .padding(.vertical, AgentChatView.Metrics.padding.height)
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
            .foregroundStyle(Color.primary.opacity(AgentChatView.Metrics.textOpacity))
            .padding(AgentChatView.Metrics.padding.width)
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
