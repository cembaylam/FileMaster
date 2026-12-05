# Changelog

## 0.2.0 — 2026-12-05

- **Search Everywhere (⌘S):** Rider-style global file search over an in-memory index of your home folder, cloud
  drives (OneDrive, Google Drive, iCloud) and Applications. Ranked fuzzy/camel-hump matching (`fbv` →
  FunctionBarView, `fm/docs/ro` folder filters), highlighted matches, 1–5 ms per keystroke, live updates via FSEvents
- **Command bar** above the status line: colored key chips for the main commands (click or press), F-key aliases
- **Rendered previews:** Markdown (headings, lists, code blocks, tables) and HTML (page JavaScript off);
  PowerShell syntax highlighting
- **Speed:** previews never block the main thread; custom O(visible) text view (large files hover in <5 ms);
  loads are low-priority and skipped while ↑/↓ is held
- **Player:** own bottom-center playback controls that reappear on any key or mouse move
- **Viewer:** arrow keys scroll documents / pan zoomed images instead of switching files; office/iWork/epub files
  open as scrollable Quick Look documents
- Keys: `n` New (next find match → ⌃N), `h` Help (parent folder stays on ← ⌫ ⌘↑), `f` Filter on the bar
- Bigger status bar and prompt (Fira Code), toolbar back/forward removed, new flat app icon

## 0.1.0 — 2026-11-02

First public release.

- Three-column yazi-style browser built on `getattrlistbulk` and FSEvents, with resizable, live-redrawing panes
- Previews: syntax highlighting (~35 languages, Fira Code), images, video/audio posters, QuickLook, hex fallback
- Built-in viewer/player: video seek/percent keys, instant borderless full screen, PDF and image zoom
- File operations in the background: yank/cut/paste, trash, permanent delete, create, rename, symlink, open with
- Find, filter, recursive name search, ripgrep content search, frecent jump, bookmarks
- Native window tabs, git status markers, `keymap.toml` overrides, which-key popup, Settings window
- Ad-hoc signed DMG (`make dist`)
