# Neovim setup

Appearance uses a catalog colorscheme (Gruvbox Dark by default) with transparent backgrounds throughout the editor, file tree, menus, and chat chrome. Visual selection, search matches, the selected completion item, and the statusline keep a fill so they stay visible. Chat `:terminal` cells stay transparent like the editor. Named ANSI 1–6 and 8–14 follow the theme’s chrome. ANSI 0/7/15 stay stock so Cursor’s prompt bar keeps its spaces. Colors live in `lua/modules/appearance/init.lua`; the 20 supported schemes and their chrome tokens live in `lua/modules/themes/`. File icons and the Color theme shortcut are in the Settings sidebar (`lua/modules/settings/init.lua`). A single bottom bar (`lua/modules/statusline/init.lua`) spans the tree, editor, and chat. The mode pill follows the active theme and closes with one right-pointing ``, the same point as an active editor tab. Git branch and hunk counts, the focused file (or Files / Git / chat session name with its brand glyph) with a modified marker, focused-agent usage (`Codex Usage`, `Cursor Usage`, `Claude Usage`, `OpenCode Usage`, or `Antigravity Usage` scraped from that chat’s terminal), and recording or debug flags follow, separated by spaces. The right side lists search matches, then per-source diagnostics (`TS`, `ESLint`, and other LSP or linter names with `E:` / `W:` / `I:` / `H:` counts), attached language servers, filetype, and non-default encoding or indent. One left-pointing ``, the same point as an active agent tab, opens a cursor block that sits flush on the right edge: the active-tab accent and ink, `line:col`, and TOP/BOT/percent. Encoding, line endings, and indent only appear when they are not the defaults (`utf-8`, Unix, two spaces). The Files tree and Git sidebar show a Devicon for each extension so you can tell `.ts` from `.rs` at a glance. Devicons keep their type colors; names stay the default foreground unless git marks them (yellow modified, green added or untracked, red deleted). Folders use nvim-tree folder glyphs, not file Devicons. Expand markers are `>` and `v`. The first tree line is the project folder name (not the full path or `..`). `make install` installs Symbols Nerd Font and bakes those glyphs into a Regular face named **Monocraft Nerd Font** (Warp has no fallback list). Those icons occupy one terminal cell; the font patch also draws pixelated, one-cell Powerline points and chevrons plus custom one-cell pixel brand glyphs (`U+E100`–`U+E104`) for Codex, Cursor Agent, Claude, OpenCode, and Antigravity into both Monocraft Nerd Font and Symbols Nerd Font. If Warp’s font is Monocraft, that setting becomes Monocraft Nerd Font.

Run `nvim .` in a project. Interactive startup opens the file tree at 20% width. If this project has a saved session, editor tabs (including unsaved buffers) and AI chats resume by UUID; otherwise it starts one Codex and one Cursor Agent session. `nvim --clean` skips restore and save, so you get a blank editor plus two fresh chats without clobbering the last session. The chat pane also uses 28% width; keyboard focus stays in the editor. This works with `nvim`, `nvim .`, and `nvim file`. Headless maintenance does not launch chats.

Press `i` to edit, `Esc` for normal mode, and Ctrl+Q to quit (unsaved tabs are snapshotted and restored next time). Swap files are disabled; recovery is the project session, not `.swp`. The leader key is **Space**; press leader shortcuts as a sequence in normal mode (for example Space, then `g`, then `s`).

Also see [plugins and first-party modules](PLUGINS.md) and the [E2E test plan](E2E-TESTPLAN.md).

## Keybindings

Ctrl shortcuts in the first table work in **normal, insert, and terminal** modes unless noted. Ctrl+W replaces Vim’s window-command prefix; use Ctrl+h/j/k/l to move between windows and Space w s / Space w v to split.

### Global

