import Foundation
import Testing

@testable import NoahKit

/// The text of a block of running text, without its styling.
private func plain(_ text: AttributedString) -> String {
    String(text.characters)
}

private extension MarkdownBlock {
    var paragraph: String? {
        if case .paragraph(let text) = content { plain(text) } else { nil }
    }
}

@MainActor
@Suite struct MarkdownDocumentTests {

    @Test func headingsAndParagraphsComeInOrder() {
        let document = MarkdownDocument("""
        # Title

        First *paragraph*.

        Setext
        ------

        Second paragraph.
        """)
        #expect(document.blocks.count == 4)
        guard case .heading(let level, let title) = document.blocks[0].content else {
            Issue.record("Expected a heading first")
            return
        }
        #expect(level == 1)
        #expect(plain(title) == "Title")
        #expect(document.blocks[1].paragraph == "First paragraph.")
        guard case .heading(2, let second) = document.blocks[2].content else {
            Issue.record("Expected a second level heading")
            return
        }
        #expect(plain(second) == "Setext")
        #expect(document.blocks[3].paragraph == "Second paragraph.")
    }

    @Test func everyBlockHasItsOwnID() {
        let document = MarkdownDocument("""
        # One

        <div>html</div>

        Two

        <p>more html</p>

        - three
        - four
        """)
        let ids = document.blocks.map(\.id)
        #expect(Set(ids).count == ids.count)
        #expect(document.blocks.count == 5)
    }

