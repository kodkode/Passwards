import Foundation
import Testing
@testable import PasswardsCore

@Suite struct MarkdownNoteTests {
    typealias Span = MarkdownNote.Span
    typealias Item = MarkdownNote.ListItem

    private func blocks(_ text: String) -> [MarkdownNote.Block] { MarkdownNote(text).blocks }
    private func spans(_ text: String) -> [Span] { MarkdownNote.spans(text) }

    @Test func blocksOfEveryKind() {
        let text = """
        # One
        ## Two
        ### Three
        #### Four
        #tag

        line one
        line two
        ---
        > said
        > > twice

        ```swift
        let a = *b*

        ```
        after

            indented
              more
        """
        #expect(blocks(text) == [
            .heading(level: 1, [Span("One")]), .heading(level: 2, [Span("Two")]), .heading(level: 3, [Span("Three")]),
            .paragraph([Span("#### Four\n#tag")]),
            .paragraph([Span("line one\nline two")]), .divider,
            .quote([.paragraph([Span("said")]), .quote([.paragraph([Span("twice")])])]),
            .code("let a = *b*\n"), .paragraph([Span("after")]), .code("indented\n  more"),
        ])
    }

    @Test func lists() {
        #expect(blocks("- a\n* b\n+ c\n  still c\n  - deeper\n\n- d\n\nend") == [
            .list([Item(spans: [Span("a")]), Item(spans: [Span("b")]), Item(spans: [Span("c\nstill c")]),
                   Item(level: 1, spans: [Span("deeper")]), Item(spans: [Span("d")])]),
            .paragraph([Span("end")]),
        ])
        #expect(blocks("3. x\n4) **y**") == [.list([Item(number: 3, spans: [Span("x")]), Item(number: 4, spans: [Span("y", .bold)])])])
        // Not lists: phone numbers, negative numbers, versions, times.
        for text in ["+1 555 0100", "-5", "1.2.3", "12:30", "*bold"] { #expect(blocks(text) == [.paragraph([Span(text)])], "\(text)") }
        #expect(blocks("* * *") == [.divider])
        #expect(blocks("- a\n---\n- b").count == 3)
    }

    @Test func stylesInsideALine() {
        #expect(spans("a **b** *c* __d__ _e_ ~~f~~ `g*h*`") == [
            Span("a "), Span("b", .bold), Span(" "), Span("c", .italic), Span(" "), Span("d", .bold), Span(" "),
            Span("e", .italic), Span(" "), Span("f", .strikethrough), Span(" "), Span("g*h*", .code),
        ])
        #expect(spans("***both***") == [Span("both", [.bold, .italic])])
        #expect(spans("*a **b** c*") == [Span("a ", .italic), Span("b", [.bold, .italic]), Span(" c", .italic)])
        #expect(spans("**a *b***") == [Span("a ", .bold), Span("b", [.bold, .italic])])
    }

    @Test func leavesOrdinaryTextAlone() {
        for text in ["snake_case_name", "2 * 3 * 4", "a*b", "**open", "~approx~", "[not a link]", "[x](y)", "`", "````", "100%", "C:\\dir",
                     "[x](http://a.com)", "[x](javascript:alert(1))", "[x](file:///etc)", "http://a.com", "xhttps://a.com"] {
            #expect(spans(text) == [Span(text)], "\(text)")
        }
        #expect(spans(#"\*not italic\* \\ \a"#) == [Span(#"*not italic* \ \a"#)])
        #expect(blocks("") == [] && blocks(" \n\n") == [])
        #expect(blocks("a\r\nb\rc") == [.paragraph([Span("a\nb\nc")])])
    }

    @Test func onlySecureLinks() {
        let a = URL(string: "https://a.com/x_(y)")!
        #expect(spans("see [here](https://a.com/x_(y)).") == [Span("see "), Span("here", link: a), Span(".")])
        #expect(spans("(https://a.com/b_c_d).") == [Span("("), Span("https://a.com/b_c_d", link: URL(string: "https://a.com/b_c_d")!), Span(").")])
        #expect(spans("<https://a.com>!") == [Span("https://a.com", link: URL(string: "https://a.com")!), Span("!")])
    }

    /// Notes come from imports and other devices, so none may hang or crash the page.
    @Test(.timeLimit(.minutes(1))) func hostileTextIsHarmless() {
        for piece in ["*", "**a", "*a ", "_a ", "[", "[a](", "[a](https://a", "`a``", "> ", ">", "- ", "  - ", "\\", "~~a", "<https://", "https://a.b ", "*_", "**_~~"] {
            _ = blocks(String(repeating: piece, count: 5_000))
            _ = blocks(String(repeating: piece + "\n", count: 5_000))
        }
        _ = blocks((0..<3_000).map { String(repeating: " ", count: $0) + "- x" }.joined(separator: "\n"))
    }
}
