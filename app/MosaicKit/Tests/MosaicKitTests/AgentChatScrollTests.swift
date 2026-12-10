#if os(macOS)
import AppKit
import MosaicCore
import MosaicProtocol
import PaneKit
import SwiftUI
import Testing

@testable import MosaicKit

/// A conversation in a window: where it is scrolled to when it opens, when a message arrives or is sent, and
/// when the room it has changes.
///
/// The window is never on screen, so this shows where the scroll view ends up, not what is drawn on the way
/// there. It is a Mac's window: nothing here says what a phone does. Nor can a wheel or a trackpad be turned
/// here, so scrolling is done with Page Up, which the scroll view takes for a person's, and by moving the
/// scroll view outright, which it doesn't. Page Up moves it in one step, not in the many of a smooth scroll:
/// `turnsSmoothScrollingOff` says why.
@MainActor
@Suite(.serialized) struct AgentChatScrollTests {

    /// A window that takes no key down, as `FolderKeyRoutingTests.QuietWindow` is. Nothing here sends a key,
    /// and a key sent to another test's window is not for this one.
    final class QuietWindow: NSWindow {
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

        override func sendEvent(_ event: NSEvent) {
            if event.type != .keyDown { super.sendEvent(event) }
        }

        override func performKeyEquivalent(with event: NSEvent) -> Bool { false }
    }

    @MainActor
    struct Hosted {
        let state: AppState
        let window: NSWindow
        let scratch: Scratch
        let host: WorkspaceHost
        let chat: AgentChat
        /// The agent's folder, as the host spells it.
        let folder: String
        /// The session that speaks for the folder. It is kept so that the host keeps its seat.
        let link: AgentLink

        /// The conversation's scroll view.
        let scroll: NSScrollView

        /// How tall the whole conversation is.
        var length: CGFloat { scroll.documentView?.frame.height ?? -1 }

        /// How much of the conversation is below the bottom edge of what shows. Nothing, at the end.
        var below: CGFloat { length - scroll.contentView.bounds.maxY }

        /// How much of the conversation is above the top edge of what shows.
        var above: CGFloat { scroll.contentView.bounds.minY }

        /// How tall the part of the conversation that shows is.
        var height: CGFloat { scroll.contentView.bounds.height }

        /// How far below the top edge of what shows an agent's message starts. The message has to be on
        /// show: its text is found by the view that lets it be selected, which one out of sight may have
        /// left behind where it last was.
        func place(of message: ChatMessage) -> CGFloat? {
            let words = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
            func find(in view: NSView) -> NSView? {
                if (view.accessibilityValue() as? String) == words { return view }
                return view.subviews.lazy.compactMap(find).first
            }
            guard let document = scroll.documentView, let text = find(in: document) else { return nil }
            return text.convert(text.bounds, to: document).minY - above
        }

        /// Lays the window out now, without giving it a turn of the run loop: what a change comes to before
        /// anything of it could be drawn.
        func layOut() {
            window.contentView?.layoutSubtreeIfNeeded()
        }

        /// Lets SwiftUI catch up with a change.
        func settle() async throws {
            layOut()
            try await Task.sleep(for: .milliseconds(150))
            layOut()
        }

        /// Waits for a change that is animated, as the split of a pane is, to come to rest: until the
        /// conversation has the room it had at the last look.
        func rest() async throws {
            var last = height
            for _ in 0..<40 {
                try await settle()
                if height == last { return }
                last = height
            }
        }

        /// What the agent writes, sent by its session and shown once the host reports it.
        @discardableResult
        func say(_ text: String, choices: [String] = []) async throws -> ChatMessage {
            let message = ChatMessage(author: .agent, text: text, choices: choices)
            await host.agentSaid(message, folder: folder)
            #expect(await eventually { chat.messages.contains { $0.id == message.id } })
            try await settle()
            return message
        }

        /// Scrolls as a person does, with the Page Up key: the scroll view takes it for theirs.
        func pageUp(_ pages: Int = 1) async throws {
            for _ in 0..<pages {
                let before = above
                scroll.pageUp(nil)
                #expect(above < before, Self.leftToAnAnimation)
                try await settle()
            }
        }

        /// Scrolls back to the end as a person does, a page at a time.
        func pageDownToTheEnd() async throws {
            for _ in 0..<40 where below > 0 {
                let before = above
                scroll.pageDown(nil)
                #expect(above > before, Self.leftToAnAnimation)
                try await settle()
            }
            #expect(below == 0)
        }

        /// What is wrong when a page key has moved nothing by the time it returns: the scroll is an
        /// animation, which goes no further than its first step while the display is asleep.
        static let leftToAnAnimation: Comment = """
            The page key left the scroll to an animation, which only the display's refresh moves on. Smooth \
            scrolling was read before `turnsSmoothScrollingOff` turned it off.
            """