    @Test func emphasisLinksAndCodeAreKeptOnTheText() throws {
        let document = MarkdownDocument("Some **strong** and `code` and a [link](other.md).")
        guard case .paragraph(let text) = document.blocks.first?.content else {
            Issue.record("Expected a paragraph")
            return
        }
        #expect(plain(text) == "Some strong and code and a link.")
        var strong: [String] = [], code: [String] = [], links: [String: String] = [:]
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if run.inlinePresentationIntent?.contains(.stronglyEmphasized) == true { strong.append(piece) }
            if run.inlinePresentationIntent?.contains(.code) == true { code.append(piece) }
            if let link = run.link { links[piece] = link.relativeString }
        }
        #expect(strong == ["strong"])
        #expect(code == ["code"])
        #expect(links == ["link": "other.md"])
    }

    @Test func listsNestAndKeepTheirNumbers() {
        let document = MarkdownDocument("""
        - one
        - two
          - inner

            More about inner.
        - three

        4. four
        5. five
        """)
        #expect(document.blocks.count == 2)
        guard case .list(let bullets) = document.blocks[0].content, case .list(let numbers) = document.blocks[1].content else {
            Issue.record("Expected two lists")
            return
        }
        #expect(!bullets.isOrdered)
        #expect(bullets.items.map { $0.blocks.first?.paragraph } == ["one", "two", "three"])
        guard case .list(let inner) = bullets.items[1].blocks.last?.content else {
            Issue.record("Expected a list inside the second item")
            return
        }
        #expect(inner.items.count == 1)
        #expect(inner.items[0].blocks.map(\.paragraph) == ["inner", "More about inner."])

        #expect(numbers.isOrdered)
        #expect(numbers.items.map(\.ordinal) == [4, 5])
    }

    @Test func tasksLoseTheirBoxAndKeepWhetherTheyAreDone() {
        let document = MarkdownDocument("""
        - [x] done
        - [ ] to do
        - plain
        - [link] not a task
        """)
        guard case .list(let list) = document.blocks.first?.content else {
            Issue.record("Expected a list")
            return
        }
        #expect(list.items.map(\.isChecked) == [true, false, nil, nil])
        #expect(list.items.map { $0.blocks.first?.paragraph } == ["done", "to do", "plain", "[link] not a task"])
    }

    @Test func quotesHoldBlocks() {
        let document = MarkdownDocument("""
        > Quoted.
        >
        > - with a list
        """)
        guard case .quote(let blocks) = document.blocks.first?.content else {
            Issue.record("Expected a quote")
            return
        }
        #expect(blocks.count == 2)
        #expect(blocks[0].paragraph == "Quoted.")
        guard case .list = blocks[1].content else {
            Issue.record("Expected a list in the quote")
            return
        }
    }

    @Test func codeKeepsItsLinesAndLanguage() {
        let document = MarkdownDocument("""
        ```swift
        let x = 1
          indented
        ```

            no language
        """)
        #expect(document.blocks.map(\.content) == [
            .code(language: "swift", text: "let x = 1\n  indented"),
            .code(language: nil, text: "no language"),
        ])
    }

    @Test func tablesKeepAlignmentAndEmptyCells() {
        let document = MarkdownDocument("""
        | Name | Count | Note |
        |:-----|:-----:|-----:|
        | a    | 1     |      |
        |      | 2     | **b** |
        """)
        guard case .table(let table) = document.blocks.first?.content else {
            Issue.record("Expected a table")
            return
        }
        #expect(table.alignments == [.leading, .center, .trailing])
        #expect(table.header.map(plain) == ["Name", "Count", "Note"])
        #expect(table.rows.map { $0.map(plain) } == [["a", "1", ""], ["", "2", "b"]])
    }

    @Test func aParagraphThatIsOnlyAPictureIsAPicture() {
        let document = MarkdownDocument("""
        ![A jar](images/jar.png)

        Words with ![a picture](inline.png) among them.
        """)
        #expect(document.blocks[0].content == .image(source: "images/jar.png", description: "A jar"))
        #expect(document.blocks[1].paragraph == "Words with a picture among them.")
    }

    @Test func htmlIsShownAsWrittenAndCommentsAreDropped() {
        let document = MarkdownDocument("""
        <!-- a note to the editor -->

        <details>More</details>

        Some <b>bold</b> words.

        <!-- a note
        over two lines -->

        ---
        """)
        #expect(document.blocks.count == 3)
        #expect(document.blocks.first?.content == .html("<details>More</details>"))
        #expect(document.blocks.dropFirst().first?.paragraph == "Some bold words.")
        #expect(document.blocks.last?.content == .rule)
    }

    @Test func frontMatterIsLeftOut() {
        let document = MarkdownDocument("""
        ---
        title: Notes
        ---

        # Notes
        """)
        #expect(document.blocks.count == 1)
        guard case .heading(1, _) = document.blocks[0].content else {
            Issue.record("Expected only the heading")
            return
        }
        // A rule further down is still a rule, and one at the top with no end is too.
        #expect(MarkdownDocument("Text\n\n---\n\nMore").blocks.map(\.content)[1] == .rule)
        #expect(MarkdownDocument("---\n\nText").blocks.map(\.content).first == .rule)
    }

    @Test func anEmptyFileHasNoBlocks() {
        #expect(MarkdownDocument("").blocks.isEmpty)
        #expect(MarkdownDocument("\n\n  \n").blocks.isEmpty)
    }
}

@MainActor
@Suite struct MarkdownThemeTests {

    @Test func themesAreFoundByIDAndFallBackToTheFirst() {
        #expect(MarkdownTheme.named("book") == .book)
        #expect(MarkdownTheme.named("gone") == .modern)
        #expect(MarkdownTheme.named(nil) == .modern)
        #expect(Set(MarkdownTheme.all.map(\.id)).count == MarkdownTheme.all.count)
    }

    @Test func headingsNeverGrowAsTheyGoDown() {
        for theme in MarkdownTheme.all {
            let sizes = (1...6).map(theme.headingSize)
            #expect(zip(sizes, sizes.dropFirst()).allSatisfy { $0 >= $1 }, "\(theme.name)")
            // A level outside the six still has a size.
            #expect(theme.headingSize(0) == sizes[0])
            #expect(theme.headingSize(9) == sizes[5])
        }
    }

