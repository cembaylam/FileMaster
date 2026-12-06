# Architecture Decision Records

Format: each ADR has an ID, date, status, the decision, and why. To change a decision, add a new ADR that
supersedes the old one; don't edit history.

---

## ADR-001 — Platform: macOS 27+, arm64 only
*2026-11-01 · Accepted*

Supports only the current OS and Apple Silicon (dev machine: M1 Pro, macOS 27.2, Xcode 27.2, Swift 6.4).
**Why:** the user asked for no back-compat. This lets us use the newest AppKit, AVFoundation, Swift concurrency
and ImageIO APIs without availability checks, and lets us tune for arm64 (NEON/Accelerate, VideoToolbox, unified memory).

## ADR-002 — UI: AppKit for the hot path, SwiftUI only for cold UI
*2026-11-01 · Accepted*

The window, the column views, the preview host and the player are AppKit. The file list is a **custom layer-backed
NSView** that draws only the visible rows, with fixed row height, cached Core Text lines, and no Auto Layout inside
the list. Settings, the about window and simple dialogs may use SwiftUI.
**Why:** the user wants it "very very fast". NSTableView and SwiftUI List add per-row view overhead and layout passes.
yazi-style dense lists with key repeat at 120 Hz need roughly <2 ms per redraw. If the custom view turns out
not to be worth it, `NSTableView` (cell reuse, fixed height) is the fallback.

## ADR-003 — Look: native chrome, yazi layout
*2026-11-01 · Accepted*

A real macOS window: unified translucent titlebar and toolbar, native tabs or tab bar, system font
(SF Pro, SF Mono for hex and code), system accent and selection colors, follows light/dark mode. The content area
is yazi's 3-column layout with default ratio **1 : 4 : 3** (parent : current : preview), dense rows, and a status bar
at the bottom like yazi's (mode, permissions, size, position `n/N`, task progress).

## ADR-004 — Distribution: personal / Developer ID, no sandbox
*2026-11-01 · Accepted*

App Sandbox is off. Hardened runtime is on, with entitlements:
`com.apple.security.cs.disable-library-validation` (load third-party plugin dylibs) and
`com.apple.security.cs.allow-jit` (not needed now; add it only if something requires it). Signing is ad-hoc (`codesign -s -`)
during development, Developer ID later if needed. The user should grant Full Disk Access in System Settings for full coverage.
**Why:** a sandboxed file manager has to go through security-scoped bookmarks everywhere and can't run external
tools or load plugins freely. ForkLift and Path Finder ship unsandboxed for the same reason.

## ADR-005 — Build system: SwiftPM + Makefile, no Xcode project
*2026-11-01 · Accepted*

`Package.swift` defines all modules. `make app` assembles `FileMaster.app` (Info.plist, entitlements, resources,
`Contents/Frameworks/libFMPluginKit.dylib`, bundled FFmpeg dylibs, and the built-in `Contents/PlugIns`)
and signs it.
**Why:** this is fully reproducible from the CLI across sessions and there are no pbxproj merge headaches. Xcode can still open
`Package.swift` for debugging and Instruments. If we hit a limit (asset catalogs, etc.), revisit with XcodeGen.

## ADR-006 — Plugins: native Swift bundles against a stable SDK
*2026-11-01 · Accepted (user choice)*

Plugins are `.fmplugin` bundles (an NSBundle containing a Swift dylib) loaded in-process at runtime. They link against
`FMPluginKit`, a **dynamic library built with `-enable-library-evolution`** so that its ABI stays stable across app
updates. Details are in `docs/PLUGINS.md`.
**Why (user):** native speed and full API power.
**Known costs and mitigations:** a crash in a plugin takes down the app. To limit that, a crash sentinel auto-disables
the offending plugin on the next launch, holding ⌥ at launch or passing `--safe-mode` disables all plugins,
and plugins run under per-call timeouts and cancellation. Later, an optional XPC preview host could run untrusted previewers
out-of-process (ADR to be written if we do it).
Built-in previewers implement the **same protocols** (dogfooding), but they're compiled into the app.