        /// Scrolls without the scroll view being told who did it, as a mouse wheel that turns in clicks may.
        func jump(toAbove above: CGFloat) async throws {
            scroll.contentView.scroll(to: NSPoint(x: 0, y: above))
            scroll.reflectScrolledClipView(scroll.contentView)
            try await settle()
        }

        func close() {
            window.contentView = nil
            window.close()
        }
    }

    /// A reply that is several panes tall.
    static let tall = (1...60).map { "Paragraph \($0) of a reply that goes on for a good while longer than its pane." }
        .joined(separator: "\n\n")

    /// A reply with a table and a block of code in it.
    static let blocks = """
        Here is what I found:

        | Name | Size | Kind |
        |---|---|---|
        | notes.md | 2 KB | Markdown |
        | sketch.png | 340 KB | Picture |

        ```swift
        let files = try folder.contents()
        print(files.count)
        ```

        That is all of it.
        """

    /// A window with the conversation of a folder's agent in its right-hand pane, after `messages` messages
    /// from the agent. The pane on the left is the one in use, so the conversation's field doesn't take the
    /// keyboard, which the windows of other suites are using.
    func host(messages: Int, last: ChatMessage? = nil) async throws -> Hosted {
        _ = NSApplication.shared
        let scratch = try Scratch()
        try scratch.write("# Researcher", to: "researcher/AGENTS.md")
        try scratch.write("Notes", to: "researcher/notes.md")
        let host = WorkspaceHost(name: "Studio")
        let workspace = try await host.open(scratch.url)
        let folder = ChatStore.key(for: scratch.url.appending(path: "researcher"))
        let link = AgentLink { _ in }
        #expect(await host.agentConnected(link, folder: folder))
        for number in 1...messages {
            // Of every height from a line to a dozen, so that no row's height can be told from another's.
            let text = "Message \(number). " + String(repeating: "It has more to say. ", count: number * 7 % 40)
            await host.agentSaid(ChatMessage(author: .agent, text: text), folder: folder)
        }
        if let last {
            await host.agentSaid(last, folder: folder)
        }

        let state = AppState(defaults: nil, home: .shared(host))
        await state.ready()
        state.panes.selectWorkspace(workspace.id)
        state.panes.open(.file("researcher/notes.md"))
        let reading = try #require(state.panes.focusedPane?.id)
        state.panes.open(.agent("researcher"), in: .split(.right))
        state.panes.focus(reading)
        let chat = try #require(state.chat(at: "researcher", in: workspace.id))

        let window = QuietWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: AppRoot().environment(state))
        window.setFrameOrigin(NSPoint(x: -3000, y: -3000))
        window.orderFront(nil)
        #expect(await eventually { chat.isLoaded && chat.isRunning })