| Keys | Action |
| --- | --- |
| Ctrl+S | Save (asks for a path if the buffer is unnamed) |
| Ctrl+Q / `:SessionQuit` | Quit and persist this project's editor tabs and chats |
| Ctrl+T | New editor tab, or floating AI chat picker when focused on chat |
| Ctrl+W | Close the focused editor or chat tab (refuses unsaved files) |
| Ctrl+] / `:AgentSelect` | Open the floating AI chat picker (Codex, Cursor Agent, Claude, OpenCode, Antigravity) |
| Ctrl+B / Space e | Toggle the file tree |
| Ctrl+Shift+[ / `:SidebarHideLeft` | Hide or show the left sidebar |
| Ctrl+Shift+] / `:SidebarHideRight` | Hide or show the right sidebar (keeps chat sessions running) |
| Click − on a sidebar winbar | Hide both sidebars |
| Ctrl+G | Open the Git source-control sidebar |
| Ctrl+, / `:SetupSettings` | Open the Settings sidebar |
| `:SetupThemes` | Open the Themes sidebar |
| Ctrl+P / Command+P / Space f f | Find project files (hidden files included; build dirs excluded); opens a new mid-editor tab, or focuses the existing tab for that file |
| Ctrl+F / Space f g | Search text in the project; results open as a mid-editor tab |
| Space f b | Switch open buffers |
| Space w | Save (`:write`) |
| Option + mouse wheel / trackpad | Scroll the mid editor or left sidebar sideways |
| Trackpad swipe in a terminal | Scroll sideways via the macOS `nvim-setup-hscroll` helper |
| Ctrl+h / j / k / l | Focus the window in that direction |
| Space w s / Space w v | Split below / split right |
| Esc Esc (terminal) | Leave terminal input (`Ctrl+\ Ctrl+N` also works) |
| Click a pane | Focus editor, tree, or chat; clicking a running chat starts typing |
| Right-click / Shift+F10 / `:ContextMenu` | Open actions for the clicked or focused tree item, Git item, editor, or tab |
| Space a s / `:AddSelectionToChat` | Add the current line or visual selection to the active chat |
| Ctrl+/ | Toggle comment on the current line (also works in insert and visual modes) |
| Cmd+V / `:PasteToChat` | Paste a clipboard image or file path into the active chat |

The context menu uses the item under the pointer, even when another item was selected. File and folder menus offer open/create, add file to chat, path, rename, delete, and refresh actions as applicable. Git file menus offer Check Diff, open, add file to chat, stage or unstage, copy path, and revert where applicable; section and commit-log menus offer their existing actions. Right-click in the editor keeps every default popup entry (Open in web browser, Inspect, Go to definition, Show Diagnostics, Cut/Copy/Paste, Delete, Select All) and appends Add file to chat and Add selection to chat last. The Shift+F10 / `:ContextMenu` keyboard menu shows the same defaults-first order with the two chat actions appended. Editor tabs offer focus, add file to chat, copy path, close, and close other tabs; chat tabs offer focus and close; Sidebar tab labels offer open and refresh. Enter or click runs a menu action; Esc or clicking elsewhere dismisses it. Delete and revert keep their confirmation prompts, and modified editor tabs still refuse to close without saving.

### Chat

| Keys | Action |
| --- | --- |
| Space a c / `:Codex` | Toggle the Codex pane |
| Space a u / `:CursorAgent` | Toggle the Cursor Agent pane |
| Space a l / `:Claude` | Toggle the Claude pane |
| Space a o / `:OpenCode` | Toggle the OpenCode pane |
| Space a a / `:Antigravity` | Toggle the Antigravity pane |
| Space a s / `:AddSelectionToChat` | Add the current line or visual selection (`@path:12-34`) to the active chat |
| `:AddFileToChat` | Add the current editor file to the active chat |
| `:AgentFullscreen` | Expand the active chat pane to full width or minimize it back |
| Enter (normal mode in a chat) | Refocus terminal input in that chat |
| Esc (in a chat) | Send Escape to that CLI (stop generation). Stays in terminal mode. |
| Ctrl+O (in a chat) | Disabled in normal/visual mode in the agents sidebar (and chat picker) so jumplist back cannot replace a chat pane with another buffer; terminal mode still forwards `Ctrl+O` to the CLI |
| Ctrl+\ Ctrl+N | Leave terminal input without sending Esc to the CLI |

