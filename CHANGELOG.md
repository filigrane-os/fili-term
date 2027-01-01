# Changelog

## 3.21.1

- Menus: one taller than the window scrolls, a submenu without room beside its menu takes its place with a row to go back,
  and the arrow keys skip separators and unavailable entries in submenus too (fili-ui kit v0.46.0).

## 3.21.0

- Themes may bring ornaments ([decor] of the theme file, see the noel theme): snow, a frame and figures around the window, in the sidebar, on dialogs and buttons. A window that is already open takes them, and gives them back, when the theme changes. Nothing changes under a theme without them (fili-ui kit v0.43.1).

## 3.20.0

- `shift_enter_csi_u = true` (top of `fili-term.toml`, off by default): Shift+Enter sends `CSI 13;2u`, so programs
  that read it (agents, editors) can tell it from Enter; plain Enter still sends a carriage return. Contributed by
  @johnhansarick in #48.
- fili-ui 0.42.1 (from 0.41.0); nothing in Aéroport changes on screen.

## 3.19.0

- Its pane in Réglages: `shell/settings/aeroport.toml`, installed in `/usr/share/filigrane/shell/settings/`, replaces
  the Aéroport section of the shell's own settings page.
- Rust rules: clippy pedantic in a new `make check` (what the CI runs), unsafe code only in the Qt bridges, the pty
  spawn and `src/sys.rs`, owned inotify descriptors, checked casts on protocol lengths, pids and log cursors, fewer copies.

## 3.18.1

- The pane tools, the block bar and the pane name are faded over the text, and opaque while the pointer is on them (fili-ui 0.41.0).

## 3.18.0

- Closing a window asks first when something runs in it or when it holds several shells. A single idle shell still closes at once.

## 3.17.1

- The dots of working agents beat in two steps instead of fading: a focused window with agents at work took about a whole core (117 % measured), now 3 %.

## 3.17.0

- A restored pane that ran Claude Code resumes its conversation when its old session is gone (reboot, logout, daemon restarted): `claude --resume ID` at the first prompt, with the model and permission options of the first launch. `resume_agents = false` turns it off.

## 3.16.0

- Shift+click stretches the selection from where it began to the click (in programs that read the mouse too); held, the drag goes on from there.
- The panes, their dividers, their tools and the preview of a pane being moved come from the kit (fili-ui 0.30.0: `FiliSplitView`, `FiliSplitDividers`, `FiliPaneTools`, `FiliPaneDrop`), shared with the other applications. Nothing changes on screen, but the grip's hover now matches the two buttons beside it.

## 3.15.0

- A "+" after the last tab opens a new one.
- Each pane shows Split Right and Split Down at its top right while the pointer is over it, for that pane (herdr panes too).
- Panes move with the mouse (the grip next to those buttons): onto a side of another pane (the half it will take is shown), onto its middle to swap the two, onto a tab or the "+" (a "New Tab" band when the row is hidden), or out of the window for a new window.
- A tab dragged onto a pane of the tab shown becomes a pane of it, on the side pointed at (fili-ui 0.29.0).
- A tab emptied by moving its pane away no longer takes the moved terminal with it (Move to Tab too).

## 3.14.0

- `fili-term ctl show-session ID` and `ctl show-pane PANE`: the tab or herdr pane comes on screen and its window takes the focus, for the agent panel of the bar. A session still running after its window was closed comes back in a new one.

## 3.13.0

- A Minimize button in the header (fili-ui 0.24.0): the window is put aside in the taskbar and comes back to its place (`fili-window`).

## v3.12.0

- A zoomed pane (Zoom Pane) shows a chip at its top right, "Zoomed" with the key to come back; a click shows all the panes again. Ctrl+Shift+Z also zooms a pane.
- Paste on One Line (Ctrl+Alt+Shift+V, the Edit menu, the pane menu): the clipboard's lines are trimmed and joined with a space, for a command copied from a program that wraps its own lines (an agent's output).
- Theme: fili-ui 0.22.0.

## v3.11.0

