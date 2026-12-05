import AppKit

/// which-key popup: after a short pause in a multi-key sequence (`g`, `,`, `C`, `m`, `b`, `'`), lists the possible
/// continuations above the command bar. Display only. Styled like the command bar: a header with the pending key
/// and the group's name, then rows of key chips and descriptions.
@MainActor
final class WhichKeyView: NSVisualEffectView {
    private var entries: [(key: String, desc: String)] = []
    private var prefix = ""
    private var title = ""
    private let keyFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .bold)
    private let descFont = NSFont.systemFont(ofSize: 13)
    private let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    static let rowHeight: CGFloat = 30
    static let columnWidth: CGFloat = 250
    static let pad: CGFloat = 14
    static let headerHeight: CGFloat = 40
    /// NSVisualEffectView doesn't run custom draw(_:); content is drawn by this plain subview.
    private let canvas = Canvas()

    /// Names for the multi-key groups (header text).
    static let groupTitles: [String: String] = [
        "g": "Go to", ",": "Sort by", "m": "Line mode", "C": "Copy to clipboard",
        "b": "Set bookmark", "'": "Jump to bookmark",
    ]

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .popover
        blendingMode = .withinWindow
        state = .active
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.separatorColor.cgColor
        isHidden = true
        canvas.draw = { [weak self] in self?.drawContent() }
        addSubview(canvas)
    }

    override func layout() {
        super.layout()
        canvas.frame = bounds
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    func show(_ entries: [(key: String, desc: String)], prefix: String = "") {
        self.entries = entries
        self.prefix = prefix
        title = Self.groupTitles[prefix] ?? "Continue with"
        isHidden = entries.isEmpty
        canvas.needsDisplay = true
    }

    /// Size for `width` available: as many columns as fit (at most one per 5 rows), rows filled top-down.
    func preferredSize(maxWidth: CGFloat) -> NSSize {
        let cols = max(1, min(Int((maxWidth - Self.pad * 2) / Self.columnWidth), (entries.count + 4) / 5))
        let rows = (entries.count + cols - 1) / cols
        return NSSize(width: CGFloat(cols) * Self.columnWidth + Self.pad * 2,
                      height: Self.headerHeight + CGFloat(rows) * Self.rowHeight + Self.pad - 2)
    }

    private func drawContent() {
        let pad = Self.pad
        // Header: pending key chip + group name, hairline below.
        var x = pad
        if !prefix.isEmpty {
            let w = drawChip(Self.display(prefix), at: NSPoint(x: x, y: 10), color: .systemBlue)
            x += w + 8
        }
        (title as NSString).draw(at: NSPoint(x: x, y: 13), withAttributes: [
            .font: titleFont, .foregroundColor: NSColor.secondaryLabelColor,
        ])
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: Self.headerHeight - 4, width: bounds.width, height: 1).fill()

        let cols = max(1, Int((bounds.width - pad * 2) / Self.columnWidth))
        let rows = (entries.count + cols - 1) / cols
        for (i, e) in entries.enumerated() {
            let col = i / max(1, rows), row = i % max(1, rows)
            let cx = pad + CGFloat(col) * Self.columnWidth
            let y = Self.headerHeight + 2 + CGFloat(row) * Self.rowHeight
            let label = Self.display(e.key).replacingOccurrences(of: "␣", with: "Space")
            let w = drawChip(label, at: NSPoint(x: cx, y: y + 3), color: .systemBlue, minWidth: 30)
            (e.desc as NSString).draw(with: NSRect(x: cx + w + 10, y: y + 6, width: Self.columnWidth - w - 22, height: 18),
                                      options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                      attributes: [.font: descFont, .foregroundColor: NSColor.labelColor,
                                                   .paragraphStyle: Self.truncTail])
        }
    }

    /// Command-bar style key chip: tinted rounded rect, thin brighter border, bold key. Returns its width.
    @discardableResult
    private func drawChip(_ key: String, at p: NSPoint, color: NSColor, minWidth: CGFloat = 24) -> CGFloat {
        let glyph = NSColor(name: nil) { a in
            let base = color.usingColorSpace(.sRGB) ?? color
            return (a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? base.blended(withFraction: 0.35, of: .white)
                : base.blended(withFraction: 0.25, of: .black)) ?? base
        }
        let attrs: [NSAttributedString.Key: Any] = [.font: keyFont, .foregroundColor: glyph]
        let size = (key as NSString).size(withAttributes: attrs)
        let r = NSRect(x: p.x, y: p.y, width: max(minWidth, ceil(size.width) + 16), height: 22)
        color.withAlphaComponent(0.2).setFill()
        NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6).fill()
        color.withAlphaComponent(0.55).setStroke()
        let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: 5.5, yRadius: 5.5)
        border.lineWidth = 1
        border.stroke()
        (key as NSString).draw(at: NSPoint(x: r.midX - size.width / 2, y: r.midY - size.height / 2), withAttributes: attrs)
        return r.width
    }

    private static let truncTail: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()

    /// `<Space>` → ␣, `<D-1>` → ⌘1, etc. Shared with help.
    static func display(_ key: String) -> String {
        guard key.hasPrefix("<"), key.hasSuffix(">"), key.count > 2 else { return key }
        var body = String(key.dropFirst().dropLast())
        var mods = ""
        while body.count > 2, body.dropFirst().first == "-" {
            switch body.first! {
            case "C": mods += "⌃"
            case "A": mods += "⌥"
            case "S": mods += "⇧"
            case "D": mods += "⌘"
            default: break
            }
            body.removeFirst(2)
        }
        let names = ["Space": "␣", "Enter": "↩", "Esc": "⎋", "Tab": "⇥", "BackTab": "⇤", "Backspace": "⌫",
                     "Delete": "⌦", "Up": "↑", "Down": "↓", "Left": "←", "Right": "→", "PageUp": "⇞",
                     "PageDown": "⇟", "Home": "↖", "End": "↘"]
        return mods + (names[body] ?? body)
    }
}

/// Flipped plain view that forwards drawing to a closure (content over visual-effect backgrounds).
@MainActor
final class Canvas: NSView {
    var draw: (() -> Void)?
    override var isFlipped: Bool { true }
    override func draw(_ dirtyRect: NSRect) { draw?() }
}
