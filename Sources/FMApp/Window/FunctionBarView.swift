import AppKit
import FMCore

/// Far-style command bar above the status line: `~ Help  r Rename  Space View …`. Keycaps show the easiest key;
/// the F-key alias (F1–F10) is in the tooltip.
/// Each cell is clickable; the F-keys themselves are bound in DefaultKeymap. Custom-drawn (one view, no subviews).
@MainActor
final class FunctionBarView: NSView, NSViewToolTipOwner {
    struct Item {
        let key: String // keycap text: the easiest key, e.g. "Space"
        let label: String
        let hint: String // the F-key alias, for the tooltip
        let action: Action
        var tint: NSColor? = nil
    }

    static let height: CGFloat = 34

    /// Important commands get a system-color tint (keycap + label); the rest stay neutral.
    static let defaultItems: [Item] = [
        ("h", "Help", "F1", "help", nil),
        ("r", "Rename", "F2", "rename", NSColor.systemYellow),
        ("Space", "View", "F3", "view", NSColor.systemBlue),
        ("⇧O", "Open With", "F4", "open_with", nil),
        ("y", "Copy", "F5", "yank", NSColor.systemGreen),
        ("x", "Move", "F6", "yank --cut", NSColor.systemOrange),
        ("n", "New", "F7", "create", NSColor.systemTeal),
        ("d", "Trash", "F8", "remove", NSColor.systemRed),
        ("p", "Paste", "F9", "paste", NSColor.systemPurple),
        ("f", "Filter", "", "filter", NSColor.systemCyan),
        ("s", "Search Here", "F10", "search fd", nil),
        ("⌘S", "Global Search", "", "search global", NSColor.systemIndigo),
    ].compactMap { k, l, h, run, tint in
        Action(command: run).map { Item(key: k, label: l, hint: h, action: $0, tint: tint) }
    }

    var items: [Item] = FunctionBarView.defaultItems { didSet { rebuildTracking(); needsDisplay = true } }
    var onCommand: ((Action) -> Void)?

    private var hovered: Int? { didSet { if hovered != oldValue { needsDisplay = true } } }
    private var pressed: Int? { didSet { if pressed != oldValue { needsDisplay = true } } }
    private var trackingArea: NSTrackingArea?