### Settings (Ctrl+,)

The Settings tab sits next to Files and Git. Your preferences persist in `stdpath('state')/nvim-setup/settings.json` (or `$E2E_DIR/settings.json` in tests). The shipped values remain the defaults. Appearance (color theme, icons, transparency, line numbers), panels (`Sidebar width (%)` and `Agent pane width (%)`, also updated when you resize a sidebar manually), editing (indent width, scroll margin, clipboard), search case, and session restore can be changed here. Enter or click a row to toggle or cycle its value; the Color theme row opens the Themes sidebar. `x` restores the selected setting’s default (Gruvbox Dark for the theme). **[Reload config]** re-reads saved preferences without quitting. Session restore changes take effect on the next launch. `q` returns to Files.

| Keys | Action |
| --- | --- |
| Enter / click | Toggle the row under the cursor |
| `r` | Reload saved settings |
| `x` | Reset the selected setting to its shipped default |
| `q` | Return to Files |
| Click the Settings icon | Open Settings, or focus it if it is already showing |

### Extensions and command palette

Click the Extensions icon or run `:SetupExtensions` to browse Mason packages in a marketplace-style sidebar. The search field stays at the top: press `/` or Enter on it, type a name, category, or description, then press Enter. Each result shows its name, description, category, and install status; Enter or click a card to install or uninstall. Below the results are installed packages and the existing actions to search GitHub repositories, add a GitHub `owner/repository`, open Mason's full manager, refresh the Mason registry, install a Tree-sitter parser, and reload Neovim. User plugin choices are stored in `stdpath('state')/nvim-setup/extensions.json`, apart from the shipped Lazy plugin list and lockfile. A new plugin is installed and loaded when Neovim starts again; **[Reload Neovim]** saves the project session, then restarts without Neovim's built-in window restore so this setup restores the panes once. If saving fails, reload is cancelled. `q` returns to Files.

### Themes

The Themes tab sits between Settings and Extensions. It lists the 20 dark schemes this setup supports (Gruvbox Dark first, then Cursor Dark, Cursor Dark Midnight, VS Code Dark+, and other familiar names). Type `/` or Enter on the search field to filter by name (`cursor`, `tokyo`, `github`). Enter or click a row to apply it immediately; tabs, the statusline, and the agent TTY palette switch to that scheme’s chrome. The choice is stored as `theme` in `settings.json`. Cursor and VS Code names are Neovim ports, not official packages. `q` returns to Files.

`:CommandPalette` opens searchable quick actions for file search, save, format, opening images, starting a new AI chat, diagnostics, Git, Settings, Themes, Extensions, and common appearance settings. Space p is its terminal-safe shortcut; Ctrl+Shift+P is also mapped where the terminal forwards it.

### Git source control (Ctrl+G)

The Git view matches a typical source-control panel: commit message, **[Commit]**, **[Check Diff]**, **[Push]**, **Staged Changes**, **Changes**, and a **COMMITS** log pane at the bottom (30% of the window height) showing recent `git log --graph --oneline` history. **[Push]** and `P` run `git push origin <branch>` and add `-u` when the branch has no upstream yet. Clicking the Git icon (or focusing the Git sidebar from another pane) reloads status and history. Every action has a key. Red is deleted, yellow is modified, green is added or untracked. Each changed file shows a Devicon for its type or extension; the icon keeps its type color and the filename follows git status.
Refreshing Git keeps the current file list visible and clickable until the new status is ready.

Visual selection is disabled in the Git file list and commit log, including mouse drag selection. The commit-message editor still supports visual selection.