## ADR-007 — Media: AVFoundation first, FFmpeg fallback
*2026-11-01 · Accepted*

Anything AVFoundation can open (mp4/mov/m4v/HEVC/ProRes/AAC/ALAC/MP3/WAV/FLAC…) plays through `AVPlayer`
(hardware decode, lowest power). For containers or codecs it can't handle (MKV, WebM, AVI, FLV, OGG/Opus, VP8/VP9 in some
containers, WMV…), we use our own pipeline: FFmpeg `libavformat` demux → decode (VideoToolbox hwaccel for H.264/HEVC/VP9/ProRes,
software for the rest, e.g. dav1d for AV1, since M1 has no AV1 hardware decode) → `CVPixelBuffer` →
`AVSampleBufferDisplayLayer` + `AVSampleBufferAudioRenderer`, synced by `AVSampleBufferRenderSynchronizer`.
Both pipelines sit behind one `MediaPlayer` protocol and one player UI. Details are in `docs/MEDIA.md`.
**Why not libmpv:** its render API is OpenGL-based on macOS, while our own pipeline stays Metal/CoreAnimation-native and
shares UI and controls with AVPlayer. Fast-path idea: for MKV holding H.264/HEVC + AAC, remux on the fly into fragmented MP4 and
hand it to AVPlayer.
**Licensing:** brew's FFmpeg is a GPL build. That's fine for personal use; if we ever distribute, switch to an LGPL build.

## ADR-008 — Keyboard: yazi defaults + arrows + ⌘ shortcuts, user-remappable
*2026-11-01 · Accepted*

Keybindings follow yazi's default keymap, plus arrow keys and standard macOS ⌘ shortcuts. Everything can be remapped
in `keymap.toml`. Multi-key sequences (`gg`, `,m`, `cc`) go through a small trie-based key engine with a which-key popup.
See `docs/KEYMAP.md`.

## ADR-009 — v1 scope
*2026-11-01 · Accepted*

In v1: core navigation, previews for all file types, image and video player, plugin loading, **file ops** (task queue),
**tabs + filter + search + jump**, **git status + bookmarks + frecency**.
Deferred (not in v1): bulk rename via $EDITOR, shell command execution (`;` / `:`), open-terminal-here.
The keys for those stay reserved in the keymap.

## ADR-010 — Config: TOML in `~/.config/filemaster/`, state in Application Support
*2026-11-01 · Accepted*

User-editable config goes in `~/.config/filemaster/{filemaster,keymap,theme}.toml` (yazi-like, dotfile-friendly). It's hot-reloaded on change.
Caches (thumbnails, listing snapshots) go in `~/Library/Caches/FileMaster/`. State (frecency DB, bookmarks, session/tabs, plugin
crash sentinel) goes in `~/Library/Application Support/FileMaster/`. The TOML parser should be a small pure-Swift dependency
(e.g. `TOMLDecoder`) or our own subset parser; pick one at M1.

## ADR-011 — Filesystem access: BSD syscalls, not FileManager, on the hot path
*2026-11-01 · Accepted*

Directory listing uses `getattrlistbulk(2)`, which returns names plus all needed attributes in bulk with one syscall per batch.
File watching uses FSEvents (per-window stream on the visible directories) with a `DispatchSource` vnode fallback. File reads
for previews use `mmap` with a size cap. `FileManager` and `URL.resourceValues` are allowed only on cold paths.
**Why:** `contentsOfDirectory` + `resourceValues` costs an order of magnitude more per entry.

## ADR-012 — Language: Swift for the app; Rust only for profiled hot spots
*2026-11-01 · Accepted*

