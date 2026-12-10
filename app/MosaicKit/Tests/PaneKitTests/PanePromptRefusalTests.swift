import Foundation
import SwiftUI
import Testing

@testable import PaneKit

/// A prompt that refuses the text it is given: the palette stays on it, and what it said is kept for the
/// palette to show until the text is edited or the prompt is left. Nothing here needs a window.
@MainActor
@Suite struct PanePromptRefusalTests {

    /// The names a prompt was given and took.
    final class Taken {
        var names: [String] = []
    }

    /// A command that asks for a name. It takes any name once, and refuses no name at all without a word.
    func naming(_ taken: Taken, id: String = "name") -> PaneCommand {
        PaneCommand(id: id, title: "Name") {
            PaneCommandPrompt(placeholder: "Name") { name in
                guard !name.isEmpty else { throw PaneCommandRefusal() }
                guard !taken.names.contains(name) else { throw PaneCommandRefusal("“\(name)” is taken.") }
                taken.names.append(name)
            }
        }
    }

    @Test func aPromptThatRefusesKeepsThePaletteOnItWithWhatItSaid() throws {
        let store = PaneStore<String>()
        store.open("a")
        let taken = Taken()
        taken.names = ["one"]
        let command = naming(taken)
        store.run(command)
        let prompt = try #require(command.prompt?())
        #expect(store.paletteRefusal == nil)

        #expect(!store.submit("one", to: prompt))
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == "name")
        #expect(store.paletteRefusal == "“one” is taken.")
        #expect(taken.names == ["one"])

