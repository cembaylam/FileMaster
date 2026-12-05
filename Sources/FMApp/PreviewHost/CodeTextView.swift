import AppKit
import FMPreview

/// Read-only, non-wrapping text view for text/code/hex previews. Replaces NSTextView, which laid out the whole
/// document on every show (~75 ms for a 214 KB JSON). Everything here is O(visible lines): line starts are indexed
/// once (one UTF-16 pass, <1 ms per 200 KB), each visible line becomes a cached CTLine with its syntax colors, and the
/// content width comes from the longest line × the monospaced advance (Fira Code), never from layout.
@MainActor
final class CodeTextView: ScrollingCanvas {
    static let inset = NSSize(width: 6, height: 4)
    /// Longer lines are cut for drawing (keeps the CTLine cost bounded); the preview is a glance, not an editor.
    static let maxDrawnColumns = 2000

    private var text: NSString = ""
    private var tokens: [SyntaxToken] = []
    /// UTF-16 offset of each line start; `lineStarts.count` = number of lines.
    private var lineStarts: [Int] = [0]
    private var maxColumns = 0
    private var cache: [Int: CTLine] = [:]

    private var font = PreviewFont.regular
    private var lineHeight: CGFloat = 16
    private var ascent: CGFloat = 12
    private var advance: CGFloat = 8

    func setText(_ s: String, tokens: [SyntaxToken]) {
        text = s as NSString
        self.tokens = tokens
        cache.removeAll(keepingCapacity: true)
        indexLines()
        applyFont()
        scroll(to: .zero)
        needsDisplay = true
    }

    /// Font size change: same text, new metrics.
    func fontChanged() {
        cache.removeAll(keepingCapacity: true)
        applyFont()
        needsDisplay = true
    }

    var lineStep: CGFloat { lineHeight }

    private func applyFont() {
        font = PreviewFont.regular
        ascent = ceil(font.ascender)
        lineHeight = ceil(font.ascender - font.descender + font.leading) + 1
        advance = font.advancement(forGlyph: font.glyph(withName: "zero")).width
        if advance <= 0 { advance = font.pointSize * 0.6 }
        contentSize = NSSize(width: CGFloat(maxColumns) * advance + Self.inset.width * 2 + 8,
                             height: CGFloat(lineStarts.count) * lineHeight + Self.inset.height * 2)
    }

    private func indexLines() {
        var starts = [0]
        var maxCols = 0
        let n = text.length
        var buf = [unichar](repeating: 0, count: n)
        text.getCharacters(&buf, range: NSRange(location: 0, length: n))
        var lineStart = 0
        var i = 0
        while i < n {
            let c = buf[i]
            if c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029 {
                maxCols = max(maxCols, i - lineStart)
                if c == 0x0D, i + 1 < n, buf[i + 1] == 0x0A { i += 1 }
                lineStart = i + 1
                starts.append(lineStart)
            }
            i += 1
        }
        maxColumns = min(max(maxCols, n - lineStart), Self.maxDrawnColumns)
        lineStarts = starts
    }

    /// Range of line `i` without its terminator, cut at `maxDrawnColumns`.
    private func lineRange(_ i: Int) -> NSRange {
        let start = lineStarts[i]
        var end = i + 1 < lineStarts.count ? lineStarts[i + 1] : text.length
        while end > start {
            let c = text.character(at: end - 1)
            if c == 0x0A || c == 0x0D || c == 0x2028 || c == 0x2029 { end -= 1 } else { break }
        }
        return NSRange(location: start, length: min(end - start, Self.maxDrawnColumns))
    }

    private func line(_ i: Int) -> CTLine {
        if let l = cache[i] { return l }
        let r = lineRange(i)
        let a = NSMutableAttributedString(string: text.substring(with: r),
                                          attributes: [.font: font, .foregroundColor: NSColor.labelColor])
        // First token that may overlap this line (tokens are sorted by start).
        var lo = 0, hi = tokens.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if Int(tokens[mid].start) + Int(tokens[mid].length) <= r.location { lo = mid + 1 } else { hi = mid }
        }
        var k = lo
        let lineEnd = r.location + r.length
        while k < tokens.count, Int(tokens[k].start) < lineEnd {
            let t = tokens[k]
            let s = max(Int(t.start), r.location), e = min(Int(t.start) + Int(t.length), lineEnd)
            if e > s {
                a.addAttributes(SyntaxTheme.attributes(t.kind, base: font),
                                range: NSRange(location: s - r.location, length: e - s))
            }
            k += 1
        }
        let l = CTLineCreateWithAttributedString(a)
        if cache.count > 4000 { cache.removeAll(keepingCapacity: true) }
        cache[i] = l
        return l
    }

    override func drawContent(visible: NSRect) {
        guard text.length > 0, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let first = max(0, Int((visible.minY - Self.inset.height) / lineHeight))
        let last = min(lineStarts.count - 1, Int((visible.maxY - Self.inset.height) / lineHeight))
        guard first <= last else { return }
        ctx.saveGState()
        // CoreText draws in an unflipped space: flip the text matrix only.
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        for i in first...last {
            ctx.textPosition = CGPoint(x: Self.inset.width, y: Self.inset.height + CGFloat(i) * lineHeight + ascent)
            CTLineDraw(line(i), ctx)
        }
        ctx.restoreGState()
    }
}

/// Rendered Markdown: the layout (TextKit 1, needed for NSTextBlock/NSTextTable) is computed off the main thread by
/// `RichLayout.make`; this view only draws the glyphs that intersect the visible rect.
@MainActor
final class RichTextView: ScrollingCanvas {
    static let inset = NSSize(width: 14, height: 12)
    private(set) var layout: RichLayout?

    func setLayout(_ l: RichLayout?, keepOffset: Bool) {
        layout = l
        contentSize = l.map { NSSize(width: $0.width + Self.inset.width * 2, height: $0.height + Self.inset.height * 2) } ?? .zero
        if !keepOffset { scroll(to: .zero) }
        needsDisplay = true
    }

    /// Width the text should be laid out at for the current size.
    var layoutWidth: CGFloat { max(100, bounds.width - Self.inset.width * 2 - 8) }

    override func drawContent(visible: NSRect) {
        guard let l = layout else { return }
        let origin = NSPoint(x: Self.inset.width, y: Self.inset.height)
        let glyphs = l.layoutManager.glyphRange(forBoundingRect: visible.offsetBy(dx: -origin.x, dy: -origin.y),
                                                in: l.container)
        guard glyphs.length > 0 else { return }
        l.layoutManager.drawBackground(forGlyphRange: glyphs, at: origin)
        l.layoutManager.drawGlyphs(forGlyphRange: glyphs, at: origin)
    }
}