- herdr mode: the detach key (Ctrl+B Q) asks first, in the footer (the button, or the key again; Enter stays with the terminal). A detached window keeps a tab (a shell if it only had herdr's) and offers "Integrate Again".
- The log says when an integrated mode starts, and why it stops.
- A stopped mode no longer leaves its event thread and connection to herdr behind.
- Closing a window keeps the sessions that run an agent (Claude, Codex…) or a command: only idle shells are closed. The daemon holds the kept ones and a bare `fili-term` brings them back in their splits and workspaces. Closing a tab or a pane still ends its session.

## v3.10.2

- A window that needs you also tells the compositor: niri marks it urgent and its icon in the taskbar takes the accent.

## v3.10.1

- Theme: fili-ui 0.20.0 (the theme's colours by name, secondary and info roles).

## v3.10.0

- Named themes (`fili-theme use`, Settings > Appearance) now apply to Aéroport: the theme is read by the shared reader of the fili-ui kit.
- fili-ui kit v0.18.0.

## v3.9.0

- Sober mode, `--sober`: no header, footer, sidebar or command journal, only the terminal. For windows that only run one command (the news reports, updates) and are started by scripts: `fili-terminal --sober -e COMMAND`. `--header` / `--footer` given after it bring a part back; the footer still appears for an error or a notice.

## v3.8.1

- The window title follows the current tab (the name given to it, the title the program set, such as nvim's file, the command running, else the folder) instead of a fixed "Aéroport", so the taskbar and the switcher tell the windows apart.

## v3.8.0

- Block selection: hold Ctrl and drag to select the same columns of each line (a column of `ps` or `ls -l`). A Ctrl+click
  on an address still opens it (on release, unless the pointer dragged). Past the screen the daemon cuts the columns out
  of the history; a daemon started before this version returns the text in between until it is restarted. fili-ui kit
  v0.12.0.

## v3.7.0

- fili-ui kit v0.9.1 (night ink look): the history search has the look of the kit's search field (30 high, a magnifier, no frame until it has the focus, tinted while a search is applied); sidebar headings in tracked small capitals with the fold arrow on the right; the current item on the neutral selection wash; lighter dividers.

## v3.6.0 (2026-11-26)

- The Window button of the header is the kit's (`fili-ui` v0.7.1): a click maximizes the column (niri's Mod+F) or gives it back its
  width, and its picture shows which; resting the pointer on it for a second opens the window panel, a right click opens it at once.
- A clearer selection from the kit: the current tab, the selected sidebar row and selected text are a translucent wash of the accent
  instead of grey steps; the kit's dialogs have a × at the top right.

## v3.5.0 (2026-11-24)

- The interface controls (theme, buttons, menus, scroll, window and debug panels, About card, tab row) come from the shared `fili-ui` kit instead of local copies; the terminal colours stay computed here from the palette.
- The tab row is the kit's: a tab moves, closes and detaches the same way as in every Filigrane application, and shows the running command and the alerts as icons.
- Rename a tab: right click, "Rename Tab…" (also `ctl action rename-tab`).

## v3.4.0 (2026-11-22)

- The assistant is now named Lia: the header button and the menu entry say "Ask Lia", and the hidden brief is `shell/lia/<app_id>.md` (the older `rob/` is still read).
- A catalog of the commands of the window (`shell/ctl/<app_id>.json`, `fili-api show`) that follows the shared format; the assistant is driven by `fili-ai` as one client of the Filigrane contracts.

## v3.3.0 (2026-11-21)

- Everything Aeroport brings to the desktop now lives in this repository and is installed with it (`make install`): besides the launcher and icon, what the Filigrane shell reads, in `shell/`, instead of being kept in the distribution's repository: the fallback menu of the bar (`shell/appmenu/fili-term.json`) and the brief of Rob for this application (`shell/rob/fili-term.md`). The package puts it in `/usr/share/filigrane/shell/`, `fili-bar link-system` (run at login) links it into the menus; a menu or brief of your own with the same name wins.
- New `make install-data` (everything but the programs). `scripts/check-shell-menu.py` (run by `make test`, so by the CI) checks that the bar menu only uses actions of the window (the shortcuts are configurable, so they are not compared) and that the brief of Rob exists.

## v3.2.0 (2026-11-19)

- The window asks for attention: the header and footer take the accent colour when an agent waits for the user or finishes while another window is in front (`[window] attention`, `--no-attention`).
- Header: an Ask Rob button (left of the window button) shows Rob's small floating field for Aéroport (`fili-chat here`); the Ask Rob button of a command block still asks about that command.
- herdr tabs: the left button selects text even when the program takes the mouse.

## v3.1.0 (2026-11-18)

- Debug panel (View > Debug Logs, Ctrl+Shift+L, action `debug`, in the `[keys]` table like the others): the log of the
  window selectable above the footer, filter All / Warnings / Errors, Ask Rob, Copy, Clear, Open file.
- A log file for the window (`~/.local/state/filigrane/logs/fili-term.log`) and one for the daemon
  (`fili-term-daemon.log`), rotated at 1 MB.
- A real bug (panic, QML error, Ask Rob) becomes an incident through `fili-incident`; `[debug] incidents = "off"`
  in `fili-term.toml` turns it off.

## v3.0.0 (2026-11-15)

### V3, part A

- `fili-term [--app-id ID] [-T TITLE] [--hold] [--tab] [-e COMMAND…]`: the options scripts need from a terminal.
  `--app-id` opens the window in a process of its own with that Wayland app-id (compositor rules), `--hold` keeps
  the tab open once the command ended, `--tab` opens a tab in the window being used.
- Search in the history: Ctrl+Shift+F, Enter / Shift+Enter (or Ctrl+Shift+G / H, F3) for the next and previous
  match, Escape closes; smart case, every match lit, the current one stronger. Menu actions find, find-next,
  find-previous.
- Ctrl+click opens an address (http, https, ftp, file, www.) with xdg-open; Ctrl+hover underlines it.
- The selection follows the history: it stays on its text while scrolling, dragging past an edge scrolls, and a
  selection reaching into the history is copied by the daemon.
- A notification when a command that ran 10 s or more ends while its terminal is not the one being watched
  (`notify_after` in fili-term.toml, 0 turns it off).
- Files dropped on the terminal (from Casier) type their quoted paths at the prompt; menu action show-in-files.
- Keyboard shortcuts you can choose and edit: `keymap = "default" | "mac" | "tmux" | "none"` (also `fili-term keymap NAME`,
  Settings > Aéroport) and a `[keys]` section of fili-term.toml, action by action (`new-tab = "Ctrl+Shift+T | Meta+T"`,
  chords like "Ctrl+B, C", empty = none); open windows follow the file at once. New actions: tab-1 to tab-9 (Alt+1…9),
  Ctrl+Shift+Left/Right for the previous and next tab, scroll-top and scroll-bottom keys.
- Hover strip of a block: Edit Output (opens it in $VISUAL / $EDITOR in a new tab) and Show in Casier (the block's folder).
- Header and footer follow `fili-theme header|footer` live; search field in the header like Casier, with a clear
  button and previous / next buttons; history scroll bar; dashed line between blocks; `line_spacing` (default 0);
  tabs show the running command with a spinner, and a check or cross for a result not yet seen.
- The footer shows the latest fili-tx transaction for two minutes, with Undo (Redo once undone).

### V3, part B

- Integrated modes, only when the user calls the program. First one: herdr (`fili-term mode herdr`, or Integrate in the
  footer when `herdr` runs in a tab; `[modes] herdr = "ask" | "auto" | "off"`, Shell > Integrate Program). herdr's tabs
  become tabs of the window, each attached to a pane (`herdr terminal attach`), without herdr's own interface; its
  workspaces, agents (with their status) and the panes of the tab shown fill the sidebar; new and closed tabs, workspaces
  and agents go through its socket API; a notification when an agent waits for you or finished while you look
  elsewhere. Use herdr's Interface (footer, sidebar, Shell > Integrate Program) closes those tabs and opens herdr's own
  client in a tab, herdr goes on.
- `herdr` typed in a tab is integrated at once by default (`[modes] herdr = "auto"`); the footer says so with Use herdr's
  Interface and Always Use herdr's Interface (back to "ask").
- A remote herdr (`herdr --remote TARGET`) is integrated too: its two sockets are forwarded by SSH to this machine, the
  link comes back when it drops.
- The daemon tells the window the process in the foreground of each terminal (from /proc, once a second).
- herdr's right-click menus: on a tab (rename, new, close), a workspace (rename, new worktree, open worktree, delete a
  worktree checkout, close the group, close), a pane or an agent (rename, clear the name, swap with the focused pane,
  split right or down, close); names typed in place, closes confirmed in the footer, herdr's errors shown there. Linked
  worktrees under their repository; agents grouped by workspace or by priority (the choice on the Agents heading).
- herdr's key bindings in herdr's tabs (prefix Ctrl+B and the `[keys]` of herdr's config): tabs, workspaces,
  worktrees, agents, panes (the directions go through the panes of the tab in turn), sidebar, detach (stops the
  integration), settings, reload. A question in the footer answers to Enter and Escape.
- View > Show Sidebar (Ctrl+Shift+B).
- Fix: a session hung up by its window (closed tab) left its terminal state in the daemon.

- Panes: every tab is a tree of splits, each pane a terminal with its own session. Split Right (Ctrl+Shift+D),
  Split Down (Ctrl+Shift+E), Close Pane (Ctrl+Shift+W; Close Tab moves to Ctrl+Alt+Shift+W), Zoom Pane
  (Ctrl+Shift+Return), move between panes with Ctrl+Alt+arrows, move a divider with Ctrl+Alt+Shift+arrows or by
  dragging it (double click: even again). The panes without the keyboard are dimmed. A new pane starts in the
  folder of the active one. mac preset: Cmd+D, Cmd+Shift+D, Cmd+W, Cmd+Option+arrows; tmux preset: prefix %, ",
  x, z, arrows.
- Right click in a terminal opens a menu (Copy, Paste, Split Right / Down, Swap Pane, Zoom Pane, Close Pane; the
  entries of herdr's pane menu in a herdr tab). When the program takes the mouse, Shift+right click opens it.
  The Menu key or Shift+F10 opens it from the keyboard (action context-menu).
  In a herdr tab, right click works as in herdr's client: the pane menu always, even when the program takes the
  mouse; herdr's `[ui] right_click_passthrough_modifier` (e.g. "ctrl+alt") sends it to the program instead.
- Close Workspace (herdr) closes at once, without a confirmation.
- More of herdr's keys in its tabs: swap_pane_* (swap with the neighbour), resize_mode (prefix+r: arrows or h j k l,
  Esc or Enter to finish, said in the footer), edit_scrollback (prefix+e: herdr opens the history in the editor, in a
  pane), clear_pane, help (prefix+?: herdr's bindings by family, each runnable from the menu), and the custom commands
  of herdr's config (`[[keys.command]]`): type shell in the background, pane in a temporary herdr pane, popup in a
  terminal over the tab (width and height in cells or %), each with HERDR_SOCKET_PATH, HERDR_PANE_ID and
  HERDR_WORKSPACE_ID.
- herdr panes keep their history: the pane's recent output is brought into Aéroport's history when it attaches
  (herdr's terminal attach sends only the screen, on the alternate screen; the daemon now keeps such a client on the
  main screen, protocol option NEW_PRIMARY_SCREEN).
- The name of a herdr pane (given in herdr, or its agent's) shows at its top right when the tab has several panes.
- Move Pane To (pane menu): another tab, a new tab, and in herdr a new workspace; a herdr pane moved keeps its
  terminal (no new attachment, history kept). Tabs can be dragged along the row to reorder them (herdr's in herdr).
- herdr's tabs and workspaces follow herdr's order (its `number` is the order of creation, not the place).
- The pane clicked keeps the keyboard until herdr has followed (no more bounce back to the previous one).
- Each pane has its own scroll bar, block hover strip and drop target; search follows the active pane.

- herdr tabs show all their panes, laid out as herdr has them (splits and ratios from its layout), each pane attached
  to its own terminal: split, close, swap, zoom, move between panes and resize act on herdr's real panes, a dragged
  divider sets herdr's ratio, the pane clicked becomes herdr's focused pane. herdr's keys prefix+h/j/k/l, Tab, v, -,
  x, z and resize_pane_* follow. The "Panes" section of the sidebar is gone.

### V3, part C

- Panes of every tab (not only herdr's): Rename Pane… and Clear Pane Name in the pane menu (action rename-pane, no
  default key), the name shown at the pane's top right when the tab has several panes. Resize Pane (action
  resize-mode, Ctrl+Alt+R, tmux prefix+r): arrows or H J K L move the dividers until Esc or Enter, as herdr's resize
  mode. Open History in the Editor (action edit-scrollback, Ctrl+Alt+Shift+E, tmux prefix+e): the whole history and
  screen of the pane go to a private file (`$XDG_RUNTIME_DIR/fili-term/scrollback-<session>.txt`), opened with
  $VISUAL / $EDITOR (else nvim) in a pane below, zoomed, closed when the editor quits; in a herdr tab, herdr's own
  edit_scrollback.
- Agents in every pane: the agent in the foreground (claude, codex, opencode…, also under node, bun or python;
  `[agents] programs`) and its state, working, waiting for you, done or idle, read from what it shows as herdr does
  (the title it sets, the bottom of the screen, a bell, output that keeps coming; src/gui/agents.rs). Spinner, bell or
  check on the tab, a dot on the pane's name chip (the agent's name when the pane has none), a notification when it
  waits or finished out of sight (a click shows the pane). Next Agent (action next-agent, Ctrl+Alt+A, tmux prefix+a).
  `fili-term report working|blocked|done|idle [--agent NAME]` for agents' hooks (Claude Code's in the README), through
  the ctl sockets: no change to the daemon.
- Workspaces of the window: native tabs are grouped by project (the git root of the first pane's folder, else the
  folder). The tab row shows the tabs of the workspace shown; a new tab joins it; a tab whose folder leaves its
  project stays where it is (Move to Workspace in the tab menu). The sidebar, shown when the window has two workspaces
  or an agent runs (View > Show Sidebar still hides it), lists the Workspaces (tab count, the worst agent state) and
  the Agents (grouped by workspace or by priority); a click shows one, + asks for a folder (the project's workspace if
  it exists), right click renames or closes a workspace (a running command is confirmed). Next / Previous Workspace
  (Ctrl+Alt+PgDown / PgUp, tmux prefix+) and prefix+( ), New Workspace… (menu).
- The layout comes back: the windows (workspaces, tabs, splits and ratios, pane names, the tab shown) are written to
  `~/.local/state/filigrane/term/windows.json` (0600) whenever they change. A bare `fili-term` with no window open
  brings them back: panes attach to the sessions the daemon still has, else they are fresh shells in the saved
  folders. A window closed on purpose is forgotten; those lost with the process (logout, crash) stay. herdr tabs are
  not saved (herdr restores itself), only that its mode was on; windows that run a command (scripts) and windows with
  their own app-id are not saved. `restore = "always" | "never"` (top of fili-term.toml), `fili-term --new` skips it once.
- Custom commands: `[[commands]]` tables in fili-term.toml with `key` (alternatives separated by |), `name`, `type`
  (`popup` a terminal over the pane until the command ends, `pane` split below and closed when it ends, `tab` a new
  tab, `shell` in the background), `command` (run by sh) and, for a popup, `width` / `height` (a percentage or a count
  of cells). The command sees `FILI_TERM_SESSION` and `FILI_TERM_CWD` (the active pane's). Keys work at once, a
  Commands submenu in the pane menu and the picker Ctrl+Alt+P (action commands, tmux prefix+:) list them,
  `fili-term ctl command NAME` runs one by name (scripts, launchers).
- Tabs in git worktrees: New Tab in Worktree… (pane menu, tab menu, action new-worktree, `fili-term ctl worktree BRANCH`)
  asks for a branch and adds a worktree beside the repository, `<repo>-<branch>` (the branch when it exists, else a
  new one from the current head), then opens a tab there, in the same workspace (a linked worktree belongs to its
  repository's project). The workspace menu lists the project's worktrees to open one in a tab, adds one, and removes
  a linked one (Remove Worktree…, confirmed in the footer; git refuses one with changes and its own message is
  shown). git runs as a program in the background, never through a shell.
- Type in Every Pane (action broadcast, Ctrl+Alt+I, tmux prefix+S; pane menu, checked while on): what is typed or
  pasted in a pane of the tab also goes to all the others, so one command runs on several machines at once. The panes
  have a coloured border and the footer says "Typing in every pane of the tab" with Stop. A paste is wrapped by each
  receiving pane's own paste mode. Per tab, off by default, not for herdr's tabs.
- herdr on another machine from anywhere: `fili-term mode herdr --remote SSH_TARGET [--session NAME]` opens its tabs in
  the window through the SSH link (an SSH target that starts with - or holds a space is refused). The sidebar gets a
  Machines section (this computer first, then the machines of `herdr machine list --json` and the `[[machines]]`
  tables of fili-term.toml: label, ssh, session) when there is something to choose from, a click moves the mode there
  (it stops, its tabs go, it starts on the other machine; the window stays), the picker Machines… (action machines)
  lists them too, and `fili-term ctl machine NAME|local` does it from a script. Tested against a user sshd and a
  private herdr server; `herdr machine list --json` has only been read leniently (list, or object holding a list;
  ssh / target / ssh_target / destination / host, label / name, session), never against a real saved machine.

### V3, part C (continued)

- The command journal (View > Show Command Journal, Ctrl+Alt+J, action toggle-journal; `journal = true` in
  fili-term.toml): a margin at the left of each pane, about a fifth of its width, that lists the command blocks on
  screen next to their output: the command, then a check or a cross with the exit code and the duration (Running while
  it runs), lined up with the block, the command of a block that began above the view kept at the top. The grid keeps
  the rest of the width, so programs lay themselves out as usual; a program on the alternate screen (nvim, htop) has
  the whole width, as has a pane narrower than 560 pixels or a pane of herdr. Off by default; the choice made from
  the menu is kept. Each entry starts with the time the command was launched (the date for an older day); the daemon
  records it (`started_at` in `fili-term blocks` too), so it shows for commands run after the daemon restarted.
- Header buttons for the new features, left of the search field: Show Sidebar, Show Command Journal, Split Right and
  Down, Resize Pane, Type in Every Pane, Commands, Next Agent Waiting, New Workspace, New Tab in a Worktree, Machines,
  History in the Editor, then New Tab. As many as the window has room for are shown (the title keeps 120 pixels), the
  least needed first into a More (…) menu that lists the others. A small label with the key appears under a button
  after the pointer rests on it (also on the buttons out of use), drawn by the window, without Qt Quick Controls.
  Each is also a key and an entry of the bar menu.
- Fix: Close Pane (menu or key) closed the whole window: the session just hung up reported its end after its pane was
  taken out of the tab, and that closed the tab. A pane no longer in its tab is ignored.

## v2.0.0 (2026-11-12)

- Command blocks: shell integration loaded by the daemon (zsh, bash), OSC 133 marks kept in the grid; hairline,
  failure bar, exit code and duration per command; hover strip with Copy output, Copy command, Run again, Ask Rob.
- Ctrl+Shift+Up/Down jumps between commands, Ctrl+Shift+O copies the last output; menu actions previous-command,
  next-command, copy-last-output, copy-last-command, ask-rob.
- `fili-term blocks`, `fili-term output [BLOCK]`, `fili-term send TEXT` for the assistant; context file for Rob.
- Current folder of the shell (OSC 7) in the title and the footer.
- Colour queries (OSC 10/11/4) answered with the theme's palette.

## v1.0.0 (2026-11-12)

- Display name Aéroport (About card: "Also known as fili-term").
- Window anatomy of Filigrane: header with title, new tab, Window panel (niri actions) and Close; tab row from two
  tabs; footer with the folder and the size of the grid, or the place in the history.
- Menu of the fili-bar through `fili-term ctl [--pid PID] action NAME` (fallback appmenu/fili-term.json in Filigrane).
- Settings and theme in `~/.config/filigrane/fili-term.toml` (font size, padding, window buttons; theme keys and the
  terminal `palette`), live light/dark mode and accent of fili-theme.
- Copy on select: a selection goes to the primary selection and to the clipboard.
- French translation, desktop entry, icon (a prompt and an airport), Makefile, package.env (xbps package of Filigrane).

## V0 (spike)

- Session daemon (alacritty_terminal) and a Qt Quick window painting the damaged lines, all in Rust.
