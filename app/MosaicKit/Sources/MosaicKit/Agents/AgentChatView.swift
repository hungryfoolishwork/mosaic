import SwiftUI
import MosaicProtocol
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
    /// The agent's messages as they have been read, kept while the conversation is on show.
    @State private var documents = MessageDocuments()
    /// Where the conversation is scrolled to, which is how it is sent to its end.
    @State private var position = ScrollPosition(edge: .bottom)
    /// Whether the conversation is being read at its end, and so stays there as it grows and as the room
    /// it has changes. It stops being when the reader scrolls away, and is again when they come back.
    @State private var followsEnd = true
    /// Whether the reader is moving the conversation, with a finger on it or on a trackpad.
    @State private var isDragged = false
    /// How far short of its end the scroll view may say it is without the reader having scrolled there: the
    /// room it has lost since it was last at the end. `keepPlace` says why.
    @State private var shortfall: CGFloat = 0
    /// The first message there was when the conversation was last measured, which tells messages added
    /// above from messages added below.
    @State private var firstID: String?
    /// Where each message that has been the first one is in the conversation, measured from its top, for
    /// putting it back where it was in the pane when earlier ones are added above it.
    @State private var firstPlaces: [String: CGRect] = [:]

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
                    Group {
                        if let approval = message.approval {
                            ApprovalCard(message: message, approval: approval, canDecide: chat.isRunning) { allow in
                                Task { await chat.decide(message, allow: allow) }
                            }
                        } else {
                            MessageBubble(message: message, documents: documents)
                        }
                    }
                    .id(message.id)
                    .onGeometryChange(for: CGRect?.self) { geometry in
                        index == 0 ? geometry.frame(in: .named(Self.space)) : nil
                    } action: { place in
                        if let place { firstPlaces[message.id] = place }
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
            .coordinateSpace(.named(Self.space))
        }
        // Opens at the newest message. It also keeps to the end as the conversation grows, in the same pass
        // that lays the new message out, but only for a reader who is exactly at the end, and not when it
        // is the room that changes. `keepPlace` holds the end in view in every case.
        .defaultScrollAnchor(.bottom)
        .scrollPosition($position)
        .onScrollGeometryChange(for: Viewport.self, of: Viewport.init, action: keepPlace)
        .onScrollPhaseChange { _, phase in
            isDragged = phase == .tracking || phase == .interacting
            if isDragged { shortfall = 0 }
        }
        .onChange(of: chat.messages.last?.id) {
            // What the owner writes is shown, wherever they had scrolled to.
            guard chat.messages.last?.author == .user else { return }
            followsEnd = true
            position.scrollTo(edge: .bottom)
        }
        .overlay {
            if chat.isLoaded, chat.messages.isEmpty {
                ContentUnavailableView(
                    "No Messages", systemImage: "bubble.left",
                    description: Text(chat.isRunning ? "Write to \(name) below." : "Nothing has been said to \(name) yet.")
                )
            }
        }
    }

    /// Puts the conversation where it belongs when its scroll view reports a change: at the end if it was
    /// being read there, and otherwise where the reader was.
    ///
    /// A change in how much there is or in how much room it has is something that happened to the reader:
    /// a message arrived or grew, answers appeared under it, the field got taller, the pane was resized,
    /// the keyboard came up. A change in place alone is the reader scrolling, or the scroll this asks for.
    private func keepPlace(from old: Viewport, to new: Viewport) {
        let first = chat.messages.first?.id
        defer { firstID = first }
        guard !isDragged, new.length != old.length || new.room != old.room || new.covered != old.covered else {
            // While the reader moves the conversation it goes where they take it, and nothing is asked of
            // it: a finger that pulls the keyboard down changes the room at every step.
            if new.above != old.above {
                followsEnd = new.below <= Metrics.endSlack + shortfall
                if new.below <= 0.5 { shortfall = 0 }
            }
            return
        }
        if followsEnd || old.below <= Metrics.endSlack {
            followsEnd = true
            #if os(macOS)
            // A scroll view on a Mac that is given less room reports that it is at the end, stays short of
            // it by the room it lost, and only then reports where it is. So it is sent to the end whatever
            // it reports, and being that far from the end is not taken for the reader scrolling away: more
            // room can go, as a pane closes a step at a time, before it has got there.
            shortfall = max(shortfall + old.room - new.room, 0)
            #else
            // Where the scroll view kept to the end itself, as it may while the keyboard comes up, it is
            // left to.
            guard new.below > 0.5 else { return }
            #endif
            position.scrollTo(edge: .bottom)
        } else if let firstID, first != firstID, chat.messages.contains(where: { $0.id == firstID }),
                  let place = firstPlaces[firstID]?.offsetBy(dx: 0, dy: -old.above),
                  place.maxY > 0, place.minY < old.room {
            // Earlier messages were added above the first one, which was in view. It goes back where it
            // was in the pane. Only it can be asked for: nothing above it has been laid out, so how far
            // down the conversation it is now is a guess. A point this far down the message is put as far
            // down the pane, and for one taller than the pane that point is its top.
            let spare = new.room - place.height
            let anchor = spare > 0 ? UnitPoint(x: 0.5, y: min(max(place.minY / spare, 0), 1)) : .top
            position.scrollTo(id: firstID, anchor: anchor)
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
    static let startCommand = "mosaic claude --continue"

    /// The coordinate space of everything the conversation scrolls: its top is the top of the first row.
    private nonisolated static let space = "conversation"

    enum Metrics {
        static let spacing: CGFloat = 8
        /// How far the conversation and what is under it stay from the sides.
        static let margin: CGFloat = 16
        /// How far from its end a conversation still counts as being read there: a bubble or so.
        static let endSlack: CGFloat = 48
        #if os(iOS)
        static let fieldHeight: CGFloat = 48
        /// How far a bubble stays from the side it doesn't belong to.
        static let inset: CGFloat = 32
        static let radius: CGFloat = 24
        /// The space inside a bubble, around its text.
        static let padding = CGSize(width: 16, height: 12)
        /// The size of a message's text before the reader's choice of text size is applied: the system's body.
        static let textSize: CGFloat = 17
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
        /// The size of a message's text: the system's body.
        static let textSize: CGFloat = 13
        /// How strong an agent's words are, as a share of the label color.
        static let textOpacity = 0.85
        /// The space between a time and the message under it, on top of the space between messages.
        static let timestampGap: CGFloat = 4
        #endif
    }
}

/// How much there is of a conversation, how much room it has to show in, and where it is scrolled to.
private struct Viewport: Equatable {
    /// How tall the whole conversation is.
    var length: CGFloat
    /// How tall the part of the scroll view it can be read in is: what the field, the keyboard and the bars
    /// that float over it leave clear.
    var room: CGFloat
    /// How much of the scroll view is under those.
    var covered: CGFloat
    /// How much of the conversation is above the room. Nothing, at the top.
    var above: CGFloat
    /// How much of the conversation is below the room. Nothing, at the end.
    var below: CGFloat

    init(_ geometry: ScrollGeometry) {
        // The scroll view counts from its own top edge, which is under a bar where one floats over it. Its
        // container is the part that is clear, and its visible rectangle is all of it, covered or not.
        let insets = geometry.contentInsets
        length = geometry.contentSize.height
        room = geometry.containerSize.height
        covered = insets.top + insets.bottom
        above = geometry.contentOffset.y + insets.top
        below = length + insets.bottom - geometry.visibleRect.maxY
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
    let documents: MessageDocuments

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
            MessageText(message: message, documents: documents)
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
