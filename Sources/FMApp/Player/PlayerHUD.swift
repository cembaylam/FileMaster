import AVFoundation
import AppKit

/// Floating playback controls, bottom-center over the video (replaces AVPlayerView's controls, which only react
/// to the mouse and can't be shown from the keyboard or positioned). Shown on any player key and on mouse movement;
/// hides after a few seconds while playing, stays while paused. Controls never take keyboard focus, so the viewer
/// keymap keeps working.
///
///   🔊 ━━━━●   ⏪  ⏸  ⏩          1×
///   00:02  ●━━━━━━━━━━━━━━━━━━━━  11:09
@MainActor
final class PlayerHUD: NSVisualEffectView {
    static let size = NSSize(width: 560, height: 86)
    private static let hideDelay: TimeInterval = 2.5

    private weak var player: AVPlayer?
    private var timeObserver: Any?
    private var hideWork: DispatchWorkItem?
    private var scrubbing = false

    private let muteButton = HUDButton(symbol: "speaker.wave.2.fill", size: 14)
    private let volume = NSSlider(value: 1, minValue: 0, maxValue: 1, target: nil, action: nil)
    private let back = HUDButton(symbol: "gobackward.10", size: 18)
    private let playPause = HUDButton(symbol: "pause.fill", size: 24)
    private let forward = HUDButton(symbol: "goforward.10", size: 18)
    private let rateButton = HUDButton(title: "1×")
    private let elapsed = NSTextField(labelWithString: "00:00")
    private let remaining = NSTextField(labelWithString: "00:00")
    private let scrubber = NSSlider(value: 0, minValue: 0, maxValue: 1, target: nil, action: nil)