        // Given again as it stands, it is refused again, and nothing else changes.
        #expect(!store.submit("one", to: prompt))
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == "name")
        #expect(store.paletteRefusal == "“one” is taken.")
    }

    @Test func textThatIsPutRightIsTakenAndWhatWasSaidGoes() throws {
        let store = PaneStore<String>()
        store.open("a")
        let taken = Taken()
        taken.names = ["one"]
        let command = naming(taken)
        store.run(command)
        let prompt = try #require(command.prompt?())

        #expect(!store.submit("one", to: prompt))
        #expect(store.paletteRefusal != nil)
        #expect(store.submit("two", to: prompt))
        #expect(taken.names == ["one", "two"])
        #expect(!store.isPalettePresented)
        #expect(store.palettePromptID == nil)
        #expect(store.paletteRefusal == nil)
    }

    @Test func aRefusalWithNothingToSayLeavesThePromptAsItIs() throws {
        let store = PaneStore<String>()
        store.open("a")
        let taken = Taken()
        taken.names = ["one"]
        let command = naming(taken)
        store.run(command)
        let prompt = try #require(command.prompt?())

        #expect(!store.submit("", to: prompt))
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == "name")
        #expect(store.paletteRefusal == nil)
        #expect(taken.names == ["one"])

        // It says nothing, so it also takes away what was said before.
        #expect(!store.submit("one", to: prompt))
        #expect(store.paletteRefusal == "“one” is taken.")
        #expect(!store.submit("", to: prompt))
        #expect(store.paletteRefusal == nil)
        #expect(store.palettePromptID == "name")
    }

    @Test func anyOtherErrorRefusesInItsOwnWords() throws {
        struct Full: LocalizedError {
            var errorDescription: String? { "The disk is full." }
        }
        let store = PaneStore<String>()
        store.open("a")
        let command = PaneCommand(id: "save", title: "Save") {
            PaneCommandPrompt { _ in throw Full() }
        }
        store.run(command)

        #expect(!store.submit("a", to: try #require(command.prompt?())))
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == "save")
        #expect(store.paletteRefusal == "The disk is full.")
    }

    @Test func leavingThePromptTakesWhatItSaidWithIt() throws {
        let store = PaneStore<String>()
        store.open("a")
        let taken = Taken()
        taken.names = ["one"]
        let command = naming(taken)
        let other = naming(taken, id: "other")

        /// Brings the prompt up and has it refuse.
        func refuse() throws {
            store.run(command)
            #expect(!store.submit("one", to: try #require(command.prompt?())))
            #expect(store.paletteRefusal == "“one” is taken.")
        }

        // Escape.
        try refuse()
        store.dismissPalette()
        #expect(store.paletteRefusal == nil)

        // Deleting the token, which leaves the palette up.
        try refuse()
        store.palettePromptID = nil
        #expect(store.isPalettePresented)
        #expect(store.paletteRefusal == nil)

        // Another command's prompt.
        try refuse()
        store.run(other)
        #expect(store.palettePromptID == "other")
        #expect(store.paletteRefusal == nil)

        // The palette's shortcut.
        try refuse()
        store.togglePalette()
        #expect(!store.isPalettePresented)
        #expect(store.paletteRefusal == nil)

        // Another tab.
        try refuse()
        let first = try #require(store.tab?.id)
        store.newTab("b")
        store.selectTab(first)
        #expect(store.paletteRefusal == nil)

        // And the prompt asked for again starts clean.
        store.run(command)
        #expect(store.palettePromptID == "name")
        #expect(store.paletteRefusal == nil)
    }

    @Test func askingForTheSamePromptAgainLeavesWhatItSaid() throws {
        let store = PaneStore<String>()
        store.open("a")
        let taken = Taken()
        taken.names = ["one"]
        let command = naming(taken)
        store.run(command)
        #expect(!store.submit("one", to: try #require(command.prompt?())))

        // The command's shortcut pressed again, with the prompt still up and its text as it was.
        store.run(command)
        #expect(store.isPalettePresented)
        #expect(store.paletteRefusal == "“one” is taken.")
    }

    @Test func aPromptInAnEmptyTabRefusesInPlace() throws {
        let store = PaneStore<String>()
        #expect(store.showsPaletteInPlace)
        let taken = Taken()
        taken.names = ["one"]
        let command = naming(taken)
        store.run(command)
        let prompt = try #require(command.prompt?())
        #expect(!store.isPalettePresented, "An empty tab already shows the palette")

        #expect(!store.submit("one", to: prompt))
        #expect(store.palettePromptID == "name")
        #expect(store.paletteRefusal == "“one” is taken.")
        #expect(!store.isPalettePresented)

        // Taken, the prompt goes and the palette is back to listing commands.
        #expect(store.submit("two", to: prompt))
        #expect(store.palettePromptID == nil)
        #expect(store.paletteRefusal == nil)
    }

    @Test func aPromptInAnEmptyPaneRefusesInPlace() throws {
        let store = PaneStore<String>()
        store.open("a")
        store.split(.right)
        #expect(store.focusedPane?.route == nil)
        #expect(store.showsPaletteInPlace)
        let taken = Taken()
        taken.names = ["one"]
        let command = naming(taken)
        store.run(command)

        #expect(!store.submit("one", to: try #require(command.prompt?())))
        #expect(store.palettePromptID == "name")
        #expect(store.paletteRefusal == "“one” is taken.")
        #expect(!store.isPalettePresented)
        #expect(store.tab?.panes.count == 2)
    }

    @Test func aPromptThatTakesNoTextIsNotGivenAny() throws {
        let store = PaneStore<String>()
        store.open("a")
        var ran = false
        let choice = PaneCommand(id: "one", title: "One") { ran = true }
        let command = PaneCommand(id: "pick", title: "Pick") {
            PaneCommandPrompt(sections: [PaneCommandSection(commands: [choice])])
        }
        store.run(command)

        #expect(!store.submit("one", to: try #require(command.prompt?())))
        #expect(!ran)
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == "pick")
        #expect(store.paletteRefusal == nil)
    }

    @Test func aPromptThatNeverRefusesIsWrittenAndBehavesAsBefore() throws {
        let store = PaneStore<String>()
        store.open("a")
        // Rename Tab is one: it takes whatever it is given, an empty name included.
        let rename = try #require(store.command(.renameTab))
        store.run(rename)
        #expect(store.submit("  Session ", to: try #require(rename.prompt?())))
        #expect(store.tab?.customTitle == "Session")
        #expect(!store.isPalettePresented)
        #expect(store.palettePromptID == nil)
        #expect(store.paletteRefusal == nil)

        store.run(rename)
        #expect(store.submit("", to: try #require(rename.prompt?())))
        #expect(store.tab?.customTitle == nil)
        #expect(!store.isPalettePresented)

        // A closure that doesn't throw is still all a prompt needs.
        var given: [String] = []
        let plain = PaneCommand(id: "plain", title: "Plain") { PaneCommandPrompt { given.append($0) } }
        store.run(plain)
        #expect(store.submit("x", to: try #require(plain.prompt?())))
        #expect(given == ["x"])
        #expect(!store.isPalettePresented)
    }

    // MARK: A prompt's note

    @Test func aPromptsNoteStaysWhateverIsTypedAndWhenTheTextIsRefused() throws {
        let store = PaneStore<String>()
        store.open("a")
        let choice = PaneCommand(id: "inbox", title: "Inbox") {}
        let command = PaneCommand(id: "move", title: "Move") {
            PaneCommandPrompt(
                placeholder: "Name", note: PaneLabel("Books/World Brain", icon: .symbol("folder")),
                sections: [PaneCommandSection(commands: [choice])]
            ) { name in
                throw PaneCommandRefusal("“\(name)” is taken.")
            }
        }
        store.run(command)
        let prompt = try #require(command.prompt?())
        #expect(prompt.note?.title == "Books/World Brain")
        #expect(prompt.note?.icon != nil)

        // It is the prompt's, not one of its choices: typing narrows the choices and leaves it alone, and
        // text that matches it finds nothing.
        #expect(PaneCommandFilter.results(in: prompt.sections, matching: "").flatMap(\.commands).map(\.id) == ["inbox"])
        #expect(PaneCommandFilter.results(in: prompt.sections, matching: "in").flatMap(\.commands).map(\.id) == ["inbox"])
        #expect(PaneCommandFilter.results(in: prompt.sections, matching: "Books").isEmpty)
        #expect(PaneCommandFilter.results(in: prompt.sections, matching: "World Brain").isEmpty)

        // A refusal is kept beside it, and neither takes the other's place.
        #expect(!store.submit("Books", to: prompt))
        #expect(store.paletteRefusal == "“Books” is taken.")
        #expect(command.prompt?().note?.title == "Books/World Brain")
        #expect(PaneCommandFilter.results(in: prompt.sections, matching: "Books").isEmpty)
    }

    @Test func aPromptThatAsksForAnotherLeavesThePaletteOnThatOne() throws {
        let store = PaneStore<String>()
        store.open("a")
        let taken = Taken()
        let second = naming(taken, id: "second")
        let first = PaneCommand(id: "first", title: "First") {
            PaneCommandPrompt { _ in store.run(second) }
        }
        store.run(first)

        #expect(store.submit("x", to: try #require(first.prompt?())))
        #expect(store.isPalettePresented)
        #expect(store.palettePromptID == "second")
    }
}