| Keys | Action |
| --- | --- |
| `i` / Tab | Edit the commit message / cycle message, file list, and commit log |
| `C` / Ctrl+Enter | Commit staged changes (empty message is rejected; nothing staged asks to stage all) |
| `P` | Push the current branch to `origin` (sets upstream on first push) |
| Enter | Open a file or commit in the mid editor, toggle a section, or run the button under the cursor |
| `s` / `u` / `x` | Stage / unstage / revert the file (`x` asks first) |
| `S` / `U` / `X` | Stage all / unstage all / revert all |
| `r` / `q` | Refresh / return to Files |
| `d` / **[Check Diff]** | Open the selected file's Git diff in the existing editor pane; the button uses the first changed file when none is selected |
| **[Close Diff]** | Close the diff tab and restore the previous editor tab |
| Click the Git icon | Open Git, or refresh if it is already showing |
| Click `+` / `−` / `x` | Stage / unstage / revert that file |
| Click **[Commit]** / **[Push]** / **[Stage All]** / **[Unstage All]** / **[Revert All]** | Same as the matching key |

While a diff is open, clicking a staged or unstaged file in the sidebar updates that editor tab. Staged diffs compare the index with HEAD; unstaged diffs compare saved working files with the index. Untracked and deleted files can be previewed. Unsaved editor changes are not part of Git's diff, so the preview asks you to save first. The diff never creates another split or replaces the chat pane. Space g s still opens Fugitive for the full Git status UI in the mid editor. Files and commits from the Git sidebar also reuse that pane; they do not create extra splits. `:q` on the last editor window keeps the pane and leaves a tab (a blank one if none remain).

| Keys | Action |
| --- | --- |
| Space g s | Git status in the mid editor |
| Space g b | Git blame in the mid editor |
| Space g l | Git history in the mid editor (oneline log) |
| Space g d | Git diff split of the mid editor |
| Space g p | Preview hunk (gitsigns) |
| Space h s | Stage hunk (gitsigns) |

### Language (when a server is attached)

| Keys | Action |
| --- | --- |
| gd / gr / K | Definition / references / documentation |
| Space r n / Space c a | Rename / code action |
| Space d s | Document symbols |
| Ctrl+k (insert) | Signature help |
| Space f | Format the current file (not on save) |
| Space x x / Space x d | Project diagnostics (Trouble) / line diagnostic float |
| Ctrl+Space | Trigger completion |
| Tab / Shift+Tab | Next / previous completion (or indent / snippet jump) |
| Enter | Confirm the selected completion (does not auto-select) |
| Ctrl+E | Dismiss completion |

### Debug

| Keys | Action |
| --- | --- |
| F5 | Continue / start |
| F10 / F11 / F12 | Step over / into / out (Mac may need Fn) |
| Space d b | Toggle breakpoint |
| Space d u | Toggle debugger UI |
| Space d q | Stop debugging |
| `:DebugLoadLaunch` | Load `.vscode/launch.json` |

### Commands

| Command | Action |
| --- | --- |
| `:GitChanges` | Open Git source control |
| `:SetupSettings` | Open the Settings sidebar |
| `:SetupThemes` | Open the Themes sidebar |
| `:SetupExtensions` | Open the Extensions sidebar |
| `:CommandPalette` | Search quick actions |
| `:ImageOpen` | Open the current image in the system viewer |
| `:PasteToChat` | Paste a clipboard image or file path into the active chat |
| `:AddSelectionToChat` / `:AddFileToChat` | Add the editor selection or current file to the active chat |
| `:SidebarFilesToggle` | Toggle the file tree |
| `:PaneSave` / `:PaneNewTab` / `:ProjectCloseTab` | Save / new tab / close tab |
| `:FindProjectFiles` / `:FindProjectText` | Find files / search project text (same as Ctrl+P / Ctrl+F) |
| `:SessionQuit` | Save session and quit |
| `:Codex` / `:CursorAgent` / `:Claude` / `:OpenCode` / `:Antigravity` / `:AgentSelect` / `:AgentFullscreen` | Chat pane |
| `:qa` | Neovim's usual quit prompt (does not snapshot like Ctrl+Q) |

