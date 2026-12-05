#if DEBUG
import AppKit
import FMCore

extension NSView {
    func firstDescendant<T: NSView>(_ type: T.Type) -> T? {
        if let v = self as? T { return v }
        for s in subviews { if let v = s.firstDescendant(type) { return v } }
        return nil
    }
}

/// Debug-only UI driver: replays key events from `FM_SCRIPT` through NSApp.sendEvent, so features can be
/// exercised (and screenshotted from outside) without Accessibility permission. Steps are separated by `|`:
///   `j`  `<Space>`  `<D-c>`  `<S-Down>`   one key (yazi notation)
///   `type:some text`                       types characters (into a prompt/picker field)
///   `sleep:500`                            waits (ms); every step also waits FM_SCRIPT_DELAY (default 250 ms)
///   `action:search global`                runs a keymap command directly (⌘-keys need the app to be active)
///   `snap:/path/out.png`                   renders the key window's content view to a PNG (no Screen Recording needed)
/// Example: FM_SCRIPT='a|type:new.txt|<Enter>|sleep:800|r' build/FileMaster.app/Contents/MacOS/FileMaster ~/tmp
@MainActor
enum ScriptDriver {
    static func runIfRequested() {
        let env = ProcessInfo.processInfo.environment
        guard let script = env["FM_SCRIPT"], !script.isEmpty else { return }
        let delay = Int(env["FM_SCRIPT_DELAY"] ?? "") ?? 250
        let steps = script.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            // Another instance may own activation; keep asking until our window is key (max ~5 s).
            for _ in 0..<50 where NSApp.keyWindow == nil {
                NSApp.activate()
                NSApp.windows.first(where: \.isVisible)?.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(100))
            }
            for step in steps {
                if step.hasPrefix("sleep:") {
                    try? await Task.sleep(for: .milliseconds(Int(step.dropFirst(6)) ?? 0))
                    continue
                }
                if step.hasPrefix("action:") {
                    let bv = NSApp.windows.lazy.compactMap { $0.contentView?.firstDescendant(BrowserView.self) }.first
                    if let action = Action(command: String(step.dropFirst(7))) { bv?.controller?.perform(action) }
                    try? await Task.sleep(for: .milliseconds(delay))
                    continue
                }
                if step.hasPrefix("snap:") {
                    snap(to: String(step.dropFirst(5)))
                    continue
                }
                if step.hasPrefix("type:") {
                    for c in step.dropFirst(5) { send(String(c), keyCode: 0, mods: []) }
                } else {
                    key(step)
                }
                try? await Task.sleep(for: .milliseconds(delay))
            }
        }
    }

    private static func snap(to path: String) {
        guard let v = (NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible))?.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func key(_ token: String) {
        guard token.hasPrefix("<"), token.hasSuffix(">"), token.count > 2 else {
            send(token, keyCode: 0, mods: [])
            return
        }
        var body = String(token.dropFirst().dropLast())
        var mods: NSEvent.ModifierFlags = []
        while body.count > 2, body.dropFirst().first == "-" {
            switch body.first! {
            case "C": mods.insert(.control)
            case "A": mods.insert(.option)
            case "S": mods.insert(.shift)
            case "D": mods.insert(.command)
            default: break
            }
            body.removeFirst(2)
        }
        func fn(_ k: Int) -> String { String(Character(UnicodeScalar(UInt32(k))!)) }
        let special: [String: (String, UInt16)] = [
            "Esc": ("\u{1b}", 53), "Enter": ("\r", 36), "Tab": ("\t", 48), "Space": (" ", 49),
            "Backspace": ("\u{7f}", 51), "Up": (fn(NSUpArrowFunctionKey), 126), "Down": (fn(NSDownArrowFunctionKey), 125),
            "Left": (fn(NSLeftArrowFunctionKey), 123), "Right": (fn(NSRightArrowFunctionKey), 124),
            "PageUp": (fn(NSPageUpFunctionKey), 116), "PageDown": (fn(NSPageDownFunctionKey), 121),
            "F1": (fn(NSF1FunctionKey), 122), "F2": (fn(NSF2FunctionKey), 120),
            "F3": (fn(NSF3FunctionKey), 99), "F5": (fn(NSF5FunctionKey), 96), "F7": (fn(NSF7FunctionKey), 98),
        ]
        if let (chars, code) = special[body] {
            send(chars, keyCode: code, mods: mods)
        } else {
            send(body, keyCode: ansiKeyCode[Character(body.lowercased().prefix(1).isEmpty ? " " : String(body.lowercased().prefix(1)))] ?? 0,
                 mods: mods)
        }
    }

    /// ANSI virtual key codes: macOS matches ⌘-shortcuts by physical key, so ⌘S must carry the S key's code.
    private static let ansiKeyCode: [Character: UInt16] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13,
        "e": 14, "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25,
        "7": 26, "-": 27, "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "`": 50,
    ]

    private static func send(_ chars: String, keyCode: UInt16, mods: NSEvent.ModifierFlags) {
        guard let window = NSApp.keyWindow ?? NSApp.windows.first(where: \.isVisible) else { return }
        for type in [NSEvent.EventType.keyDown, .keyUp] {
            guard let e = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: mods, timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, characters: chars,
                                           charactersIgnoringModifiers: chars, isARepeat: false, keyCode: keyCode)
            else { continue }
            NSApp.sendEvent(e)
        }
    }
}
#endif
