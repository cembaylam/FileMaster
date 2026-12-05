import AppKit

/// Slim header over the middle column while a filter (`f`) is active:
///   [f]  pdf  ·  12 of 340                                   esc clears
/// Same chip style as the command bar (cyan, like its Filter chip). Custom-drawn, display only.
@MainActor
final class FilterHeaderView: NSView {
    static let height: CGFloat = 32

    var query = "" { didSet { if query != oldValue { needsDisplay = true } } }
    var shown = 0 { didSet { if shown != oldValue { needsDisplay = true } } }
    var total = 0 { didSet { if total != oldValue { needsDisplay = true } } }

    private let chipFont = NSFont.monospacedSystemFont(ofSize: 12, weight: .bold)
    private let queryFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private let metaFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
        clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let tint = NSColor.systemCyan
        tint.withAlphaComponent(0.07).setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()

        // Chip
        let glyph = NSColor(name: nil) { a in
            let base = tint.usingColorSpace(.sRGB) ?? tint
            return (a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? base.blended(withFraction: 0.35, of: .white)
                : base.blended(withFraction: 0.3, of: .black)) ?? base
        }
        let chip = NSRect(x: 10, y: (bounds.height - 22) / 2, width: 26, height: 22)
        tint.withAlphaComponent(0.2).setFill()
        NSBezierPath(roundedRect: chip, xRadius: 6, yRadius: 6).fill()
        tint.withAlphaComponent(0.55).setStroke()
        let border = NSBezierPath(roundedRect: chip.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
        border.lineWidth = 1
        border.stroke()
        let f = NSAttributedString(string: "f", attributes: [.font: chipFont, .foregroundColor: glyph])
        f.draw(at: NSPoint(x: chip.midX - f.size().width / 2, y: chip.midY - f.size().height / 2))

        // Right: hint
        let hint = NSAttributedString(string: "esc clears", attributes: [.font: metaFont, .foregroundColor: NSColor.tertiaryLabelColor])
        let hx = bounds.width - hint.size().width - 12
        // Middle: query · count (truncate the query first)
        let count = NSAttributedString(string: "  ·  \(shown.formatted()) of \(total.formatted())", attributes: [
            .font: metaFont, .foregroundColor: NSColor.secondaryLabelColor,
        ])
        let qx = chip.maxX + 10
        let room = hx - 12 - qx - count.size().width
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        let q = NSAttributedString(string: query, attributes: [.font: queryFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: p])
        let qw = min(q.size().width, max(0, room))
        let ty = (bounds.height - q.size().height) / 2
        q.draw(with: NSRect(x: qx, y: ty, width: qw, height: q.size().height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        count.draw(at: NSPoint(x: qx + qw, y: (bounds.height - count.size().height) / 2))
        if hx > qx + qw + count.size().width + 12 {
            hint.draw(at: NSPoint(x: hx, y: (bounds.height - hint.size().height) / 2))
        }
    }
}