Closing a chat tab stops that CLI. When the CLI process exits (for example Ctrl+C in Cursor Agent), that chat tab closes too: another session is shown if any remain, otherwise the pane closes. If an `(exited)` leftover remains, click it or press Ctrl+W / × to close it. Closing the last editor tab, or `:q` in the last editor window, leaves a blank editor tab so the mid pane stays. Ctrl+Q writes the project session and quits even with unsaved buffers.

## Language support

TypeScript/JavaScript/React/Node/Bun use vtsls; Vue uses vtsls plus vue_ls; Svelte uses its own server. Rust, Go, Solidity, TOML, JSON, YAML, HTML, CSS, Tailwind, ESLint and Lua servers are installed through Mason. Servers start for relevant files/projects. Completion, hover, definition, references, rename, diagnostics and code actions depend on what each server supports. Rust code switched off by `#[cfg]` (for example `not(target_os = "macos")` on a Mac) keeps its normal colors with no underline; a muted `┊` beside the line numbers marks each inactive line, and Space x d on it shows why.

Install project dependencies normally. React needs `@types/react` (and usually `@types/react-dom`); Node needs `@types/node`; Bun needs `@types/bun`. Keep a project tsconfig.json. Framework projects should retain their generated TypeScript configs and local framework dependencies. Vue defaults target Vue 3. ESLint and Tailwind require their project configuration/dependencies. Rust uses rust-analyzer and Clippy, Go uses gopls, Solidity uses Nomic Foundation's server and project compiler configuration.

Formatting is explicit (Space f). Prettierd handles web files (JS/TS/Vue/Svelte/HTML/CSS/JSON/YAML/Markdown); Svelte projects need `prettier` and `prettier-plugin-svelte` configured locally. Lua uses StyLua (Prettier’s Lua plugin is unmaintained). Shell uses shfmt, TOML Taplo, Rust rustfmt, Go gofmt; other files fall back to server formatting where available. Check `:ConformInfo` for formatter details. The repo pre-commit hook runs Prettier (with `prettier-plugin-packagejson`, `prettier-plugin-sh`, and Tailwind class sorting) plus StyLua on staged Lua.

Tab in insert mode opens completion after text, cycles and inserts suggestions when the menu is open, jumps through snippet fields, and indents on blank space. Enter confirms the selected suggestion; Ctrl+E dismisses the menu. Vimscript and Zsh use their dedicated Tree-sitter parsers, with built-in syntax as a fallback.

## Images

Opening a `.png`, `.jpg`, `.jpeg`, `.gif`, `.webp`, `.svg`, `.bmp`, `.tif`, `.tiff`, `.ico`, or `.avif` file does not load it in the editor. The system viewer opens it instead (`open` on macOS, `xdg-open` on Linux). The mid-editor tab stays on the previous file. `:ImageOpen` does the same for the current buffer if it is an image.

Pasting a clipboard image (no path) saves a PNG under Neovim’s cache and adds it to the active chat. Pasting or dropping a file path, including an image, focuses the active chat and inserts an `@path` reference. Dragging any file onto Neovim does the same. Cmd+V and `:PasteToChat` use that path when the clipboard holds an image or a file.

## Chat panes

Each sidebar view leaves a blank line below its tab; the tab provides the panel title. The sidebar header is icon tabs: file (Files), git branch (Git), settings (Settings), palette (Themes), and a plug (Extensions). The active tab uses the current theme’s accent fill, matching ink, and one solid ``. Inactive tabs have no fill and use a dim hollow ``. Git loads changes in the background, so you can switch back to Files while it loads.

