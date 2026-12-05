import AppKit
import FMPreview
import WebKit

/// Right column. Hosts one of: directory listing, image, text/hex, rendered Markdown, or a message.
@MainActor
final class PreviewPaneView: NSView {
    let dirList = FileListView()
    private let imageView = ImageLayerView()
    private let caption = NSTextField(labelWithString: "")
    /// Custom-drawn, O(visible lines) — see CodeTextView.
    private let textView = CodeTextView()
    private let messageLabel = NSTextField(labelWithString: "")
    /// Rendered Markdown, laid out off the main thread (RichLayout), drawn by RichTextView.
    private let richView = RichTextView()
    private var lastRich: RichText?
    private var richTask: Task<Void, Never>?
    /// HTML pages. Created on first use (WebKit spin-up), then reused; JavaScript off for previewed pages.
    private var webView: PassiveWebView?

    /// Last text shown, kept so a font size change can re-render it.
    private var lastText: (String, [SyntaxToken])?

    override init(frame: NSRect) {
        super.init(frame: frame)
        dirList.isActive = false

        caption.font = .systemFont(ofSize: 11)
        caption.textColor = .secondaryLabelColor
        caption.alignment = .center

        messageLabel.textColor = .secondaryLabelColor
        messageLabel.alignment = .center

        for v in allViews {
            v.isHidden = true
            addSubview(v)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(fontDidChange),
                                               name: PreviewFont.didChange, object: nil)
    }

    private var allViews: [NSView] { [dirList, imageView, caption, textView, richView, messageLabel] + (webView.map { [$0] } ?? []) }

    @objc private func fontDidChange() {
        if !richView.isHidden, lastRich != nil {
            requestRichLayout(keepOffset: true)
            return
        }
        guard !textView.isHidden, lastText != nil else { return }
        textView.fontChanged()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let b = bounds
        dirList.frame = b
        textView.frame = b
        webView?.frame = b
        let widthChanged = abs(richView.frame.width - b.width) > 0.5
        richView.frame = b
        if widthChanged, !richView.isHidden, lastRich != nil { requestRichLayout(keepOffset: true) }
        let captionH: CGFloat = 18
        imageView.frame = NSRect(x: 8, y: 8, width: b.width - 16, height: b.height - 16 - captionH)
        caption.frame = NSRect(x: 8, y: b.height - captionH - 4, width: b.width - 16, height: captionH)
        messageLabel.frame = NSRect(x: 8, y: b.height / 2 - 10, width: b.width - 16, height: 20)
    }

    /// Pixel size an image preview should be decoded at.
    var maxPixel: Int {
        let scale = window?.backingScaleFactor ?? 2
        return Int(max(bounds.width, bounds.height) * scale)
    }

    private func reveal(_ views: NSView...) {
        for v in allViews {
            v.isHidden = !views.contains(v)
        }
    }

    func showDirectory() {
        reveal(dirList)
    }

    func showNothing() {
        imageView.image = nil
        reveal()
    }

    func show(_ result: PreviewResult) {
        switch result {
        case let .image(img, text):
            imageView.setZoom(1)
            imageView.image = img.cgImage
            caption.stringValue = text
            reveal(imageView, caption)
        case let .text(s, truncated, highlights):
            setText(truncated ? s + "\n…" : s, highlights: highlights)
        case let .rich(r, _):
            imageView.image = nil
            lastRich = r
            richView.setLayout(nil, keepOffset: false)
            reveal(richView)
            requestRichLayout(keepOffset: false)
        case let .html(url):
            imageView.image = nil
            let web = webView ?? makeWebView()
            web.stopLoading()
            web.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
            reveal(web)
        case let .hex(s, total):
            setText(s + (total > 4096 ? "… \(total - 4096) more bytes" : ""), highlights: [])
        case let .message(s):
            imageView.image = nil
            messageLabel.stringValue = s
            reveal(messageLabel)
        }
    }

    private func setText(_ s: String, highlights: [SyntaxToken]) {
        imageView.image = nil
        richTask?.cancel()
        lastText = (s, highlights)
        textView.setText(s, tokens: highlights)
        reveal(textView)
    }

