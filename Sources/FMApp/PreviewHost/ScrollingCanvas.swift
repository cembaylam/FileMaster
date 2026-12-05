import AppKit

/// A view the size of its pane that scrolls its content by an offset and draws only what is visible.
/// Used instead of NSScrollView for previews: a document view as tall as a 6,000-line file is a giant backing layer
/// (tens of ms to allocate and clear), while this costs the same for 10 lines or 10 million.
/// Subclasses set `contentSize` and implement `drawContent(visible:)` in content coordinates.
@MainActor
class ScrollingCanvas: NSView {
    var contentSize: NSSize = .zero {
        didSet { if contentSize != oldValue { scroll(to: offset) } }
    }
    private(set) var offset: NSPoint = .zero
    private var indicatorVisible = false
    private var fadeWork: DispatchWorkItem?

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { false }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = true // macOS 14+ defaults to false: scrolled content would paint over neighbouring columns
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private var maxOffset: NSPoint {
        NSPoint(x: max(0, contentSize.width - bounds.width), y: max(0, contentSize.height - bounds.height))
    }

    func scroll(to p: NSPoint) {
        let m = maxOffset
        let clamped = NSPoint(x: min(max(0, p.x), m.x).rounded(), y: min(max(0, p.y), m.y).rounded())
        guard clamped != offset else { return }
        offset = clamped
        showIndicator()
        needsDisplay = true
    }

    func scroll(by dy: CGFloat) { scroll(to: NSPoint(x: offset.x, y: offset.y + dy)) }

    var pageHeight: CGFloat { bounds.height }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        scroll(to: offset)
    }

    private enum Axis { case none, x, y }
    /// Trackpad gestures lock to their dominant direction (like NSScrollView), so a vertical swipe with a little
    /// sideways drift doesn't slide the text horizontally. The lock carries through the momentum phase.
    private var axis: Axis = .none

    override func scrollWheel(with e: NSEvent) {
        var dx = e.scrollingDeltaX, dy = e.scrollingDeltaY
        if e.hasPreciseScrollingDeltas {
            if e.phase.contains(.began) || (e.phase.isEmpty && e.momentumPhase.isEmpty) { axis = .none }
            if axis == .none, dx != 0 || dy != 0 { axis = abs(dx) > abs(dy) ? .x : .y }
            if axis == .x { dy = 0 } else if axis == .y { dx = 0 }
        } else {
            dx *= 48; dy *= 48 // mouse wheel lines → points
        }
        scroll(to: NSPoint(x: offset.x - dx, y: offset.y - dy))
    }

    /// Draw `visible` (content coordinates). The context is already translated by -offset.
    func drawContent(visible: NSRect) {}

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.clip(to: bounds)
        ctx.translateBy(x: -offset.x, y: -offset.y)
        drawContent(visible: dirtyRect.offsetBy(dx: offset.x, dy: offset.y))
        ctx.restoreGState()
        drawIndicator()
    }

    // MARK: Overlay scroll indicator (shown while scrolling, like macOS overlay scrollers)

    private func showIndicator() {
        guard contentSize.height > bounds.height + 1 else { return }
        indicatorVisible = true
        fadeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.indicatorVisible = false
            self?.needsDisplay = true
        }
        fadeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9, execute: work)
    }

    private func drawIndicator() {
        guard indicatorVisible, contentSize.height > bounds.height else { return }
        let h = max(24, bounds.height * bounds.height / contentSize.height)
        let y = (bounds.height - h) * offset.y / max(1, contentSize.height - bounds.height)
        NSColor.labelColor.withAlphaComponent(0.35).setFill()
        NSBezierPath(roundedRect: NSRect(x: bounds.width - 7, y: y + 2, width: 5, height: h - 4), xRadius: 2.5, yRadius: 2.5).fill()
    }
}