    private let keyFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .bold)
    private let labelFont = NSFont.systemFont(ofSize: 13.5, weight: .regular)
    private static let gap: CGFloat = 8
    private static let inset: CGFloat = 6

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .duringViewResize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Geometry

    /// Chips hug their content and stack from the left (key glyph + label + padding). If the window is too narrow,
    /// they share the width equally and labels truncate.
    private func cellRects() -> [NSRect] {
        guard !items.isEmpty else { return [] }
        let labelAttrs: [NSAttributedString.Key: Any] = [.font: labelFont]
        let natural = items.map { item -> CGFloat in
            let kw = keyString(item.key, color: .labelColor).size().width
            return (12 + kw + 7 + (item.label as NSString).size(withAttributes: labelAttrs).width + 14).rounded(.up)
        }
        let n = CGFloat(items.count)
        let available = bounds.width - Self.inset * 2 - Self.gap * (n - 1)
        let widths = natural.reduce(0, +) <= available ? natural : Array(repeating: (available / n).rounded(.down), count: items.count)
        var x = Self.inset
        let h: CGFloat = 24
        return widths.map { w in
            defer { x += w + Self.gap }
            return NSRect(x: x, y: ((bounds.height - 1 - h) / 2).rounded(), width: w, height: h)
        }
    }

    private func index(at p: NSPoint) -> Int? { cellRects().firstIndex { $0.contains(p) } }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
        NSColor.separatorColor.setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()

        let labelAttrs: [NSAttributedString.Key: Any] = [.font: labelFont, .foregroundColor: NSColor.labelColor,
                                                         .paragraphStyle: Self.truncating]

        // Rounded-rect chips (macOS tab-pill style): tinted translucent fill, a thin brighter border, the key as a bold
        // glyph in the chip's color, then the label. Neutral commands use blue.
        for (i, r) in cellRects().enumerated() {
            let item = items[i]
            let color = item.tint ?? NSColor.systemBlue
            let isPressed = pressed == i && hovered == i
            let fillAlpha: CGFloat = isPressed ? 0.55 : hovered == i ? 0.32 : 0.2
            let radius: CGFloat = 7 // rounded rectangle like a macOS tab pill, not a full capsule
            let chip = NSBezierPath(roundedRect: r, xRadius: radius, yRadius: radius)
            color.withAlphaComponent(fillAlpha).setFill()
            chip.fill()
            let border = NSBezierPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), xRadius: radius - 0.5, yRadius: radius - 0.5)
            color.withAlphaComponent(isPressed ? 0.9 : 0.55).setStroke()
            border.lineWidth = 1
            border.stroke()

            let key = keyString(item.key, color: Self.glyphColor(color))
            let ks = key.size()
            let kx = r.minX + 12
            guard kx + ks.width <= r.maxX - 8 else { continue }
            key.draw(at: NSPoint(x: kx, y: r.midY - ks.height / 2))

            let lx = kx + ks.width + 7
            let avail = r.maxX - lx - 12
            guard avail > 12 else { continue }
            let lh = (item.label as NSString).size(withAttributes: labelAttrs).height
            (item.label as NSString).draw(with: NSRect(x: lx, y: r.midY - lh / 2, width: avail, height: lh),
                                          options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine],
                                          attributes: labelAttrs)
        }
    }

    /// Modifier glyphs (⇧ ⌘ ⌥ ⌃) come from a fallback font and render smaller than the letters, so they are drawn
    /// as SF Symbols sized to the key font's cap height, in the same color.
    private static let modifierSymbols: [Character: String] = ["⇧": "shift", "⌘": "command", "⌥": "option", "⌃": "control"]

    private func keyString(_ key: String, color: NSColor) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let attrs: [NSAttributedString.Key: Any] = [.font: keyFont, .foregroundColor: color]
        for ch in key {
            if let name = Self.modifierSymbols[ch],
               let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
                   .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: keyFont.pointSize, weight: .heavy)
                       .applying(NSImage.SymbolConfiguration(paletteColors: [color]))) {
                let a = NSTextAttachment()
                a.image = img
                // Scale to the letters' cap height and sit on the baseline.
                let h = (keyFont.capHeight * 1.3).rounded()
                let w = img.size.width * h / max(img.size.height, 1)
                a.bounds = NSRect(x: 0, y: (keyFont.capHeight - h) / 2, width: w, height: h)
                let glyph = NSMutableAttributedString(attachment: a)
                glyph.addAttribute(.kern, value: 1.5, range: NSRange(location: 0, length: glyph.length))
                out.append(glyph)
            } else {
                out.append(NSAttributedString(string: String(ch), attributes: attrs))
            }
        }
        return out
    }

    /// The key glyph: the chip color lifted towards white in dark mode, deepened in light mode, so it reads on the fill.
    private static func glyphColor(_ c: NSColor) -> NSColor {
        NSColor(name: nil) { a in
            let dark = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let base = c.usingColorSpace(.sRGB) ?? c
            return (dark ? base.blended(withFraction: 0.35, of: .white) : base.blended(withFraction: 0.25, of: .black)) ?? base
        }
    }

    private static let truncating: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        return p
    }()

    // MARK: Mouse

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        rebuildTracking()
    }

    private func rebuildTracking() {
        if let t = trackingArea { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                               owner: self, userInfo: nil)
        addTrackingArea(t)
        trackingArea = t
        removeAllToolTips()
        for r in cellRects() { addToolTip(r, owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint,
                       userData data: UnsafeMutableRawPointer?) -> String {
        guard let i = index(at: point) else { return "" }
        let it = items[i]
        return it.hint.isEmpty ? "\(it.label)  —  \(it.key)" : "\(it.label)  —  \(it.key) or \(it.hint)"
    }

    override func layout() {
        super.layout()
        rebuildTracking()
    }

    override func mouseMoved(with event: NSEvent) { hovered = index(at: convert(event.locationInWindow, from: nil)) }
    override func mouseEntered(with event: NSEvent) { mouseMoved(with: event) }
    override func mouseExited(with event: NSEvent) { hovered = nil }

    override func mouseDown(with event: NSEvent) {
        let i = index(at: convert(event.locationInWindow, from: nil))
        pressed = i
        hovered = i
    }

    override func mouseDragged(with event: NSEvent) {
        hovered = index(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        guard let p = pressed, index(at: convert(event.locationInWindow, from: nil)) == p else { return }
        onCommand?(items[p].action)
    }
}