    /// Lay out the current Markdown at the pane's width, off the main thread (re-rendering first if the font size
    /// changed since it was rendered). The old layout stays visible until the new one is ready.
    private func requestRichLayout(keepOffset: Bool) {
        richTask?.cancel()
        guard let rich = lastRich else { return }
        let width = richView.layoutWidth
        let size = PreviewFont.richSize
        richTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(keepOffset ? 60 : 0)) // coalesce live resizes
            if Task.isCancelled { return }
            let inner = Task.detached(priority: .utility) { () -> RichLayout in
                let r = rich.textSize == size ? rich : MarkdownRenderer.render(rich.source, textSize: size)
                return RichLayout.make(r, width: width)
            }
            let layout = await withTaskCancellationHandler { await inner.value } onCancel: { inner.cancel() }
            guard let self, !Task.isCancelled, self.lastRich?.source == rich.source else { return }
            self.richView.setLayout(layout, keepOffset: keepOffset)
        }
    }

    private func makeWebView() -> PassiveWebView {
        let config = WKWebViewConfiguration()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        config.websiteDataStore = .nonPersistent()
        let web = PassiveWebView(frame: bounds, configuration: config)
        web.isHidden = true
        web.allowsMagnification = true
        addSubview(web)
        webView = web
        return web
    }

    private var isShowingWeb: Bool { webView.map { !$0.isHidden } ?? false }

    /// Scroll the page (our own script; page scripts stay disabled).
    private func scrollWeb(dx: CGFloat = 0, dy: CGFloat) {
        webView?.evaluateJavaScript("window.scrollBy(\(Int(dx)), \(Int(dy)))", completionHandler: nil)
    }

    private var visibleCanvas: ScrollingCanvas? {
        !textView.isHidden ? textView : !richView.isHidden ? richView : nil
    }

    /// yazi `seek`: scroll the preview by lines.
    func seek(lines: Int) {
        if !dirList.isHidden {
            dirList.scroll(by: lines)
        } else if isShowingWeb {
            scrollWeb(dy: CGFloat(lines) * 18)
        } else if let canvas = visibleCanvas {
            canvas.scroll(by: CGFloat(lines) * textView.lineStep)
        }
    }

    var isShowingText: Bool { visibleCanvas != nil || isShowingWeb }
    var isShowingImage: Bool { !imageView.isHidden }

    /// Viewer arrows on an image: pan when zoomed (content moves opposite to the arrow, like scrolling).
    func panImage(dx: CGFloat, dy: CGFloat) { imageView.pan(dx: -dx, dy: dy) }

    /// Horizontal scroll for long lines.
    func scrollTextHorizontally(by points: CGFloat) {
        if isShowingWeb { scrollWeb(dx: points, dy: 0); return }
        guard let c = visibleCanvas else { return }
        c.scroll(to: NSPoint(x: c.offset.x + points, y: c.offset.y))
    }

    /// Viewer zoom: image → magnify, text → preview font size. `direction` +1/-1, 0 = reset.
    func zoom(_ direction: Int) {
        if !imageView.isHidden {
            imageView.setZoom(direction == 0 ? 1 : imageView.zoom * (direction > 0 ? 1.25 : 0.8))
        } else if isShowingWeb, let web = webView {
            web.pageZoom = direction == 0 ? 1 : min(4, max(0.3, web.pageZoom * (direction > 0 ? 1.15 : 0.87)))
        } else if visibleCanvas != nil {
            PreviewFont.setSize(direction == 0 ? PreviewFont.defaultSize : PreviewFont.size + CGFloat(direction))
        }
    }

    /// Scroll text/hex content by points; `page` uses the visible height.
    func scrollText(by points: CGFloat) {
        if isShowingWeb { scrollWeb(dy: points) } else { visibleCanvas?.scroll(by: points) }
    }
    var textPageHeight: CGFloat { isShowingWeb ? bounds.height : visibleCanvas?.pageHeight ?? 0 }
}

extension NSScrollView {
    /// Scroll vertically by `dy` points (positive = towards the end), clamped, for flipped or unflipped documents.
    func scrollContent(by dy: CGFloat) {
        guard let doc = documentView else { return }
        let clip = contentView
        var origin = clip.bounds.origin
        let maxY = max(0, doc.frame.height - clip.bounds.height)
        origin.y = min(max(0, origin.y + (doc.isFlipped ? dy : -dy)), maxY)
        clip.scroll(to: origin)
        reflectScrolledClipView(clip)
    }
}

/// Shows a CGImage via a sublayer's contents (GPU-composited, no NSImage conversion). Zoom scales the
/// sublayer around the center; drag pans while zoomed; trackpad pinch zooms.
@MainActor
final class ImageLayerView: NSView {
    var image: CGImage? { didSet { imageLayer.contents = image } }
    private let imageLayer = CALayer()
    private(set) var zoom: CGFloat = 1
    private var pan = CGPoint.zero

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspect
        imageLayer.actions = ["contents": NSNull(), "transform": NSNull(), "bounds": NSNull(), "position": NSNull()]
        layer?.addSublayer(imageLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        imageLayer.bounds = bounds
        imageLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        applyTransform()
    }

    func setZoom(_ z: CGFloat) {
        zoom = min(max(z, 1), 32)
        if zoom == 1 { pan = .zero }
        applyTransform()
    }

    private func applyTransform() {
        // Keep the image covering the view: clamp the pan to the zoomed overflow.
        let maxX = bounds.width * (zoom - 1) / 2, maxY = bounds.height * (zoom - 1) / 2
        pan = CGPoint(x: min(max(pan.x, -maxX), maxX), y: min(max(pan.y, -maxY), maxY))
        imageLayer.setAffineTransform(CGAffineTransform(translationX: pan.x, y: pan.y).scaledBy(x: zoom, y: zoom))
    }

    /// Keyboard pan (viewer arrows) while zoomed in.
    func pan(dx: CGFloat, dy: CGFloat) {
        guard zoom > 1 else { return }
        pan.x += dx
        pan.y += dy
        applyTransform()
    }

    override func mouseDragged(with event: NSEvent) {
        guard zoom > 1 else { return }
        pan.x += event.deltaX
        pan.y += isFlipped ? event.deltaY : -event.deltaY
        applyTransform()
    }

    override func magnify(with event: NSEvent) {
        setZoom(zoom * (1 + event.magnification))
    }
}

/// Web view that never takes keyboard focus (the browser keymap keeps working); mouse/trackpad scrolling still works.
final class PassiveWebView: WKWebView {
    override var acceptsFirstResponder: Bool { false }
}