The user allowed Rust anywhere. We still chose **Swift 6.4** for the whole app.
**Why:** the speed-critical work is syscalls (`getattrlistbulk`, mmap, FSEvents) and Apple frameworks (AppKit/CoreAnimation,
ImageIO, VideoToolbox, AVFoundation, PDFKit, QuickLook). Swift calls these directly, while Rust would need FFI glue on both
sides and gives no speedup for them. Plugins are native Swift bundles (ADR-006), so a Swift core keeps the SDK natural.
**Escape hatch:** if Instruments shows a CPU-bound hot spot that Swift handles poorly (candidates: recursive content search
like ripgrep's `grep-searcher` + `ignore` crates, a fuzzy matcher, or a big-file syntax tokenizer), we build it as a Rust
`staticlib` with a C ABI (`cbindgen` header + SwiftPM system-library module map), driven by `make`. Rust isn't installed
yet (`brew install rustup` when needed). Any such module needs its own ADR.

## ADR-013 — Space opens the built-in viewer; selection moves to Tab
*2026-11-01 · Accepted (user request)*

`Space` opens the app's own full viewer/player for the file under the cursor (not macOS Quick Look, and not
yazi's toggle-select). Toggle-select moves to `Tab`. Viewer behaviour, per the user: `0`–`9` seek to 0–90%
(YouTube-style), `f`/`F` toggles fullscreen, and the first `Esc` leaves fullscreen while the next one closes the viewer.
For now the viewer uses AVKit's `AVPlayerView` (floating native controls). M3 replaces it with our own HUD and the
FFmpeg fallback behind the `MediaPlayer` protocol.

## ADR-014 — Own syntax lexers; icon rendered from code
*2026-11-01 · Accepted*

Syntax highlighting uses small hand-written lexers (one generic configurable code lexer plus dedicated markup/CSS/
data-format lexers) instead of tree-sitter or a JS highlighter. **Why:** zero dependencies and ~3 ms per 256 KB, and
preview only needs approximate, fast coloring. tree-sitter can come later as a plugin for precise highlighting.
The app icon is drawn by `scripts/make-icon.swift` with CoreGraphics (squircle on Apple's 824/1024 grid, folder
with the 1:4:3 columns, accent cursor row, and a play glyph), so it stays editable and crisp at every size.
*Update 2026-12-06:* restyled flat and borderless (Claude-app look): one solid terracotta squircle with a single cream
folder glyph and a cut-out chevron; no stroke, shadow, gloss or gradient. The glyph stays our own, not Anthropic's mark.

## ADR-015 — Distribution: DMG, Developer ID + notarization, ad-hoc fallback
*2026-11-01 · Accepted*

`make dist` builds a signed, LZFSE-compressed DMG (app + /Applications link) outside the App Store, matching the
no-sandbox design (ADR-004). With a Developer ID identity and a notarytool profile it signs with a secure
timestamp, then notarizes and staples. Without them it falls back to ad-hoc signing, so packaging never blocks on
credentials. We chose DMG over zip/pkg: drag-to-install, signable and staplable, no installer scripts.
Details: docs/DISTRIBUTION.md.

## ADR-016 — Preview text font: bundled Fira Code, adjustable size
*2026-11-01 · Accepted*

At the user's request, text/hex previews use **Fira Code**, 13 pt by default (it was 11 pt SF Mono). The Regular and SemiBold
TTFs plus the OFL license ship in `Resources/Fonts`, which the bundle copies to `Contents/Resources/Fonts`. They are
registered with `ATSApplicationFontsPath`, so the app looks the same on Macs without the font installed (the OFL allows
bundling). If the font can't load, previews fall back to SF Mono. View → Bigger/Smaller/Actual Size (⌘+ ⌘− ⌘0) changes the size
(9–28 pt), which is saved in UserDefaults `fm.previewFontSize`. Code: `FMApp/PreviewHost/PreviewFont.swift`. Fira Code has
no italic, so comments are distinguished by color only.

## ADR-017 — Tabs are native window tabs
*2026-11-01 · Accepted*

Each tab is a `BrowserWindowController` window in an `NSWindowTabGroup` (`addTabbedWindow`). We don't use an in-view tab
model. This gives us the native tab bar, ⌃⇥, drag-out-to-window and per-tab state (one `BrowserViewController` each)
for free. yazi keys map onto the group: `1`–`9` select `tabbedWindows[i]`, `{`/`}` swap via `removeWindow` +
`insertWindow(at:)`. The yank register (`BrowserViewController.yanked`) is static, so it is shared across tabs and windows like yazi's.

## ADR-018 — Overlays: one prompt bar, one picker
*2026-11-01 · Accepted*

Text input (rename, create, find, filter, go to) uses a single `PromptView` above the status bar. Every list-to-choose-from
(open with, help, bookmarks, search results, z/Z, tasks, info) uses a single `PickerView`, a command palette with fuzzy
filtering (`Fuzzy`), off-main filtering above 3k items, and streaming `appendItems`. Search results are revealed with
cd + focus, not shown as a virtual directory (yazi's approach), which keeps `DirState` simple. Paste conflicts are
auto-renamed `name_1.ext` (yazi behavior) with `P` to overwrite, not a modal prompt. Trash needs no confirmation
(it is reversible, the Finder convention). Permanent delete always confirms.

## ADR-019 — Debug key-script driver for UI verification
*2026-11-01 · Accepted*

Agent sessions have no Accessibility permission, so they can't send keystrokes to the app. Debug builds read `FM_SCRIPT` and
synthesize NSEvents in-process (`ScriptDriver`, compiled out of release). Screenshots come from `screencapture -l`.

## ADR-020 — Viewer full screen is "fast" (non-native), not macOS full screen
*2026-11-01 · Accepted*

The user wanted full screen to be instant. macOS native full screen animates into a new Space (~0.7 s) and can't be
sped up. So the viewer's `f` reparents the ViewerView into a borderless, screen-sized window and hides the menu bar and Dock,
the same "non-native full screen" approach as IINA and mpv. Trade-offs: it gets no Space of its own (Mission Control doesn't
show it as a separate desktop) and it doesn't swipe between Spaces. The browser window keeps native full screen (green button).

## ADR-021 — Renamed to FileMaster
*2026-11-01 · Accepted*

The app is now **FileMaster** (bundle id `com.cem.filemaster`). The old name is obsolete everywhere: module prefix `OFM` → `FM`
(`FMCore`, `FMPreview`, `FMApp`, `FMPluginKit`), `fm-bench`, UserDefaults keys `fm.*`, config dir `~/.config/filemaster/`,
plugin extension `.fmplugin`, debug env `FM_SCRIPT`. Earlier ADRs were updated in place for the names only. The existing
settings were copied once to the new domain with a shell step (no migration code in the app).

## ADR-022 — Function bar shows the easy keys; `n` is New
*2026-12-05 · Accepted*

A Far-style command bar sits above the status line (`FunctionBarView`). Its keycaps show the single-key yazi binding
(`Space` View, `y` Copy, `d` Trash …) because those are easier to reach than F-keys on a Mac keyboard; F1–F10 stay bound
as aliases and appear in the tooltip. Important commands get a system-color tint. Deviation from yazi: `n` creates a
file/folder (Cem's choice; `a` still works), so "next find match" moved to `⌃N` (`N` is still previous).

## ADR-023 — Rendered Markdown preview (native, TextKit 1)
*2026-12-05 · Accepted*

`.md`/`.markdown`/`.mdx`… files preview rendered, not as highlighted source. Parsing is Foundation's
`AttributedString(markdown:)` (CommonMark + GFM tables/strikethrough); `FMPreview/Markdown/MarkdownRenderer` maps its
PresentationIntent blocks to fonts, paragraph styles, NSTextBlocks (code blocks, quotes, h1/h2 rules, `---`) and
NSTextTables. It runs in the preview task (off the main thread), so FMPreview now uses AppKit *types* (NSFont,
NSParagraphStyle), still no views. The pane shows it in a separate wrapping `NSTextView(usingTextLayoutManager: false)`
because NSTextBlock/NSTextTable need TextKit 1; code previews keep their TextKit 2 view. Body size is the preview font
size + 1, and ⌘+/⌘− re-render. Rejected: WKWebView (process spin-up, memory, slow first paint). Images show as alt text.

## ADR-024 — ⌘S is global search via Spotlight
*2026-12-05 · Superseded by ADR-025*

`⌘S` searches file names across the whole Mac with `mdfind -name` (the Spotlight index answers in milliseconds;
walking the disk can't). Trade-off: paths Spotlight doesn't index (excluded folders, most hidden/system paths) are not
found; `s` (recursive walk of the current folder) still covers those. Results are collected (cap 3000), ranked, then shown.
The toolbar's back/forward buttons were removed at the same time (H/L and ⌘[/⌘] remain).

## ADR-025 — ⌘S "Search Everywhere" uses our own in-memory file index (Rider-style)
*2026-12-05 · Accepted*

Spotlight (`mdfind`) only does substring matching, costs a process launch per keystroke and can't rank. ⌘S now
searches `FMCore/Search/FileIndex`: the home folder (minus ~/Library, `node_modules`/`.git`/build folders and hidden
folders other than `.config` `.ssh` `.claude` …), the cloud folders `~/Library/CloudStorage` (OneDrive, Google Drive,
Dropbox) and `~/Library/Mobile Documents` (iCloud Drive), /Applications and /System/Applications. Layout is struct-of-arrays
(name bytes blob, offsets, parent index, a 64-bit character mask, flags, depth), ~375k entries ≈ 15 MB.
- Build: breadth-first, each level's folders listed in parallel with getattrlistbulk: ~1.8 s for 375k entries. Cached to
  `~/Library/Caches/com.cem.filemaster/file-index.bin` (loaded at launch), rebuilt in the background at launch and when
  ⌘S opens if older than 10 min. No FSEvents yet: new files appear after the next rebuild.
- Match (`Matcher`): tiers exact > prefix (extension-only difference ≈ exact) > substring at a word start > substring >
  word/camel-hump initials (`fbv` → FunctionBarView, with bounded backtracking) > subsequence; shorter names, tighter
  matches and shallower paths win within a tier. `a/b/name`: earlier parts must match folder names in order
  (substring or humps, `fm/docs/ro`), computed by one DP pass over the BFS order.
- Speed: the char mask rejects most entries; the scan runs on all cores in 8k chunks; typing that extends the query only
  rescans the previous matches. Measured 0.1–5 ms per keystroke (release, M1 Pro), so there is no debounce.
- Results show matched characters highlighted (bold amber; underlined on the selected row).
Trade-off: files outside the indexed roots aren't found (use `s` in that folder).

## ADR-026 — Previews never block the main thread; custom O(visible) text views
*2026-12-05 · Accepted*

Hovering a 214 KB JSON took ~75 ms on the main thread (NSTextView laying out the whole document, plus a backing layer
the size of the document), and a large Markdown file ~250 ms (TextKit sizing the whole document).
- `ScrollingCanvas`: preview text views are the size of the pane and scroll by an offset, drawing only the visible rect
  (no NSScrollView document view, no giant layer). Overlay scroll indicator while scrolling.
- `CodeTextView` (text/code/hex): line starts indexed once, a cached CTLine per visible line (syntax colors applied per
  line via binary search over the tokens), width = longest line × monospaced advance; lines over 2,000 columns are cut.
  Show < 1 ms, first draw ~4 ms, scrolling < 1 ms (release, M1 Pro).
- `RichTextView` (Markdown): the TextKit 1 layout (`RichLayout`) is built on a detached utility task at the pane width;
  the main thread only draws visible glyphs (~1 ms). Re-laid out off-main on width/font changes (old layout stays up).
- Loading: `QuickPreview.load` runs on a detached **utility** task, cancelled with the request. While ↑/↓ is held
  (requests < 90 ms apart) the load waits until the cursor rests ~70 ms, so rows flying past start no I/O at all.
- Fira Code is pre-warmed on a background thread at launch (first CoreText use costs ~20 ms).
Rule: anything proportional to file size happens off the main thread; the main thread does O(visible) work only.

## ADR-027 — Own player HUD instead of AVPlayerView's controls
*2026-12-05 · Accepted*

AVPlayerView's floating controls react only to the mouse (keyboard focus stays with BrowserView, so they never
reappear on ←/→/Space), and their position can't be set. `Player/PlayerHUD` replaces them (`controlsStyle = .none`):
a dark HUD pill fixed bottom-center (mute + volume, −10 s / play-pause / +10 s, rate button cycling 1→1.25→1.5→2→0.5→0.75,
elapsed · scrubber · duration). Every player key and mouse movement shows it; it fades out 2.5 s after the last
interaction while playing and stays while paused or hovered. Its controls refuse first responder, so the keymap keeps working.

## ADR-028 — Viewer arrows scroll the document; office files open in Quick Look
*2026-12-05 · Accepted*

In the viewer (Space), arrow keys used to step to the next/previous file for anything that wasn't PDF or text. Now they
never switch files (`j`/`k`/`n`/`p` do): ↑/↓/PgUp/PgDn scroll and ←/→ scroll sideways on documents, and pan a zoomed
image. Composite documents (xlsx/docx/pptx, Pages/Numbers/Keynote, epub, OpenDocument) and RTF show in a live
`QLPreviewView` (real sheets/pages) instead of a static thumbnail. Quick Look's content has no scroll API (often a web
view), so keys deliver a synthesized pixel scroll-wheel event to the view under the preview's center.

## ADR-029 — HTML previews render in a shared WKWebView, JavaScript off
*2026-12-05 · Accepted*

`.html/.htm/.xhtml/.shtml` preview as rendered pages (pane and viewer) instead of highlighted source. One WKWebView per
preview pane, created on first use and reused; loading/layout run in WebKit's processes, so the main thread only swaps
views. `loadFileURL(_, allowingReadAccessTo: <the file's folder>)` so relative CSS/images work. Page JavaScript is
disabled (`allowsContentJavaScript = false`, non-persistent data store): a downloaded page can't run code or read
neighbouring files; most documents render fine without it. The app's own `evaluateJavaScript` still works and drives
key scrolling (`window.scrollBy`) in the viewer; ⌘+/⌘− set `pageZoom`. The view refuses first responder so the keymap
keeps working. Trade-off: JS-built pages (SPAs) show their static shell.

## ADR-030 — `h` opens Help
*2026-12-05 · Accepted*

Cem's choice: `h` = Help (shown on the function bar), `~`/`F1` stay as aliases. Deviation from yazi, where `h` is
"parent directory": that now lives on `←`, `⌫` and `⌘↑` only (`H` is still history back).

## ADR-031 — File index updates live from FSEvents
*2026-12-05 · Accepted*

ADR-025's index only refreshed on launch / when ⌘S opened after 10 min, so new files were invisible. Now an FSEvents
stream (file-level events) watches the index roots. Events are coalesced for 0.3 s on a serial utility queue; only
changed folders that the index already descends into (flag bit3) are re-listed (a path→index map is built lazily per
snapshot and extended incrementally). New names are appended (new folders walked with the same rules as the full
build), vanished ones get a "deleted" flag (bit2) that also propagates to their subtree; a new immutable snapshot is
published (one ~15 MB array copy, a few ms), and an open ⌘S picker re-runs its query. Folders changing during a full
rebuild are re-applied to its result before it is published, so nothing is lost. The full rebuild now runs at launch
and when ⌘S opens after 1 h, to repair anything FSEvents dropped. Cache format v2.

## ADR-032 — `c` copies; path copies move to `C`
*2026-12-05 · Accepted*

Cem's choice: `c` = copy (yank) like Copy/Cut/Paste on `c`/`x`/`p`; `y` is unbound (removed at Cem's request). The yazi copy-path
sequences moved from `c c`/`c d`/`c f`/`c n` to `C c`/`C d`/`C f`/`C n`. The bar shows `c Copy`, `x Cut`, `p Paste`.