Click pane contents to focus the editor, tree, or chat; clicking a running chat enables terminal input. Long lines stay on one row (`wrap` off, `sidescroll` 1, `sidescrolloff` 0). The mid editor hides end-of-buffer `~` markers and keeps the configured scroll margin (`scrolloff`) as blank padding below the file, so scrolling to the end leaves the last line visible with a few empty lines beneath it. Option (or Ctrl) plus the mouse wheel scrolls the mid editor or left sidebar sideways. On macOS, `make install` installs a user LaunchAgent that reads sideways trackpad motion in Warp, Terminal.app, and iTerm and RPCs Neovim (allow Accessibility for `nvim-setup-hscroll`). Use `make hscroll` to install it separately. Use `NVIM_SETUP_HSCROLL=0 make install` to install without it; a standard install stops an existing LaunchAgent, while preview leaves it alone. Option or Ctrl plus the mouse wheel still works. After editing the Swift source, run `bash scripts/hscroll.sh build` before reinstalling. Kitty, Ghostty, and WezTerm keep their native side-wheel events. Chat panes keep wrap off so Cursor Agent’s input box can layout on one cell grid. Agent CLIs get an xterm-256 color TTY (`TERM_PROGRAM=xterm`, no Warp vars) pinned dark (`TERM_THEME=dark`, `COLORFGBG=15;0`) so Cursor’s prompt does not collapse spaces. The pane drops line numbers, the sign column, and end-of-buffer `~`. `Terminal` has no fill. ANSI 1–6 and 8–14 are chrome RGB; 0/7/15 stay stock so the input bar can draw spaces. The editor and chat panes each have their own clickable tabs above their contents. Click a label to switch, **×** on that tab to close it, or **+** to add. File tabs show the same colored Devicon as the Files tree; chat tabs show each AI agent's custom one-cell brand glyph (brand color on inactive transparent tabs, dark ink on the active accent fill; hidden when File icons are off in Settings). Only the active tab has a yellow fill with black text and icon, plus one matching solid Powerline point. Inactive tabs stay transparent and use hollow points. Each tab has padding around its icon and text. The active tab has solid yellow points at its shared edges; separators between inactive tabs stay hollow. Pane gutters use a thin, muted `│` with no background fill. Files and editor tabs stay on the left with `` after the active tab and `` after the others. Agent tabs sit on the right, with `+` first, `×` to the left of each agent label, and reversed `` / ``. **‹ / ›** navigate when tabs overflow. Ctrl+T adds a tab in the focused pane; Ctrl+W closes the current file or chat. File tabs show listed editor buffers and preserve unsaved edits when switching. The Files / Git / Settings / Themes / Extensions sidebar icons use that divider too.

Chat **+**, Ctrl+T (in chat), and Ctrl+] (`:AgentSelect`) open a floating AI chat picker for starting a new independent Codex, Cursor Agent, Claude, OpenCode, or Antigravity session. Each row shows the agent's custom pixel glyph, brand color, quick-pick number (`1`–`5`), open-session count, and install status (`●` installed or `○` not on PATH); the right side previews a seven-line ASCII brand emblem, description, binary name, and shortcut. Navigate with `j`/`k`, arrows, or `Tab`/`Shift+Tab`, press `/` to filter live by name or provider, press `1`–`5`, `Enter`, or click a row to open a tab, `<BS>` to clear the filter, and `Esc` or `q` to close. Multiple sessions of any CLI can run at once. Switching chat tabs preserves running sessions; closing a chat tab stops that session. If the CLI itself exits, the tab closes the same way. Space a c / a u / a l / a o / a a toggle the Codex, Cursor Agent, Claude, OpenCode, and Antigravity panes. By default, the file tree uses 20% of the editor width and the chat pane uses 28% (configurable in Settings or by resizing the pane; `:AgentFullscreen` expands or minimizes the chat pane). Chats run the actual interactive CLIs in the directory where you opened them. They use existing CLI authentication and permissions; no prompts or approval bypasses are injected. Use `codex login`, `agent login`, `claude`, `opencode`, or `agy` outside Neovim if login expires. Space a s adds the current line or visual selection as `@relative/path:12-34`. Add file to chat from a Files, Git, or editor-tab menu inserts `@relative/path`. Dropped files and pasted images use the same chat insert. Sessions are stored per working directory under Neovim state (`nvim-setup-sessions`). Resume is `codex resume <uuid>`, `agent --resume=<uuid>`, `claude --resume <uuid>`, `opencode --session <id>`, and `agy --conversation <id>`. Pending Codex, Claude, and Antigravity IDs are captured using baselines when the project session is saved. Reopen Neovim in a different project for a separate context, or start `nvim --clean` for a blank window in the current project.

