import AVFoundation
import AVKit
import AppKit
import FMPreview
import PDFKit
import Quartz
import UniformTypeIdentifiers

/// Full viewer (Space): replaces the column area. Video/audio → AVPlayer, PDF → PDFKit, office/iWork/epub/RTF
/// documents → a live Quick Look view (scrollable sheets and pages), everything else → the preview renderer at full size. The FFmpeg backend for formats AVFoundation
/// can't open lands in M3 (docs/MEDIA.md).
@MainActor
final class ViewerView: NSView {
    private let player = AVPlayer()
    private let playerView = PassivePlayerView()
    private let pdfView = PassivePDFView()
    private let content = PreviewPaneView()
    private let quickLook = PassiveQLView(frame: .zero, style: .normal)!
    /// Our own controls (bottom-center, keyboard-aware); AVPlayerView's are off.
    private let hud = PlayerHUD()
    private var task: Task<Void, Never>?
    private var generation = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        playerView.player = player
        playerView.controlsStyle = .none
        playerView.showsFullScreenToggleButton = false
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        for v in [playerView, pdfView, quickLook, content] as [NSView] {
            v.isHidden = true
            addSubview(v)
        }
        addSubview(hud)
        hud.onRate = { [weak self] in self?.cycleRate() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    /// Mouse movement over a playing video brings the controls back.
    override func mouseMoved(with event: NSEvent) {
        if hasMedia { hud.poke() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        for v in [playerView, pdfView, quickLook, content] as [NSView] { v.frame = bounds }
        let w = min(PlayerHUD.size.width, bounds.width - 32)
        hud.frame = NSRect(x: ((bounds.width - w) / 2).rounded(), y: 28, width: w, height: PlayerHUD.size.height)
    }

    /// True while a playable audio/video item is loaded.
    var hasMedia: Bool { !playerView.isHidden && player.currentItem != nil }

    func show(path: String, size: Int64) {
        generation &+= 1
        task?.cancel()
        stop()
        let url = URL(fileURLWithPath: path)
        let type = UTType(filenameExtension: url.pathExtension)

        if let type, type.conforms(to: .audiovisualContent) {
            reveal(playerView, background: .black)
            player.replaceCurrentItem(with: AVPlayerItem(url: url))
            player.play()
            hud.attach(player)
            hud.poke()
            let generation = self.generation
            task = Task { [weak self] in
                let playable = (try? await AVURLAsset(url: url).load(.isPlayable)) ?? false
                guard let self, !playable, generation == self.generation else { return }
                self.stop()
                self.showGeneric(path: path, size: size,
                                 note: "AVFoundation can't play this format yet. The FFmpeg backend comes in M3.")
            }
            return
        }
        if let type, type.conforms(to: .pdf), let doc = PDFDocument(url: url) {
            pdfView.document = doc
            reveal(pdfView, background: .controlBackgroundColor)
            return
        }
        if let type, Self.isQuickLookDocument(type) {
            quickLook.previewItem = url as NSURL
            reveal(quickLook, background: .controlBackgroundColor)
            return
        }
        showGeneric(path: path, size: size, note: nil)
    }

    /// Office, iWork, epub, OpenDocument (composite content) and RTF: Quick Look renders them as real documents.
    static func isQuickLookDocument(_ t: UTType) -> Bool {
        t.conforms(to: .compositeContent) || t.conforms(to: .rtf) || t.conforms(to: .rtfd) || t.conforms(to: .flatRTFD)
    }

    private func showGeneric(path: String, size: Int64, note: String?) {
        reveal(content, background: .controlBackgroundColor)
        content.showNothing()
        let generation = self.generation
        let scale = window?.backingScaleFactor ?? 2
        let maxPixel = Int(max(bounds.width, bounds.height) * scale)
        let textSize = PreviewFont.richSize
        task = Task { [weak self] in
            let result = await BrowserViewController.loadPreview(path: path, size: size, maxPixel: maxPixel,
                                                                 scale: scale, textSize: textSize)
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            if let note, case .hex = result {
                self.content.show(.message(note))
            } else {
                self.content.show(result)
            }
        }
    }

    func stop() {
        hud.detach()
        player.pause()
        player.replaceCurrentItem(with: nil)
        pdfView.document = nil
        pdfView.autoScales = true
        if quickLook.previewItem != nil { quickLook.previewItem = nil }
    }

    func close() {
        generation &+= 1
        task?.cancel()
        stop()
        content.showNothing()
    }

    private func reveal(_ view: NSView, background: NSColor) {
        for v in [playerView, pdfView, quickLook, content] as [NSView] { v.isHidden = v !== view }
        layer?.backgroundColor = background.cgColor
    }

    // MARK: Player controls (docs/MEDIA.md §3)

    func togglePlay() {
        if player.timeControlStatus == .paused { player.play() } else { player.pause() }
        hud.poke()
    }

    /// HUD rate button: 1 → 1.25 → 1.5 → 2 → 0.5 → 0.75 → 1.
    private func cycleRate() {
        let steps: [Float] = [1, 1.25, 1.5, 2, 0.5, 0.75]
        let i = steps.firstIndex(of: player.defaultRate) ?? 0
        player.defaultRate = steps[(i + 1) % steps.count]
        if player.rate != 0 { player.rate = player.defaultRate }
        hud.poke()
    }

    func seek(by seconds: Double) {
        guard let item = player.currentItem else { return }
        var t = player.currentTime().seconds + seconds
        let duration = item.duration.seconds
        if duration.isFinite { t = min(t, duration - 0.1) }
        player.seek(to: CMTime(seconds: max(0, t), preferredTimescale: 600))
        hud.poke()
    }

    /// YouTube-style: 0…9 → 0%…90% of the duration.
    func seek(toFraction fraction: Double) {
        guard let duration = player.currentItem?.duration.seconds, duration.isFinite, duration > 0 else { return }
        player.seek(to: CMTime(seconds: duration * fraction, preferredTimescale: 600))
        hud.poke()
    }

    func changeVolume(_ delta: Float) {
        player.volume = min(1, max(0, player.volume + delta))
        player.isMuted = false
        hud.poke()
    }

    func toggleMute() { player.isMuted.toggle(); hud.poke() }

    func stepFrame(_ count: Int) {
        player.pause()
        player.currentItem?.step(byCount: count)
        hud.poke()
    }

    func changeRate(_ delta: Float) {
        let rate = min(4, max(0.25, player.defaultRate + delta))
        player.defaultRate = rate
        if player.rate != 0 { player.rate = rate }
        hud.poke()
    }

    func resetRate() {
        player.defaultRate = 1
        if player.rate != 0 { player.rate = 1 }
        hud.poke()
    }

    /// A document is showing (PDF, Quick Look document, text/hex/Markdown): arrows and PageUp/PageDown scroll it.
    var isScrollable: Bool {
        !pdfView.isHidden || !quickLook.isHidden || (!content.isHidden && content.isShowingText)
    }

    var isShowingImage: Bool { !content.isHidden && content.isShowingImage }

    /// Arrow keys on an image: pan when zoomed in.
    func panImage(dx: CGFloat, dy: CGFloat) { content.panImage(dx: dx, dy: dy) }

    /// ←/→ on documents: horizontal scroll (wide sheets, long lines).
    func scrollHorizontally(points: CGFloat) {
        if !pdfView.isHidden, let sv = pdfView.documentView?.enclosingScrollView {
            var o = sv.contentView.bounds.origin
            o.x = min(max(0, o.x + points), max(0, (sv.documentView?.frame.width ?? 0) - sv.contentView.bounds.width))
            sv.contentView.scroll(to: o)
            sv.reflectScrolledClipView(sv.contentView)
        } else if !quickLook.isHidden {
            synthesizeScroll(in: quickLook, dx: points, dy: 0)
        } else if !content.isHidden {
            content.scrollTextHorizontally(by: points)
        }
    }

    /// Quick Look's content (often a web view) has no scroll API: deliver a pixel scroll-wheel event to the view
    /// under the preview's center, as a trackpad would. `dy` > 0 scrolls towards the end.
    private func synthesizeScroll(in view: NSView, dx: CGFloat, dy: CGFloat) {
        guard let window else { return }
        let centerInWindow = view.convert(NSPoint(x: view.bounds.midX, y: view.bounds.midY), to: nil)
        let screen = window.convertPoint(toScreen: centerInWindow)
        let primaryTop = NSScreen.screens.first?.frame.maxY ?? 0
        guard let cg = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2,
                               wheel1: Int32(-dy.rounded()), wheel2: Int32(-dx.rounded()), wheel3: 0) else { return }
        cg.location = CGPoint(x: screen.x, y: primaryTop - screen.y)
        guard let event = NSEvent(cgEvent: cg),
              let target = window.contentView?.hitTest(window.contentView!.convert(centerInWindow, from: nil)) else { return }
        target.scrollWheel(with: event)
    }

    /// `pages` is a fraction of the visible height (±1 = PageDown/PageUp); otherwise scroll by points.
    func scroll(points: CGFloat = 0, pages: CGFloat = 0) {
        if !pdfView.isHidden, let sv = pdfView.documentView?.enclosingScrollView {
            sv.scrollContent(by: points + pages * sv.contentView.bounds.height * 0.9)
        } else if !quickLook.isHidden {
            synthesizeScroll(in: quickLook, dx: 0, dy: points + pages * quickLook.bounds.height * 0.9)
        } else if !content.isHidden {
            content.scrollText(by: points + pages * content.textPageHeight * 0.9)
        }
    }

    /// ⌘+ / ⌘− / ⌘0. `direction` +1 in, -1 out, 0 = fit. PDF: PDFKit zoom; image: centered zoom
    /// (drag to pan, pinch works too); text/hex: preview font size; video: nothing.
    func zoom(_ direction: Int) {
        if !pdfView.isHidden {
            switch direction {
            case 1: pdfView.zoomIn(nil)
            case -1: pdfView.zoomOut(nil)
            default: pdfView.autoScales = true
            }
        } else if !content.isHidden {
            content.zoom(direction)
        }
    }

    /// J/K: page through PDFs, scroll text.
    func seek(lines: Int) {
        if !pdfView.isHidden {
            if lines > 0 { pdfView.goToNextPage(nil) } else { pdfView.goToPreviousPage(nil) }
        } else if !content.isHidden {
            content.seek(lines: lines)
        }
    }
}

/// Keyboard stays with BrowserView; these views are mouse-only so our keymap keeps working.
private final class PassivePlayerView: AVPlayerView {
    override var acceptsFirstResponder: Bool { false }
}

private final class PassivePDFView: PDFView {
    override var acceptsFirstResponder: Bool { false }
}

private final class PassiveQLView: QLPreviewView {
    override var acceptsFirstResponder: Bool { false }
}
