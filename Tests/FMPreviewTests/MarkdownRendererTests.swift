import AppKit
import Testing
@testable import FMPreview

@Suite struct MarkdownRendererTests {
    @Test func rendersBlocksWithoutMarkup() {
        let md = "# Title\n\nSome **bold** and `code`.\n\n- one\n- two\n\n```\nlet x = 1\nlet y = 2\n```\n"
        let s = MarkdownRenderer.render(md, textSize: 14).attributed.string
        #expect(s.contains("Title"))
        #expect(!s.contains("#"))
        #expect(!s.contains("**"))
        #expect(s.contains("•\tone"))
        #expect(s.contains("let x = 1\u{2028}let y = 2")) // one paragraph per code block
    }

    @Test func headingIsLarger() {
        let a = MarkdownRenderer.render("# Big\n\nsmall", textSize: 14).attributed
        let h = a.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let p = a.attribute(.font, at: a.length - 1, effectiveRange: nil) as? NSFont
        #expect((h?.pointSize ?? 0) > (p?.pointSize ?? 0))
    }
}