        // The conversation's scroll view is the tall one furthest to the right, where its pane is.
        func scrollViews(in view: NSView) -> [NSScrollView] {
            ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrollViews)
        }
        var scroll: NSScrollView?
        for _ in 0..<100 where scroll == nil {
            window.contentView?.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(50))
            scroll = (window.contentView.map(scrollViews) ?? [])
                .filter { $0.bounds.height > 150 && $0.convert($0.bounds, to: nil).minX > 300 }
                .first
        }
        let hosted = Hosted(
            state: state, window: window, scratch: scratch, host: host, chat: chat, folder: folder,
            link: link, scroll: try #require(scroll)
        )
        try await hosted.settle()
        try await hosted.settle()
        // Nothing in the window is being typed into.
        #expect((window.firstResponder as? NSTextView)?.isEditable != true)
        return hosted
    }

    @Test func aConversationOpensAtItsEnd() async throws {
        let question = ChatMessage(author: .agent, text: Self.tall + "\n\nTea or coffee?", choices: ["Tea", "Coffee"])
        let hosted = try await host(messages: 40, last: question)
        defer { hosted.close() }
        // Most of it has never been laid out, and the last message is taller than the pane.
        #expect(hosted.above > 1000)
        #expect(hosted.below == 0)
    }

    @Test func aMessageThatArrivesAtTheEndIsFollowed() async throws {
        let hosted = try await host(messages: 40)
        defer { hosted.close() }
        #expect(hosted.below == 0)

        try await hosted.say("A line.")
        #expect(hosted.below == 0)
        try await hosted.say(Self.tall)
        #expect(hosted.below == 0)
        try await hosted.say(Self.blocks)
        #expect(hosted.below == 0)

        // Several at once.
        for number in 1...5 {
            await hosted.host.agentSaid(
                ChatMessage(author: .agent, text: String(repeating: "One of several. ", count: number * 20)),
                folder: hosted.folder
            )
        }
        try await hosted.say("The last of them.")
        #expect(hosted.below == 0)

        // A tool it asks to use, which changes when it is answered.
        await hosted.host.agentAsked(
            request: "abcde", tool: "Bash", summary: "List the folder", preview: "ls -la", folder: hosted.folder
        )
        #expect(await eventually { hosted.chat.messages.last?.approval?.state == .pending })
        try await hosted.settle()
        #expect(hosted.below == 0)
        await hosted.chat.decide(try #require(hosted.chat.messages.last), allow: true)
        #expect(await eventually { hosted.chat.messages.last?.approval?.state == .allowed })
        try await hosted.settle()
        #expect(hosted.below == 0)
    }

    @Test func theLastMessageIsFollowedAsItChanges() async throws {
        let hosted = try await host(messages: 40)
        defer { hosted.close() }
        let message = try await hosted.say("Which would you like?")
        #expect(hosted.below == 0)

        // The host reports a message again when it has changed: here it has grown, and then offers answers.
        var longer = message
        longer.text = Self.tall + "\n\nWhich would you like?"
        hosted.chat.note(longer)
        try await hosted.settle()
        #expect(hosted.below == 0)

        longer.choices = ["The first of them", "The second of them", "Neither of them, thank you"]
        let before = hosted.length
        hosted.chat.note(longer)
        try await hosted.settle()
        #expect(hosted.length > before)
        #expect(hosted.below == 0)
    }

    @Test func aMessageIsFollowedBeforeAnythingIsDrawn() async throws {
        let hosted = try await host(messages: 40)
        defer { hosted.close() }
        let before = hosted.length

        // In the one pass that lays the message out, so no frame shows it below the edge.
        hosted.chat.note(ChatMessage(author: .agent, text: Self.blocks))
        hosted.layOut()
        #expect(hosted.length > before)
        #expect(hosted.below == 0)
    }

    @Test func aMessageIsFollowedAfterScrollingAwayAndBack() async throws {
        let hosted = try await host(messages: 40)
        defer { hosted.close() }
        try await hosted.pageUp(2)
        #expect(hosted.below > 300)
        try await hosted.pageDownToTheEnd()

        try await hosted.say("A line.")
        #expect(hosted.below == 0)
        try await hosted.say(Self.tall)
        #expect(hosted.below == 0)

        // A bubble or so from the end is at the end.
        try await hosted.jump(toAbove: hosted.above - 30)
        #expect(hosted.below == 30)
        try await hosted.say(Self.blocks)
        #expect(hosted.below == 0)
    }

    @Test func aMessageThatArrivesWhileEarlierOnesAreReadLeavesThemInPlace() async throws {
        let hosted = try await host(messages: 40)
        defer { hosted.close() }
        try await hosted.pageUp(2)
        let reading = hosted.above
        #expect(hosted.below > 300)

        try await hosted.say("A line.")
        try await hosted.say(Self.tall)
        #expect(hosted.above == reading)

        try await hosted.say(Self.blocks)
        try await hosted.say("Tea or coffee?", choices: ["Tea", "Coffee"])
        #expect(hosted.above == reading)
    }

    /// Scrolling that the scroll view isn't told is a person's, as a mouse wheel that turns in clicks may
    /// not be.
    @Test func earlierMessagesStayInPlaceHoweverTheyWereScrolledTo() async throws {
        let hosted = try await host(messages: 40)
        defer { hosted.close() }
        let reading = hosted.above - 800
        try await hosted.jump(toAbove: reading)
        #expect(hosted.below == 800)

        try await hosted.say("A line.")
        try await hosted.say(Self.tall)
        try await hosted.say("Tea or coffee?", choices: ["Tea", "Coffee"])
        #expect(hosted.above == reading)
    }

    @Test func sendingAMessageGoesToTheEndFromAnywhere() async throws {
        let hosted = try await host(messages: 40)
        defer { hosted.close() }
        try await hosted.pageUp(3)
        #expect(hosted.below > 500)

        // The line that says what the agent is doing comes with it, and takes room from the conversation.
        let room = hosted.height
        #expect(await hosted.chat.send("Tea, please."))
        #expect(await eventually { hosted.chat.activity != nil })
        try await hosted.settle()
        #expect(hosted.height < room)
        #expect(hosted.below == 0)

        // And the reply is followed from there.
        try await hosted.say(Self.tall)
        #expect(hosted.below == 0)
    }

    @Test func theEndStaysInViewWhenTheConversationHasLessRoom() async throws {
        let hosted = try await host(messages: 40)
        defer { hosted.close() }
        var room = hosted.height

        // The line that says what the agent is doing, in the footer.
        await hosted.host.agentActivity("Reading files", folder: hosted.folder)
        #expect(await eventually { hosted.chat.activity != nil })
        try await hosted.settle()
        #expect(hosted.height < room)
        #expect(hosted.below == 0)
        await hosted.host.agentActivity(nil, folder: hosted.folder)
        #expect(await eventually { hosted.chat.activity == nil })
        try await hosted.settle()
        #expect(hosted.below == 0)

        // A message of several lines being written in the field.
        room = hosted.height
        hosted.chat.draft = "One\nTwo\nThree\nFour"
        try await hosted.settle()
        #expect(hosted.height < room)
        #expect(hosted.below == 0)
        hosted.chat.draft = ""
        try await hosted.settle()

        // A shorter window, and a narrower one, which makes every message taller.
        hosted.window.setContentSize(NSSize(width: 900, height: 420))
        try await hosted.settle()
        #expect(hosted.below == 0)
        hosted.window.setContentSize(NSSize(width: 640, height: 420))
        try await hosted.settle()
        #expect(hosted.below == 0)
        hosted.window.setContentSize(NSSize(width: 900, height: 600))
        try await hosted.settle()
        #expect(hosted.below == 0)

        // A window dragged shorter a step at a time, with the next step coming before the conversation has
        // caught up with the last one, sooner and later.
        for turns in 0...2 {
            for height in stride(from: 540, through: 300, by: -60) {
                hosted.window.setContentSize(NSSize(width: 900, height: CGFloat(height)))
                hosted.layOut()
                for _ in 0..<turns { await Task.yield() }
            }
            try await hosted.settle()
            #expect(hosted.below == 0, "with \(turns) turns between the steps")
            try await hosted.say("A line.")
            #expect(hosted.below == 0, "with \(turns) turns between the steps")
            hosted.window.setContentSize(NSSize(width: 900, height: 600))
            try await hosted.settle()
            #expect(hosted.below == 0)
        }

        // Another pane under it, which takes half its height. It takes it over a moment, and the end is
        // looked for once it has.
        room = hosted.height
        let conversation = try #require(hosted.state.panes.tab?.panes.last?.id)
        hosted.state.panes.open(.file("researcher/notes.md"), in: .split(.down), from: conversation)
        hosted.state.panes.focus(try #require(hosted.state.panes.tab?.panes.first?.id))
        try await hosted.rest()
        #expect(hosted.scroll.window === hosted.window)
        #expect(hosted.height < room - 100)
        #expect(hosted.below == 0)

        // And a message is still followed after all of it.
        try await hosted.say(Self.blocks)
        #expect(hosted.below == 0)
    }

    /// - Parameter byHand: Whether the top was scrolled to as a person scrolls, or without the scroll view
    ///   being told who did it.
    @Test(arguments: [true, false]) func earlierMessagesAreAddedAboveWhatIsInView(byHand: Bool) async throws {
        let hosted = try await host(messages: AgentChat.pageSize + 20)
        defer { hosted.close() }
        #expect(hosted.chat.hasEarlier)

        // At the top, where the button that asks for them is.
        try await hosted.jump(toAbove: byHand ? 300 : 0)
        if byHand { try await hosted.pageUp() }
        #expect(hosted.above == 0)
        let first = try #require(hosted.chat.messages.first)
        let found = hosted.place(of: first)
        let place = try #require(found)

        await hosted.chat.loadEarlier()
        try await hosted.settle()
        #expect(hosted.chat.messages.count == AgentChat.pageSize + 20)
        // The message that was first is where it was, with the earlier ones above it.
        let after = hosted.place(of: first)
        #expect(abs(try #require(after) - place) <= 1)
        #expect(hosted.above > 500)

        // And it stays there as messages go on arriving at the end.
        try await hosted.say(Self.tall)
        let later = hosted.place(of: first)
        #expect(abs(try #require(later) - place) <= 1)
    }
}

/// Turns smooth scrolling off for every test in the bundle, so that Page Up and Page Down move a scroll view
/// by the time they return.
///
/// With it on, a page key starts an animation that the display's refresh moves on a step at a time, and a
/// display that is asleep has none: the scroll view stays where it was. On a Mac left to itself at night,
/// every test here that scrolls away with Page Up failed for that, and passed again in the morning. With it
/// off the scroll view still takes the key for a person's, and tells SwiftUI so. It moves once, where a
/// smooth scroll moves a dozen times on the way.
///
/// AppKit reads the setting once, the first time anything in the process scrolls, which in a full run is a
/// test of another suite typing into an editor. So this runs as the bundle is loaded, before any test. The
/// setting goes among the arguments the tests were run with, which are kept for the process and saved
/// nowhere.
@used @section("__DATA,__mod_init_func")
private let turnsSmoothScrollingOff: @convention(c) () -> Void = {
    var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
    arguments["NSScrollAnimationEnabled"] = false
    UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
}
#endif