    @Test func stylingKeepsTheTextAndPointsLinksWhereToldTo() {
        let document = MarkdownDocument("See [the notes](notes.md) and [nothing](#top).")
        guard case .paragraph(let text) = document.blocks.first?.content else {
            Issue.record("Expected a paragraph")
            return
        }
        let styled = MarkdownTheme.book.styled(text, size: 18) { url in
            url.relativeString.hasPrefix("#") ? nil : URL(string: "test:/\(url.relativeString)")
        }
        #expect(String(styled.characters) == "See the notes and nothing.")
        #expect(styled.runs.compactMap(\.link).map(\.absoluteString) == ["test:/notes.md"])
    }

    @Test func theChosenThemeComesBackOnTheNextLaunch() throws {
        let suite = "NoahTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        let first = AppState(restoringFrom: defaults)
        #expect(first.markdownTheme == .modern)
        #expect(!first.showsMarkdownSource)
        first.markdownTheme = .typewriter
        first.showsMarkdownSource = true

        let second = AppState(restoringFrom: defaults)
        #expect(second.markdownTheme == .typewriter)
        #expect(second.showsMarkdownSource)
    }
}

@Suite struct FileReferenceTests {

    private func url(_ string: String) throws -> URL {
        try #require(URL(string: string))
    }

    @Test func referencesResolveAgainstTheFolderHoldingTheFile() {
        #expect(WorkspacePath.resolve("Next.md", from: "Books/One") == "Books/One/Next.md")
        #expect(WorkspacePath.resolve("./images/a.png", from: "Books") == "Books/images/a.png")
        #expect(WorkspacePath.resolve("../Two/Next.md", from: "Books/One") == "Books/Two/Next.md")
        #expect(WorkspacePath.resolve("../..", from: "Books/One") == "")
        #expect(WorkspacePath.resolve("/Meetings/Weekly.md", from: "Books/One") == "Meetings/Weekly.md")
        #expect(WorkspacePath.resolve("Next.md", from: "") == "Next.md")
        // Nothing reaches outside the workspace.
        #expect(WorkspacePath.resolve("../../../etc/passwd", from: "Books/One") == nil)
        #expect(WorkspacePath.resolve("/../secret", from: "Books") == nil)
    }

    @Test func linksInsideTheWorkspaceRoundTrip() throws {
        let references = FileReferences(folder: "Books/World Brain")
        let link = try #require(references.link(try url("Chapter%202.md#notes")))
        #expect(link.scheme == FileReferences.scheme)
        #expect(FileReferences.path(of: link) == "Books/World Brain/Chapter 2.md")

        let up = try #require(references.link(try url("../../Meetings")))
        #expect(FileReferences.path(of: up) == "Meetings")
    }

    @Test func otherLinksAreLeftAlone() throws {
        let references = FileReferences(folder: "Books")
        let web = try url("https://example.com/a?b=c#d")
        #expect(references.link(web) == web)
        #expect(FileReferences.path(of: web) == nil)
        let mail = try url("mailto:someone@example.com")
        #expect(references.link(mail) == mail)
        // A place in the same file, and somewhere outside the workspace, lead nowhere.
        #expect(references.link(try url("#top")) == nil)
        #expect(references.link(try url("../../outside.md")) == nil)
    }

    @Test func onlyPicturesInTheWorkspaceHaveAPath() {
        let references = FileReferences(folder: "Books")
        #expect(references.path(ofImage: "images/jar%20one.png") == "Books/images/jar one.png")
        #expect(references.path(ofImage: "/shared/jar.png") == "shared/jar.png")
        #expect(references.path(ofImage: "https://example.com/jar.png") == nil)
        #expect(references.path(ofImage: "../../jar.png") == nil)
        #expect(FileFormat.isMarkdown("Notes.MD"))
        #expect(FileFormat.isMarkdown("notes.markdown"))
        #expect(!FileFormat.isMarkdown("notes.txt"))
    }
}
