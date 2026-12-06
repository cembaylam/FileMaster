# Keymap

These defaults mirror yazi's keymap (ADR-008). Arrow keys and standard ⌘ shortcuts work too. Everything can be overridden in
`~/.config/filemaster/keymap.toml`. Multi-key sequences show a which-key popup after 300 ms.

## Navigation

| Keys | Action |
|---|---|
| `k` `↑` / `j` `↓` | cursor up / down |
| `←` (`⌫`, `⌘↑`) | go to parent (`h` is Help, ADR-030) |
| `l` `→` | enter dir (files: nothing; use `Space` to preview, `Enter`/`o` to open) |
| `gg` / `G` | top / bottom |
| `⌃u` / `⌃d` | half page up / down |
| `⌃b` `PgUp` / `⌃f` `PgDn` | page up / down |
| `H` / `L` (`⌘[` / `⌘]`) | history back / forward |
| `K` / `J` | scroll preview up / down |
| `gh` `gc` `gd` `g␣` | go home / config / Downloads / prompt for path (`⌘L` / `⌘⇧G` too) |
| `⌘↑` / `⌘↓` | parent / open (Finder style) |
| `⌘+` / `⌘−` / `⌘0` | zoom in / out / reset. Viewer open: PDF or image zoom; otherwise preview text size (`⌘=` and `⌘*` also zoom in) |
| `⌃←` / `⌃→` | move the left column divider (macOS uses these for Spaces by default; turn that off in System Settings → Keyboard → Shortcuts → Mission Control) |
| `⌥←` / `⌥→` | move the right column divider |

## Selection

| Keys | Action |
|---|---|
| `space` | open the built-in viewer/player (ADR-013) |
| `Tab` `⌃Space` | toggle select, then move down (macOS uses `⌃Space` to switch input sources when you have more than one; turn that off in System Settings → Keyboard → Shortcuts → Input Sources) |
| `v` / `V` | visual select / visual unselect mode (`v` again exits and keeps the selection) |
| `⌃a` (`⌘A`) | select all |
| `⌃r` | invert selection |
| `Esc` | exit visual mode and clear the selection, then clear filter / find; closes overlays |

## File operations

| Keys | Action |
|---|---|
| `o` `Enter` | open with the default app (dirs: enter) |
| `O` | open with… (interactive list of apps and plugin openers) |
| `c` (`⌘C`) | copy (yank); path copies moved to `C c` `C d` `C f` `C n` (ADR-032) |
| `x` (`⌘X`) | yank (cut) |
| `p` (`⌘V`) | paste |
| `P` | paste, overwriting |
| `Y` / `X` | cancel yank |
| `d` (`⌘⌫`) | move to Trash |
| `D` (`⌘⌥⌫`) | delete permanently (confirm) |
| `n` / `a` (`⌘⇧N`) | create file; name ending in `/` creates a directory |
| `r` (`F2`) | rename (cursor before the extension) |
| `-` | symlink the yanked files here |
| `.` (`⌘⇧.`) | toggle hidden files |
| `Cc` `Cd` `Cf` `Cn` | copy path / dir path / filename / name without ext |
| `w` | task list (background file operations) |
| `⌘I` | info (size of folders computed in the background; Return copies a value) |
| `;` `:` | *(reserved: shell, deferred per ADR-009)* |

## Find / search / jump

| Keys | Action |
|---|---|
| `/` `?` | find next / previous (incremental) |
| `⌃N` / `N` | next / previous match (`n` is New, see ADR-022) |
| `f` | filter the current dir (live) |
| `s` (`⌘F`) | recursive name search (parallel walker, fd-like) |
| `S` | content search (ripgrep if present, else built-in) |
| `z` | frecent jump (zoxide-like) |
| `Z` | fuzzy find in the subtree |
| `b<char>` | set bookmark |
| `'<char>` | jump to bookmark (`''` = list) |

## Sort & linemode

`,m` mtime · `,b` birth time · `,e` extension · `,a` alphabetical · `,n` natural · `,s` size. Uppercase reverses (`,M`).
`,d` toggles dirs first.
Linemode: `ms` size · `mp` permissions · `mb` btime · `mm` mtime · `mo` owner · `mn` none.

## Tabs

| Keys | Action |
|---|---|
| `t` (`⌘T`) | new tab at cwd |
| `1`…`9` (`⌘1`…`⌘9`) | switch to tab |
| `[` / `]` (`⌃⇥` / `⌃⇧⇥`) | previous / next tab |
| `{` / `}` | swap tab left / right |
| `⌃c` (`⌘W`) | close tab |

## App

`h` / `~` / `F1` help (searchable keymap) · `q` quit (confirms if tasks are running) · `⌘,` settings · `⌘I` info panel.

## keymap.toml format

```toml
# prepend/append extend the defaults; [[keymap]] replaces them entirely (like yazi)
[[manager.prepend_keymap]]
on   = ["g", "p"]
run  = "cd ~/Projects"
desc = "Go to Projects"

[[manager.prepend_keymap]]
on   = "<C-p>"
run  = "plugin com.example.hello.greet"

# contexts: manager, preview, player, input, overlay
[[player.prepend_keymap]]
on  = "<S-Right>"
run = "seek 60"
```
Key syntax: `<C-x>` ctrl, `<S-x>` shift, `<A-x>` option, `<D-x>` command, `<Space>`, `<Enter>`, `<Esc>`, `<Up>`…

## Function bar (F-keys)

A Far-style command bar sits above the status line (View ▸ Show Function Bar toggles it; hidden while the viewer is open).
Each cell is clickable. The keycaps show the easy yazi key; the F-keys are bound as aliases (shown in the tooltip):

| Key | Command | yazi key |
|---|---|---|
| `F1` | Help | `h` |
| `F2` | Rename | `r` |
| `F3` | View (built-in viewer) | `Space` |
| `F4` | Open with… | `O` |
| `F5` | Copy (yank) | `c` |
| `F6` | Cut | `x` |
| `F7` | New file/folder | `n` |
| `F8` | Move to Trash | `d` |
| `F9` | Paste | `p` |
| `F10` | Search names (current folder) | `s` |
| – | Filter | `f` |
| – | Global Search (⌘S) | `⌘S` |

On a laptop keyboard, press `fn` with the F-key (or enable "Use F1, F2, etc. keys as standard function keys").

## Global search

`⌘S` (Edit ▸ Search Everywhere…, command `search global`): Rider-style file search over an in-memory index of your
home folder, cloud drives (OneDrive/Google Drive/iCloud) and Applications (ADR-025). Narrows as you type (1–5 ms per key), ranks exact > prefix > substring >
camel humps (`fbv` → FunctionBarView) > fuzzy, and highlights the matched characters. `folder/name` filters by folders
(`fm/docs/ro`). Return reveals the item in its folder.