    /// Rate changes go through the viewer so its keyboard state (defaultRate) stays in sync.
    var onRate: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .darkAqua)
        wantsLayer = true
        layer?.cornerRadius = 16
        layer?.masksToBounds = true
        layer?.borderWidth = 0.5
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        alphaValue = 0
        isHidden = true

        for f in [elapsed, remaining] {
            f.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            f.textColor = .secondaryLabelColor
        }
        remaining.alignment = .right
        for s in [volume, scrubber] {
            s.controlSize = .small
            s.refusesFirstResponder = true
            s.target = self
        }
        volume.action = #selector(volumeChanged)
        scrubber.action = #selector(scrubbed)
        scrubber.isContinuous = true
        muteButton.onClick = { [weak self] in self?.player?.isMuted.toggle(); self?.refresh() }
        back.onClick = { [weak self] in self?.skip(-10) }
        forward.onClick = { [weak self] in self?.skip(10) }
        playPause.onClick = { [weak self] in
            guard let p = self?.player else { return }
            if p.timeControlStatus == .paused { p.play() } else { p.pause() }
            self?.poke()
        }
        rateButton.onClick = { [weak self] in self?.onRate?() }
        for v in [muteButton, volume, back, playPause, forward, rateButton, elapsed, scrubber, remaining] as [NSView] {
            addSubview(v)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        let w = bounds.width, h = bounds.height
        // Top row (flipped = false: y grows upwards)
        let rowY = h - 44
        muteButton.frame = NSRect(x: 16, y: rowY + 4, width: 24, height: 24)
        volume.frame = NSRect(x: 44, y: rowY + 6, width: 96, height: 20)
        playPause.frame = NSRect(x: (w - 40) / 2, y: rowY, width: 40, height: 32)
        back.frame = NSRect(x: playPause.frame.minX - 52, y: rowY + 2, width: 36, height: 28)
        forward.frame = NSRect(x: playPause.frame.maxX + 16, y: rowY + 2, width: 36, height: 28)
        rateButton.frame = NSRect(x: w - 60, y: rowY + 3, width: 44, height: 26)
        // Bottom row
        elapsed.frame = NSRect(x: 16, y: 12, width: 64, height: 16)
        remaining.frame = NSRect(x: w - 80, y: 12, width: 64, height: 16)
        scrubber.frame = NSRect(x: 84, y: 10, width: w - 168, height: 20)
    }

    // MARK: Player binding

    func attach(_ p: AVPlayer) {
        detach()
        player = p
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 4), queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        refresh()
    }

    func detach() {
        if let o = timeObserver { player?.removeTimeObserver(o) }
        timeObserver = nil
        player = nil
        hideNow()
    }

    func refresh() {
        guard let p = player else { return }
        let t = p.currentTime().seconds
        let d = p.currentItem?.duration.seconds ?? .nan
        if !scrubbing, d.isFinite, d > 0 { scrubber.doubleValue = t / d }
        elapsed.stringValue = Self.format(t)
        remaining.stringValue = d.isFinite ? Self.format(d) : "--:--"
        let playing = p.timeControlStatus != .paused
        playPause.setSymbol(playing ? "pause.fill" : "play.fill")
        volume.doubleValue = Double(p.volume)
        muteButton.setSymbol(p.isMuted || p.volume == 0 ? "speaker.slash.fill"
                             : p.volume < 0.34 ? "speaker.wave.1.fill" : p.volume < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
        let rate = p.defaultRate
        rateButton.title = rate == 1 ? "1×" : String(format: "%g×", rate)
    }

    static func format(_ s: Double) -> String {
        guard s.isFinite, s >= 0 else { return "00:00" }
        let total = Int(s)
        let h = total / 3600, m = total / 60 % 60, sec = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%02d:%02d", m, sec)
    }

    // MARK: Actions

    private func skip(_ seconds: Double) {
        guard let p = player else { return }
        p.seek(to: CMTime(seconds: max(0, p.currentTime().seconds + seconds), preferredTimescale: 600))
        poke()
    }

    @objc private func volumeChanged() {
        player?.volume = Float(volume.doubleValue)
        player?.isMuted = false
        poke()
    }

    @objc private func scrubbed() {
        guard let p = player, let d = p.currentItem?.duration.seconds, d.isFinite else { return }
        let ended = NSApp.currentEvent?.type == .leftMouseUp
        scrubbing = !ended
        p.seek(to: CMTime(seconds: scrubber.doubleValue * d, preferredTimescale: 600),
               toleranceBefore: ended ? .zero : CMTime(value: 1, timescale: 2), toleranceAfter: ended ? .zero : CMTime(value: 1, timescale: 2))
        elapsed.stringValue = Self.format(scrubber.doubleValue * d)
        poke()
    }

    // MARK: Show / hide

    /// Show now and (re)start the auto-hide timer. Called for every player key and mouse move.
    func poke() {
        guard player != nil else { return }
        refresh()
        if isHidden || alphaValue < 1 {
            isHidden = false
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.15
                animator().alphaValue = 1
            }
        }
        scheduleHide()
    }

    private func scheduleHide() {
        hideWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            // Paused, or the mouse is over the controls: keep them up.
            if self.player?.timeControlStatus == .paused || self.isMouseInside { self.scheduleHide(); return }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.35
                self.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    if self?.alphaValue == 0 { self?.isHidden = true }
                }
            })
        }
        hideWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.hideDelay, execute: work)
    }

    func hideNow() {
        hideWork?.cancel()
        alphaValue = 0
        isHidden = true
    }

    private var isMouseInside: Bool {
        guard let w = window else { return false }
        return bounds.contains(convert(w.mouseLocationOutsideOfEventStream, from: nil))
    }
}

/// Borderless symbol/title button that never takes focus; dims while pressed.
@MainActor
final class HUDButton: NSButton {
    var onClick: (() -> Void)?
    private var symbolSize: CGFloat = 16

    convenience init(symbol: String, size: CGFloat) {
        self.init(frame: .zero)
        symbolSize = size
        setSymbol(symbol)
        imagePosition = .imageOnly
        common()
    }

    convenience init(title: String) {
        self.init(frame: .zero)
        self.title = title
        font = .monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
        common()
    }

    private func common() {
        isBordered = false
        bezelStyle = .regularSquare
        refusesFirstResponder = true
        contentTintColor = .white
        target = self
        action = #selector(clicked)
    }

    private var currentSymbol = ""
    func setSymbol(_ name: String) {
        guard name != currentSymbol else { return }
        currentSymbol = name
        image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: symbolSize, weight: .semibold))
    }

    @objc private func clicked() { onClick?() }
    override var acceptsFirstResponder: Bool { false }
}