## Debugging

F5 offers Node launch/attach and Chrome attach for web files, Delve for Go, and CodeLLDB for Rust. Build Rust first with `cargo build`, then choose the executable under target/debug. Node attach requires a process started with `node --inspect`; Chrome attach requires Chrome launched separately with `--remote-debugging-port=9222` and a separate user data directory. TypeScript Node launch needs compiled JS/source maps or a project-specific runtime setup. Bun's inspector differs from Node's: the Node debug profile is for Node; use Bun's inspector separately. Browser source maps and dev-server URLs/paths are project-specific. Solidity debugging is not configured.

For custom debug commands use a project `.vscode/launch.json`, then `:DebugLoadLaunch`. Use supported nvim-dap adapter types (`pwa-node`, `pwa-chrome`, `go`, `codelldb`).

## Command+P on macOS

Both `<D-p>` (Command+P) and Ctrl+P are mapped in Neovim. The terminal must forward Command+P. [Warp's current custom keybindings](https://github.com/warpdotdev/warp/issues/14300) expose built-in actions, with no supported send-text mapping; use Ctrl+P or Space f f in Warp. In a terminal with send-text keybindings, map Command+P to byte `0x10` (Ctrl+P). Icon-font install may set Warp’s `font_name` from Monocraft to Monocraft Nerd Font and installs a face with that family name (Nerd Font glyphs baked in at one cell). Other Warp settings are left alone. Restart Warp after that so the new face loads.

## Maintenance

1. Update Neovim/search tools: `brew update && brew upgrade neovim ripgrep fd fzf tree-sitter-cli bun`.
2. In Neovim run `:Lazy sync` to update plugins, then `:TSUpdate` to update syntax parsers. Restart Neovim.
3. Run `:Mason` and press `U` to update installed language servers/debuggers/formatters. `:MasonLog` explains failed installs.
4. Diagnose issues with `:checkhealth`, `:LspInfo`, `:ConformInfo`, `:messages`, and `:DapShowLog`.

Configuration: `~/.config/nvim/init.lua`, with language/agent/debug/key settings in `lua/modules/`. `lazy-lock.json` records plugin revisions; back up this whole directory before updates. To restore plugin versions from a saved lockfile, restore it and run `:Lazy restore`. Mason tool versions are maintained separately.

To reinstall configured tools: `make tools` from the setup repository.

See [validation history](VALIDATION-HISTORY.md) for installation checks and their scope.

### Project home and breadcrumbs

An empty startup and closing the final file tab show Home. Explicit new tabs remain editable blank buffers. Home displays the colored Futurama spaceship behind the Neovim banner. Use `j`/`k` or arrows and Enter, click a menu row, or press `f` (find file), `r` (recent files), `w` (find word), `n` (new file), `t` (themes), or `s` (settings). Global shortcuts `Space f r` and `Space t h` open recent files and themes. Named editor files show a path breadcrumb below the tab bar, relative to the working directory where possible. The breadcrumb starts one space from the editor’s left edge, uses a yellow fill with dark text and icons, separates folders with `` and the filename with `>`, and ends in a solid `` point. Path breadcrumbs are capped at up to 80% of the current available window width; when a path exceeds that limit, the middle of the path is cut and replaced with `...`. On the opposite side of the breadcrumb row sits a grayscaled button (` ± ` on editable files to toggle a read-only Git diff for that file, and `  ` while viewing the diff to switch back to the regular editable file). Home, chats, and sidebars omit it.
