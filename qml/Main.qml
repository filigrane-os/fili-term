// A window of Aéroport: header (title, new tab, window buttons), tab row from two tabs, the terminals, footer (where
// the shell is, size of the grid or place in the history). App.qml creates one per request, all in one process.
import QtQuick
import QtQuick.Window
import Fili.Term
import Fili.UI

Window {
    id: win
    // The kit reads the theme through the application's object. Evaluated first: the tokens must be right from the first binding
    readonly property bool kitReady: { FiliHost.backend = Aeroport; return true; }
    // Colours of the terminal: "text background selection cursor c0 … c15" for TerminalView.colors
    readonly property string terminalColors: [FiliTheme.m.text, FiliTheme.m.background, FiliTheme.m.surface_active, FiliTheme.accentColor.toString()].concat(FiliTheme.m.palette).join(" ")

    property int attachId: 0
    property string cwd: ""
    property var command: []
    // --hold: a tab whose command ended stays open (its last screen is still there) until it is closed
    property bool hold: false
    property string initialTitle: ""
    // Tabs of the window (Tab.qml: a tree of panes), the one shown, and its pane with the keyboard
    property var tabs: []
    property int current: -1
    readonly property var tab: current >= 0 && current < tabs.length ? tabs[current] : null
    readonly property var view: tab ? tab.active : null

    // Workspaces: native tabs are grouped by project (the git root of the first pane's folder, else the folder). The
    // workspace shown is the one of the current tab; a new tab joins it, a tab whose folder leaves its project stays.
    property string workspace: ""
    // Names given to workspaces (Rename Workspace…), by id, for the life of the window
    property var workspaceNames: ({})
    // The tab shown last in each workspace
    property var lastInWorkspace: ({})
    // Tabs of the row: those of the workspace shown, and herdr's (they have none)
    function shownInRow(t) {
        return t.modeTab !== "" || t.workspace === workspace;
    }
    readonly property var rowTabs: tabs.filter(t => shownInRow(t))
    // Workspaces in the order of their first tab: {id, tabs}
    readonly property var nativeWorkspaces: {
        const out = [];
        for (const t of tabs) {
            if (t.modeTab !== "")
                continue;
            let w = out.find(x => x.id === t.workspace);
            if (!w) {
                w = { id: t.workspace, tabs: [] };
                out.push(w);
            }
            w.tabs.push(t);
        }
        return out;
    }
    function workspaceLabel(id) {
        if (workspaceNames[id])
            return workspaceNames[id];
        const parts = Aeroport.shortPath(id).split("/").filter(x => x !== "");
        return parts.length ? parts[parts.length - 1] : "/";
    }

    // Settings of fili-term.toml, read when the window opens
    readonly property var settings: JSON.parse(Aeroport.settingsJson())
    property int fontSize: settings.font_size
    // Close and window-actions buttons at the right of the header (bar menu: Window > Show Window Buttons); the choice
    // made from the menu is kept in the state file and wins over the setting
    property bool windowButtons: {
        const kept = Aeroport.uiGet("window_buttons");
        return kept === "" ? settings.window_buttons : kept !== "0";
    }
    // Header and footer follow Settings > Appearance (fili-theme header|footer on|off) live. A hidden footer still
    // appears while it has something to say (the latest file transaction); nothing is reachable only from the header
    property bool showHeader: Aeroport.windowPart("header")
    property bool showFooter: Aeroport.windowPart("footer")
    // The window waits for the user (attentionText says why): header and footer take the accent colour when the setting is
    // on (Settings > Appearance, `fili-theme attention`). Raised by attend() (an agent that asks or finished while the
    // window is not the active one), lowered by a click on the bands, by an action or when the window is activated.
    property bool attentionOn: Aeroport.windowPart("attention")
    property string attentionText: ""
    readonly property bool attending: attentionOn && attentionText !== ""
    // Text on the accent: dark or white, whichever reads better
    readonly property color onAccent: (0.299 * FiliTheme.accentColor.r + 0.587 * FiliTheme.accentColor.g + 0.114 * FiliTheme.accentColor.b) > 0.55 ? "#14181f" : "#ffffff"
    // Controls of the header while it is in the accent colour: a tint of the text colour instead of the usual surfaces
    readonly property color tintSurface: FiliTheme.alpha(onAccent, 0.12)
    readonly property color tintHover: FiliTheme.alpha(onAccent, 0.2)
    readonly property color tintBorder: FiliTheme.alpha(onAccent, 0.3)
    function attend(text) {
        attentionText = text || Aeroport.tr("Needs your attention");
        // Tell the compositor too (xdg-activation): niri marks the window urgent, and so does the taskbar
        if (attentionOn && !active) win.alert(0);
    }
    // The state each agent had at the last tick: a change to "blocked" or "done" is what asks for the user
    property var agentSeen: ({})
    readonly property bool headerShown: showHeader
    readonly property bool footerShown: showFooter || txNotice.wanted || modeOffer.wanted || modeNote.flash || detachedNote.wanted || asking !== null || error !== "" || resizing || broadcasting || attending
    Connections {
        target: Aeroport
        function onWindowChanged() {
            win.attentionOn = Aeroport.windowPart("attention");
            win.showHeader = Aeroport.windowPart("header");
            win.showFooter = Aeroport.windowPart("footer");
        }
    }
    function toggleWindowButtons() {
        windowButtons = !windowButtons;
        Aeroport.uiSet("window_buttons", windowButtons ? "1" : "0");
    }

    width: 860
    height: 560
    minimumWidth: 360
    minimumHeight: 200
    visible: true
    color: FiliTheme.background
    // Window title (taskbar, switcher), from the current tab: the name given to the tab, the title the program set (nvim's
    // file), the command running, else the folder; "Aéroport" only without a tab
    title: {
        const running = tab && view && tab.name === "" && tab.modeTab === "" && !view.title ? (view.blocksRevision, view.runningCommand()) : "";
        const label = running !== "" ? running : tab ? tabTitle(tab) : "";
        return label !== "" ? label : initialTitle !== "" ? initialTitle : "Aéroport";
    }

    function tabTitle(t) {
        const v = t ? t.active : null;
        return !v ? "" : t.modeTab !== "" ? t.modeLabel : t.name !== "" ? t.name : v.title ? v.title : win.initialTitle !== "" ? win.initialTitle : Aeroport.shortPath(v.cwd);
    }
    function newTab(props) {
        const t = tabComponent.createObject(stack, Object.assign({ visible: false }, props || {}));
        return t;
    }
    function addTab(attach, dir, argv, inWorkspace) {
        const t = newTab({ workspace: inWorkspace || win.workspace || Aeroport.projectRoot(dir || win.cwd) });
        t.start({ sessionId: attach, cwd: dir, command: argv || [] });
        tabs = tabs.concat([t]);
        select(tabs.length - 1);
    }
    function select(i) {
        if (i < 0 || i >= tabs.length)
            return;
        current = i;
        // A tab of herdr: herdr's focus follows (its sidebar, the agents' place)
        const t = tabs[i];
        if (t.modeTab === "") {
            workspace = t.workspace;
            lastInWorkspace[t.workspace] = t;
        }
        if (t.modeTab !== "" && modeState && !modeState.tabs.some(x => x.id === t.modeTab && x.active))
            modeClient.act(JSON.stringify({ op: "tab", id: t.modeTab }));
        for (let k = 0; k < tabs.length; ++k) {
            tabs[k].visible = k === i;
            tabs[k].setShown(k === i);
        }
        tabs[i].unseen = false;
        tabs[i].focusActive();
    }
    function step(delta) {
        // Through the tabs of the row (the workspace shown)
        const row = rowTabs;
        if (row.length > 1)
            select(tabs.indexOf(row[(row.indexOf(tab) + delta + row.length) % row.length]));
    }
    function zoom(delta) {
        fontSize = delta === 0 ? settings.font_size : Math.max(6, Math.min(48, fontSize + delta));
    }
    function closeTab(t, hangUp) {
        const i = tabs.indexOf(t);
        if (i < 0)
            return;
        // Closing a tab of herdr closes it in herdr; the tab goes away with the next state
        if (hangUp && t.modeTab !== "" && !syncing && modeState) {
            modeClient.act(JSON.stringify({ op: "close-tab", id: t.modeTab }));
            return;
        }
        if (hangUp)
            t.closeAll();
        const ws = t.workspace;
        tabs = tabs.filter(x => x !== t);
        t.destroy();
        if (tabs.length === 0) {
            win.close();
            return;
        }
        // The neighbour of the same workspace comes first (after it, before it), else the tab now at that place
        let next = tabs.findIndex((x, k) => k >= i && x.modeTab === t.modeTab && x.workspace === ws);
        for (let k = Math.min(i, tabs.length) - 1; next < 0 && k >= 0; --k)
            if (tabs[k].modeTab === t.modeTab && tabs[k].workspace === ws)
                next = k;
        select(next >= 0 ? next : Math.min(i, tabs.length - 1));
    }
    // Close one pane (the tab with its last pane); a pane of herdr closes in herdr
    function closePane(v, hangUp) {
        const t = v ? v.paneTab : null;
        // A pane already taken out of its tab (its session ended after Close Pane hung it up, a moment before it is
        // destroyed) must not close the tab, or the window, in its turn
        if (!t || (t.modeTab === "" && t.leaves.indexOf(v) < 0))
            return;
        // A pane of herdr closes in herdr; the next state takes it away
        if (hangUp && t.modeTab !== "" && v.modePane !== "" && modeState) {
            modeAct({ op: "close", section: "panes", id: v.modePane });
            return;
        }
        if (t.leaves.length <= 1) {
            closeTab(t, hangUp);
            return;
        }
        if (hangUp)
            v.closeSession();
        t.remove(v);
        if (t === tab)
            t.focusActive();
    }
    // The pane of herdr shown in a tab of herdr (null outside)
    function herdrPane(t) {
        const info = t && t.modeTab !== "" && modeState ? modeState.tabs.find(x => x.id === t.modeTab) : null;
        const id = t && t.active ? t.active.modePane : "";
        return info ? info.panes.find(p => p.id === id) || null : null;
    }
    // herdr's pane of a terminal ({id, label, named, status…}), null outside herdr's tabs
    function herdrPaneOf(v) {
        const t = v ? v.paneTab : null;
        const info = t && t.modeTab !== "" && modeState ? modeState.tabs.find(x => x.id === t.modeTab) : null;
        return info ? info.panes.find(p => p.id === v.modePane) || null : null;
    }
    // A pane took the keyboard in a tab of herdr: herdr's focus follows (its agents, its keys act there)
    function paneFocused(v) {
        const t = v ? v.paneTab : null;
        if (!t || t.modeTab === "" || syncing || v.modePane === "" || !modeState)
            return;
        const info = modeState.tabs.find(x => x.id === t.modeTab);
        if (info && info.pane !== v.modePane)
            modeAct({ op: "focus-pane", id: v.modePane });
    }
    // Exchange the active pane with its neighbour in a direction (in herdr for a tab of herdr)
    function swapPane(dir) {
        const t = tab;
        const o = t && t.active ? t.neighbour(t.active, dir) : null;
        if (!o)
            return;
        if (t.modeTab !== "")
            modeAct({ op: "swap", id: t.active.modePane, with: o.modePane });
        else
            t.swap(dir);
    }
    // Pane actions of the menu and the keys: herdr does them in its tabs, the tab itself elsewhere
    function paneAction(name) {
        const t = tab, v = view;
        if (!t || !v)
            return;
        const herdr = t.modeTab !== "" && v.modePane !== "" && modeState !== null;
        if (name === "zoom") {
            if (herdr) modeAct({ op: "zoom", id: v.modePane }); else t.toggleZoom();
        } else if (name.startsWith("focus-")) {
            // Moving out of a zoomed pane shows them all again, as in herdr
            if (herdr && t.zoomed) modeAct({ op: "zoom", id: v.modePane });
            t.focusTowards(name.slice(6));
        } else if (name.startsWith("resize-")) {
            if (herdr) modeAct({ op: "resize", id: v.modePane, direction: name.slice(7) }); else t.resize(name.slice(7), 3 * win.fontSize);
        }
    }
    // A divider let go (or reset by a double click): herdr keeps the new ratio of its tab
    function dividerMoved(d) {
        const t = tab;
        if (t && t.modeTab !== "" && d && d.node.path !== undefined)
            modeAct({ op: "ratio", id: t.modeTab, path: d.node.path, ratio: d.node.ratio });
    }
    // Split the pane with the keyboard: a shell in the same folder, right of it or below; in a tab of herdr, herdr splits
    function split(dir) {
        const t = tab, v = view;
        if (!t || !v)
            return;
        if (t.modeTab !== "") {
            const p = herdrPane(t);
            if (p)
                modeAct({ op: "split", id: p.id, direction: dir });
            return;
        }
        t.split(dir, { cwd: v.cwd, command: [] });
    }
    // Git worktrees: a tab in a new worktree of the repository (a branch in its own folder beside it), in the same
    // workspace; the worktrees of a project in the workspace menu, to open or remove one. git runs in the background
    // (a checkout takes a while) and answers with worktreeDone.
    property var worktreeJobs: ({})
    Connections {
        target: Aeroport
        function onWorktreeDone(token, op, json) { win.worktreeFinished(token, op, JSON.parse(json)) }
    }
    function worktreeJob(job) {
        const token = Math.random().toString(36).slice(2);
        worktreeJobs[token] = job;
        return token;
    }
    function worktreeAdd(dir, branch, ws) {
        Aeroport.addWorktree(dir, branch, worktreeJob({ workspace: ws }));
    }
    function worktreeFinished(token, op, r) {
        const job = worktreeJobs[token];
        if (!job)
            return;
        delete worktreeJobs[token];
        if (!r.ok)
            showError(r.error);
        else if (op === "add")
            addTab(0, r.path, [], job.workspace);
    }
    // Ask for the branch, then add the worktree of the repository holding `dir`
    function worktreeNew(x, y, dir, ws) {
        if (!Aeroport.isRepo(dir)) {
            showError(Aeroport.tr("Not in a git repository"));
            return;
        }
        namePrompt.open(x, y, 260, Aeroport.tr("Branch of the new worktree"), "", branch => {
            if (branch.trim() !== "")
                worktreeAdd(dir, branch.trim(), ws);
        });
    }
    // `fili-term ctl worktree BRANCH`: no question asked
    function runWorktree(branch) {
        const v = view, t = tab;
        if (!v || !t || t.modeTab !== "")
            return;
        if (Aeroport.isRepo(v.cwd))
            worktreeAdd(v.cwd, branch, t.workspace);
        else
            showError(Aeroport.tr("Not in a git repository"));
    }
    // The command journal (action toggle-journal, `journal = true` in fili-term.toml): a margin at the left of each pane
    // with the command of each block, its result and its duration, lined up with the block
    property bool journalOn: {
        const kept = Aeroport.uiGet("journal");
        return kept === "" ? settings.journal : kept !== "0";
    }
    function toggleJournal() {
        journalOn = !journalOn;
        Aeroport.uiSet("journal", journalOn ? "1" : "0");
    }
    // Typing in every pane of the tab (action broadcast): the footer says so with Stop, the panes have a coloured border
    readonly property bool broadcasting: tab !== null && tab.broadcast
    function toggleBroadcast(on) {
        const t = tab;
        if (!t || t.modeTab !== "")
            return;
        t.broadcast = on === undefined ? !t.broadcast : on;
        refocus();
    }
    // What was typed in a pane goes to the others of its tab
    function broadcastTyped(v, text, paste) {
        const t = v ? v.paneTab : null;
        if (!t || !t.broadcast)
            return;
        for (const o of t.leaves)
            if (o !== v)
                paste ? o.sendPasted(text) : o.sendTyped(text);
    }
    function lastPart(path) {
        const parts = path.split("/").filter(x => x !== "");
        return parts.length ? parts[parts.length - 1] : path;
    }
    // Custom commands ([[commands]] of fili-term.toml, read again when the file changes): a key or the Commands menu runs
    // one for the active pane, with FILI_TERM_SESSION and FILI_TERM_CWD naming it
    property var commands: JSON.parse(Aeroport.commandsJson())
    Connections {
        target: Aeroport
        function onWindowChanged() { win.commands = JSON.parse(Aeroport.commandsJson()); modeClient.refreshMachines() }
    }
    function runCustom(c) {
        const v = view, t = tab;
        if (!c || !v || !t)
            return;
        const cwd = v.cwd || win.cwd;
        if (c.type === "shell") {
            Aeroport.runShell(c.command, cwd, v.sessionId);
            return;
        }
        // A program in the environment of the pane: its session and folder, run by sh
        const argv = ["env", "FILI_TERM_SESSION=" + v.sessionId, "FILI_TERM_CWD=" + cwd, "sh", "-c", c.command];
        if (c.type === "tab") {
            addTab(0, cwd, argv);
        } else if (c.type === "pane") {
            if (t.modeTab !== "")
                showError(Aeroport.tr("A pane cannot be added to a herdr tab from here"));
            else
                t.split("down", { cwd: cwd, command: argv });
        } else {
            popup = { command: argv, cwd: cwd, width: c.width || "80%", height: c.height || "80%" };
        }
    }
    function runNamed(name) {
        const c = commands.find(x => x.name === name);
        if (c)
            runCustom(c);
        else
            showError(Aeroport.tr("No command named %1").replace("%1", name));
    }
    // The commands as menu entries
    function commandEntries() {
        return commands.map((c, i) => ({ id: "cmd:" + i, label: c.name, hint: c.keys.length ? c.keys[0] : "" }));
    }
    // The picker (action commands): the commands under the top left of the terminal
    function commandPicker() {
        const p = stack.mapToItem(null, FiliTheme.margin, FiliTheme.space4);
        contextMenu.open(p.x, p.y, commands.length ? commandEntries()
            : [{ id: "", label: Aeroport.tr("No custom command: add [[commands]] to fili-term.toml"), enabled: false }]);
    }
    // Name the active pane (shown at its top right when the tab has several); herdr names its own panes
    function renamePane() {
        const t = tab, v = view;
        if (!t || !v)
            return;
        const p = v.mapToItem(null, FiliTheme.space4, FiliTheme.space4);
        const hp = herdrPane(t);
        if (hp) {
            menuTarget = { section: "panes", item: hp, x: p.x, y: p.y };
            herdrMenuAction("rename-pane");
        } else if (t.modeTab === "")
            namePrompt.open(p.x, p.y, 240, Aeroport.tr("Name of the pane"), v.paneName, name => { v.paneName = name.trim() });
    }
    // Resize mode: arrows or H J K L move the active pane's dividers until Esc or Enter (herdr's own in its tabs)
    function resizeMode() {
        if (tab && (tab.modeTab !== "" || tab.leaves.length > 1))
            resizing = true;
    }
    // The history of the active pane in the editor, in a pane below, zoomed, closed when the editor quits; in a tab
    // of herdr, herdr's own edit_scrollback
    function editScrollback() {
        const t = tab, v = view;
        if (!t || !v)
            return;
        if (t.modeTab !== "") {
            const hp = herdrPane(t);
            if (hp)
                modeAct({ op: "edit-scrollback", id: hp.id });
            return;
        }
        v.editScrollback();
    }
    function openScrollback(v, argv) {
        const t = v ? v.paneTab : null;
        const words = JSON.parse(argv);
        if (!t || t.modeTab !== "" || !words.length)
            return;
        if (t.active !== v)
            t.setActive(v);
        const e = t.split("down", { cwd: v.cwd, command: words, paneName: Aeroport.tr("History") });
        if (e && !t.zoomed)
            t.toggleZoom();
    }
    // Agents in panes (src/gui/agents.rs): each pane reads its agent's state once a second; someone watches a pane when
    // the window is active and shows it
    function watchedPane(v) {
        return win.active && v.paneTab === tab && v.visible && (tab.zoomed === null || tab.zoomed === v);
    }
    Timer {
        interval: 1000
        repeat: true
        running: true
        onTriggered: {
            for (const t of win.tabs)
                if (t.modeTab === "")
                    for (const v of t.leaves) {
                        v.agentTick(win.watchedPane(v));
                        const was = win.agentSeen[v.sessionId], now = v.agentState;
                        if (now !== was && v.agent !== "" && (now === "blocked" || now === "done") && !win.active)
                            win.attend((v.agent || Aeroport.tr("An agent")) + (now === "blocked" ? Aeroport.tr(" is waiting for you") : Aeroport.tr(" finished")) + (v.paneName !== "" ? " · " + v.paneName : ""));
                        win.agentSeen[v.sessionId] = now;
                    }
        }
    }
    // The pane of a session, null when it is not in this window
    function paneOfSession(id) {
        for (const t of tabs)
            for (const v of t.leaves)
                if (v.sessionId === id)
                    return v;
        return null;
    }
    function agentReport(id, state, agent) {
        const v = paneOfSession(id);
        if (v)
            v.agentReport(state, agent);
        return v !== null;
    }
    // Show a pane: its tab, the keyboard in it (the others shown again when another one was zoomed)
    function showPane(v) {
        const t = v.paneTab;
        select(tabs.indexOf(t));
        if (t.zoomed !== null && t.zoomed !== v)
            t.toggleZoom();
        t.setActive(v);
        t.focusActive();
    }
    function showSession(id) {
        const v = paneOfSession(id);
        if (!v)
            return false;
        showPane(v);
        raise_();
        return true;
    }
    function showHerdrPane(id) {
        for (const t of tabs)
            for (const v of t.leaves)
                if (v.modePane === id) {
                    showPane(v);
                    raise_();
                    return true;
                }
        return false;
    }
    // The keyboard to this window. niri ignores an activation that no input of ours asked for (a click in the bar): it is
    // told too, once the title is the one of the tab shown
    function raise_() {
        win.requestActivate();
        Qt.callLater(() => Aeroport.focusWindow(win.title));
    }
    // The next agent that waits for you, else one that finished (after the active pane, in the order of the tabs)
    function nextAgent() {
        const all = [];
        for (const t of tabs)
            if (t.modeTab === "")
                for (const v of t.leaves)
                    if (v.agent !== "")
                        all.push(v);
        const from = all.indexOf(view) + 1;
        const order = all.slice(from).concat(all.slice(0, from));
        const v = order.find(x => x.agentState === "blocked" && x !== view) || order.find(x => x.agentState === "done" && x !== view);
        if (v)
            showPane(v);
        else if (tab && tab.modeTab !== "")
            herdrKey("open_notification_target");
    }
    // The worst state of the agents of a tab: blocked, then working, then done
    function agentStateOf(t) {
        const states = t ? t.leaves.map(v => v.agentState) : [];
        return ["blocked", "working", "done"].find(s => states.indexOf(s) >= 0) || "";
    }
    // Menu of a pane (right click, or Shift+right click when the program takes the mouse): copy and paste, the panes,
    // and in a tab of herdr the entries of herdr's pane menu
    function paneMenu(v, x, y) {
        const t = v.paneTab;
        // Window coordinates (the window itself is no Item: it has no mapFromItem)
        const p = v.mapToItem(null, x, y);
        let entries = [{ id: "pane:copy", label: Aeroport.tr("Copy"), hint: keyHint("copy") },
                       { id: "pane:paste", label: Aeroport.tr("Paste"), hint: keyHint("paste") },
                       { id: "pane:paste-one-line", label: Aeroport.tr("Paste on One Line"), hint: keyHint("paste-one-line") }, { separator: true }];
        // In a tab of herdr, herdr's names of panes first
        const hp = herdrPane(t);
        if (hp)
            entries = entries.concat([{ id: "rename-pane", label: Aeroport.tr("Rename Pane…") }, { id: "clear-pane-name", label: Aeroport.tr("Clear Pane Name") }, { separator: true }]);
        else if (t.modeTab === "")
            entries = entries.concat([{ id: "pane:rename-pane", label: Aeroport.tr("Rename Pane…"), hint: keyHint("rename-pane") },
                                      { id: "pane:clear-name", label: Aeroport.tr("Clear Pane Name"), enabled: v.paneName !== "" }, { separator: true }]);
        {
            const several = t.leaves.length > 1;
            const swaps = ["left", "right", "up", "down"].map(d => ({ id: "pane:swap-" + d, label: Aeroport.tr(swapLabels[d]), enabled: t.neighbour(v, d) !== null }));
            entries = entries.concat([
                { id: "pane:split-right", label: Aeroport.tr("Split Right"), hint: keyHint("split-right") },
                { id: "pane:split-down", label: Aeroport.tr("Split Down"), hint: keyHint("split-down") },
                { separator: true },
                { id: "pane:swap", label: Aeroport.tr("Swap Pane"), enabled: several, children: swaps.filter(x => x.enabled) },
                { id: "pane:move", label: Aeroport.tr("Move Pane To"), enabled: moveTargets(t).length > 0, children: moveTargets(t) },
                { id: "pane:zoom", label: t.zoomed ? Aeroport.tr("Show All Panes") : Aeroport.tr("Zoom Pane"), hint: keyHint("zoom-pane"), enabled: several },
                { id: "pane:resize-mode", label: Aeroport.tr("Resize Pane"), hint: keyHint("resize-mode"), enabled: several },
                { id: "pane:edit-scrollback", label: Aeroport.tr("Open History in the Editor"), hint: keyHint("edit-scrollback") },
                { id: "pane:broadcast", label: Aeroport.tr("Type in Every Pane"), checked: t.broadcast, enabled: t.modeTab === "" && several, hint: keyHint("broadcast") },
                { id: "pane:commands", label: Aeroport.tr("Commands"), enabled: commands.length > 0, children: commandEntries() },
                { id: "pane:new-worktree", label: Aeroport.tr("New Tab in Worktree…"), enabled: t.modeTab === "" && Aeroport.isRepo(v.cwd) },
                { separator: true },
                { id: "pane:close", label: Aeroport.tr("Close Pane"), hint: keyHint("close-pane") }
            ]);
            menuTarget = { section: hp ? "panes" : "pane", item: hp, x: p.x, y: p.y };
        }
        contextMenu.open(p.x, p.y, entries);
    }
    // Where a pane can go: another tab of the same kind, a new tab (and in herdr a new workspace)
    function moveTargets(t) {
        if (t.modeTab !== "") {
            return tabs.filter(x => x.modeTab !== "" && x !== t).map(x => ({ id: "pane:move-tab:" + x.modeTab, label: x.modeLabel }))
                .concat([{ id: "pane:move-new-tab", label: Aeroport.tr("New Tab") }, { id: "pane:move-new-workspace", label: Aeroport.tr("New Workspace") }]);
        }
        const out = tabs.map((x, i) => ({ x: x, i: i })).filter(o => o.x.modeTab === "" && o.x !== t)
            .map(o => ({ id: "pane:move-tab:" + o.i, label: tabTitle(o.x) }));
        if (t.leaves.length > 1)
            out.push({ id: "pane:move-new-tab", label: Aeroport.tr("New Tab") });
        return out;
    }
    // Move the active pane: in herdr through herdr; here, the terminal itself goes (its session goes on)
    function movePane(name) {
        const t = tab, v = view;
        if (!t || !v)
            return;
        if (t.modeTab !== "") {
            const ws = modeSection("workspaces").find(w => w.active);
            const dest = name.startsWith("move-tab:") ? { type: "tab", tab_id: name.slice(9), split: "right" }
                : name === "move-new-tab" ? { type: "new_tab", workspace_id: ws ? ws.id : null }
                : name === "move-new-workspace" ? { type: "new_workspace" } : null;
            if (dest && v.modePane !== "")
                modeAct({ op: "move-pane", id: v.modePane, destination: dest });
            return;
        }
        let to = name.startsWith("move-tab:") ? tabs[parseInt(name.slice(9))] : null;
        const single = t.leaves.length <= 1;
        if ((!to && single) || to === t)
            return;
        if (!single)
            t.take(v);
        if (!to) {
            to = newTab();
            tabs = tabs.concat([to]);
        }
        to.insert(v, "right");
        // A tab whose only pane left goes away, without hanging the pane up
        if (single) {
            tabs = tabs.filter(x => x !== t);
            t.root = null;
            t.destroy();
        }
        select(tabs.indexOf(to));
    }
    // A tab of the row moved to a place of the row (`to`, among the tabs of the row). herdr's tabs move in herdr.
    function moveTab(from, to) {
        const t = rowTabs[from];
        const others = rowTabs.filter(o => o !== t);
        if (!t || to === from)
            return;
        if (t.modeTab !== "") {
            const before = others.slice(0, to).filter(x => x.modeTab !== "").length;
            modeAct({ op: "move-tab", id: t.modeTab, index: before });
            return;
        }
        const shown = tab;
        const list = tabs.filter(x => x !== t);
        // Before the tab now at that place of the row, else after the last of the row
        const target = others[to];
        const at = target ? list.indexOf(target) : others.length ? list.indexOf(others[others.length - 1]) + 1 : list.length;
        list.splice(at, 0, t);
        tabs = list;
        const firstMode = list.findIndex(x => x.modeTab !== "");
        if (firstMode >= 0)
            modeAt = firstMode;
        current = tabs.indexOf(shown);
    }
    // A tab with one terminal becomes a window of its own: the session goes on, the new window attaches to it
    function detachTab(t) {
        const v = t ? t.active : null;
        if (!t || t.modeTab !== "" || t.leaves.length !== 1 || !v || v.sessionId <= 0)
            return;
        const id = v.sessionId, dir = v.cwd;
        closeTab(t, false);
        Instance.openRequested(id, dir, false, false, "", [], "", false);
    }
    // Panes and tabs moved with the mouse. A pane is dragged by the grip of its tools (top right, on hover); a tab by the
    // row, let go over the panes. Where it goes depends on the point it is let go at (window coordinates):
    //  - a pane of the tab shown: on the side of it nearest to the pointer (the two share its place), or, for a pane, in its middle,
    //    exchanged with it
    //  - a tab of the row: beside that tab's active pane; the end of the row (or the band shown when the row is hidden): a new tab
    //  - outside the window: a window of its own
    // `paneDrag` is the pane being dragged (null: none), `dropAt` the target under the pointer meanwhile, drawn by the preview
    property var paneDrag: null
    property var dropAt: null
    property point dragPoint: Qt.point(0, 0)
    // The pane of the tab shown under a point, and the side of it the point is nearest to ("middle" in its centre, when allowed)
    function paneTargetAt(x, y, middle) {
        const t = tab;
        if (!t || t.modeTab !== "")
            return null;
        const p = stack.mapFromItem(null, x, y);
        for (const v of t.leaves) {
            if (!v.visible || p.x < v.x - v.inset || p.x >= v.x + v.width || p.y < v.y || p.y >= v.y + v.height)
                continue;
            const rx = (p.x - v.x + v.inset) / (v.width + v.inset), ry = (p.y - v.y) / v.height;
            if (middle && rx > 0.3 && rx < 0.7 && ry > 0.3 && ry < 0.7)
                return { kind: "pane", view: v, side: "middle" };
            const d = { left: rx, right: 1 - rx, up: ry, down: 1 - ry };
            const side = Object.keys(d).reduce((a, b) => d[b] < d[a] ? b : a);
            return { kind: "pane", view: v, side: side };
        }
        return null;
    }
    // Where a dragged pane would go
    function paneDropAt(v, x, y) {
        const t = tab;
        if (x < 0 || y < 0 || x >= win.width || y >= win.height)
            return t.leaves.length > 1 || rowTabs.length > 1 ? { kind: "window" } : null;
        const i = tabRow.indexAt(x, y);
        if (i >= 0) {
            const to = rowTabs[i];
            return !to ? (t.leaves.length > 1 ? { kind: "new-tab" } : null)
                : to !== t && to.modeTab === "" ? { kind: "tab", tab: to, index: i } : null;
        }
        if (newTabBand.visible && newTabBand.contains(newTabBand.mapFromItem(null, x, y)))
            return { kind: "new-tab" };
        const p = paneTargetAt(x, y, true);
        return p && p.view !== v ? p : null;
    }
    // Rectangle (in the stack) a target is drawn over, for the preview
    function dropRect(d) {
        if (!d || d.kind !== "pane")
            return null;
        const v = d.view, x = v.x - v.inset, w = v.width + v.inset, h = v.height;
        return d.side === "left" ? Qt.rect(x, v.y, w / 2, h) : d.side === "right" ? Qt.rect(x + w / 2, v.y, w / 2, h)
            : d.side === "up" ? Qt.rect(x, v.y, w, h / 2) : d.side === "down" ? Qt.rect(x, v.y + h / 2, w, h / 2) : Qt.rect(x, v.y, w, h);
    }
    function paneDragMoved(v, x, y) {
        paneDrag = v;
        dragPoint = Qt.point(x, y);
        dropAt = paneDropAt(v, x, y);
        tabRow.dropTarget = dropAt && dropAt.kind === "tab" ? dropAt.index : dropAt && dropAt.kind === "new-tab" ? rowTabs.length : -1;
    }
    function paneDragEnded(v) {
        const d = dropAt;
        paneDrag = null;
        dropAt = null;
        tabRow.dropTarget = -1;
        if (d)
            dropPane(v, d);
        else if (tab)
            tab.focusActive();
    }
    // Move a pane of the tab shown where it was let go; its session goes on
    function dropPane(v, d) {
        const t = tab;
        if (!t || t.leaves.indexOf(v) < 0)
            return;
        if (d.kind === "pane") {
            if (d.side === "middle")
                t.swapViews(v, d.view);
            else if (t.take(v))
                t.graft({ view: v }, d.view, d.side);
            return;
        }
        if (d.kind === "window") {
            // The session goes on: the new window attaches to it
            if (t.leaves.length > 1 && v.sessionId > 0 && t.take(v)) {
                const id = v.sessionId, dir = v.cwd;
                v.destroy();
                Instance.openRequested(id, dir, false, false, "", [], "", false);
            } else {
                detachTab(t);
            }
            return;
        }
        let to = d.kind === "tab" ? d.tab : null;
        const single = t.leaves.length <= 1;
        if ((!to && single) || to === t)
            return;
        if (!single)
            t.take(v);
        if (!to) {
            to = newTab({ workspace: t.workspace });
            v.parent = to;
            v.paneTab = to;
            to.root = { view: v };
            to.active = v;
            tabs = tabs.concat([to]);
        } else {
            to.graft({ view: v }, to.active, "right");
        }
        // A tab whose only pane left goes away, without hanging the pane up
        if (single) {
            tabs = tabs.filter(x => x !== t);
            t.root = null;
            t.destroy();
        }
        select(tabs.indexOf(to));
    }
    // A tab of the row dragged over the panes of the tab shown (another one): where it would merge
    function tabDropAt(index, x, y) {
        const from = rowTabs[index];
        if (!from || from === tab || from.modeTab !== "" || !tab || tab.modeTab !== "")
            return null;
        return paneTargetAt(x, y, false);
    }
    // A tab let go over the panes of the tab shown: its panes join it, split beside the pane under the pointer. Else (its
    // own panes, a tab of herdr) the row detaches it as before
    function tabDropInto(index, x, y) {
        const d = tabDropAt(index, x, y);
        if (!d)
            return false;
        const from = rowTabs[index], to = tab;
        const root = from.root;
        from.root = null;
        to.graft(root, d.view, d.side);
        tabs = tabs.filter(x => x !== from);
        from.destroy();
        select(tabs.indexOf(to));
        return true;
    }
    // Split a pane from its tools: the pane takes the keyboard, then splits (herdr splits its panes itself)
    function splitPane(v, dir) {
        const t = v ? v.paneTab : null;
        if (!t || t !== tab)
            return;
        if (t.modeTab !== "") {
            if (v.modePane !== "")
                modeAct({ op: "split", id: v.modePane, direction: dir });
            return;
        }
        t.setActive(v);
        t.split(dir, { cwd: v.cwd, command: [] });
    }
    readonly property var swapLabels: ({ left: "With the Pane on the Left", right: "With the Pane on the Right", up: "With the Pane Above", down: "With the Pane Below" })
    function menuAction(id) {
        if (id.startsWith("act:")) {
            run(id.slice(4));
            return;
        }
        if (id.startsWith("machine:")) {
            switchMachine(id.slice(8));
            return;
        }
        if (id.startsWith("cmd:")) {
            runCustom(commands[parseInt(id.slice(4))]);
            return;
        }
        if (id.startsWith("native:")) {
            nativeMenuAction(id.slice(7));
            return;
        }
        if (!id.startsWith("pane:")) {
            herdrMenuAction(id);
            return;
        }
        const name = id.slice(5);
        if (name.startsWith("move-")) {
            movePane(name);
        } else if (name.startsWith("swap-")) {
            swapPane(name.slice(5));
        } else if (name === "zoom") {
            run("zoom-pane");
        } else if (name === "close") {
            run("close-pane");
        } else if (name === "clear-name") {
            if (view) view.paneName = "";
        } else {
            run(name);
        }
    }
    // First key of an action, for a menu
    function keyHint(action) {
        const k = keymap.find(x => x.action === action);
        return k && k.keys.length ? k.keys[0] : "";
    }
    // The chat drawer (Lia) about a command block: the context file names it, Lia reads its output himself
    function askLia(id, on) {
        const v = on || win.view;
        if (!v || id <= 0)
            return;
        const all = JSON.parse(v.contextJson()).blocks;
        const b = all.find(x => x.id === id);
        if (b)
            Aeroport.askLia(v.contextJson(), id, b.command, b.exit !== null && b.exit !== 0);
    }
    // Integrated mode (src/modes), only when the user calls the program: `fili-term mode herdr`, or the footer's offer
    // when herdr runs in a tab (or [modes] herdr = "auto"). herdr's tabs become tabs of this window, each attached to the
    // terminal of a pane (`herdr terminal attach`), without herdr's own interface; its workspaces and agents fill the
    // sidebar. Stopping the mode closes those tabs; herdr goes on.
    ModeClient {
        id: modeClient
        onStateChanged: win.syncMode()
        // An agent waits for an answer or finished, while nobody watches herdr's tabs
        onNotice: notice => {
            if (win.active && win.tab && win.tab.modeTab !== "")
                return;
            const n = JSON.parse(notice);
            const who = n.agent || Aeroport.tr("An agent");
            if (!win.active)
                win.attend(n.kind === "blocked" ? Aeroport.tr("%1 is waiting for you").replace("%1", who) : Aeroport.tr("%1 finished").replace("%1", who));
            Aeroport.notify(n.kind === "blocked" ? Aeroport.tr("%1 is waiting for you").replace("%1", who) : Aeroport.tr("%1 finished").replace("%1", who),
                            n.place ? "herdr · " + n.place : "herdr");
        }
    }
    readonly property var modeState: modeClient.state !== "" ? JSON.parse(modeClient.state) : null
    // Where herdr's tabs go in the row (they stay together)
    property int modeAt: 0
    property bool syncing: false
    property string modeActive: ""
    // The sidebar of the mode, beside herdr's tabs (View > Show Sidebar hides it, for the window)
    property bool sidebarWanted: Aeroport.uiGet("sidebar") !== "0" && !Aeroport.sober()
    // The window's own sidebar (no mode): the workspaces and the agents, shown when there are two workspaces or an agent
    readonly property bool nativeSidebarShown: modeState === null && sidebarWanted && (nativeWorkspaces.length > 1 || nativeAgents.length > 0)
    readonly property bool sidebarShown: nativeSidebarShown || (modeState !== null && sidebarWanted && (!tab || tab.modeTab !== "" || !tabs.some(t => t.modeTab !== "")))
    function toggleSidebar() {
        sidebarWanted = !sidebarWanted;
        Aeroport.uiSet("sidebar", sidebarWanted ? "1" : "0");
    }
    // Policy per program (fili-term.toml [modes]); "Don't Ask Again" changes it at once for this window
    property var modePolicies: settings.modes
    function modeKind(process) {
        for (const k of Object.keys(modePolicies))
            if (process === k || process.startsWith(k + "-"))
                return k;
        return "";
    }
    // Program of a plain tab that could be integrated ("" when none, or a mode already runs in the window)
    function integrable(v) {
        return v && v.paneTab && v.paneTab.modeTab === "" && modeClient.state === "" ? modeKind(v.foreground) : "";
    }
    // Start the mode: from a tab where the program runs (its client leaves, the tab goes back to its shell), or alone
    // `spec` is a program ("herdr"), or "herdr|TARGET|SESSION": its server on that machine through SSH
    function startMode(spec, fromTab) {
        if (modeClient.state !== "")
            return;
        const parts = spec.split("|");
        const kind = parts[0];
        detached = "";
        modeAt = fromTab ? tabs.indexOf(fromTab.paneTab) + 1 : tabs.length;
        modeActive = "";
        const ok = parts.length > 1 ? modeClient.startTarget(kind, parts[1], parts[2] || "") : modeClient.start(kind, fromTab ? fromTab.foregroundPid() : 0);
        if (!ok) {
            Aeroport.notify(Aeroport.tr("Cannot integrate %1").replace("%1", kind), Aeroport.tr("Its server could not be found."));
            // A window opened for the mode alone must not stay empty
            if (tabs.length === 0)
                addTab(0, cwd, []);
        } else
            modeNote.show();
    }
    // The machines herdr can run on: this computer, then those of `herdr machine list` and [[machines]] of fili-term.toml
    readonly property var machines: modeClient.machines !== "" ? JSON.parse(modeClient.machines) : []
    property bool switching: false
    // Move the mode to another machine ("local", or an index of `machines`): the mode stops, its tabs go, it starts there
    function switchMachine(id) {
        const m = id === "local" ? { ssh: "", session: "" } : machines[parseInt(id.replace("m:", ""))];
        if (!m || (modeClient.state !== "" && m.ssh === modeClient.host))
            return;
        // The tabs of the mode go with it: the window must not close in between
        switching = true;
        if (modeClient.state !== "")
            modeClient.stop("switch of machine");
        startMode(m.ssh === "" ? "herdr" : "herdr|" + m.ssh + "|" + (m.session || ""), null);
        switching = false;
    }
    // The Machines section of the sidebar: this computer and the machines of the list, the one herdr runs on marked; none
    // while there is nothing to choose from
    function machinesSection() {
        const here = modeClient.state !== "" ? modeClient.host : null;
        if (machines.length === 0 && !here)
            return null;
        const items = [{ id: "local", label: Aeroport.tr("This Computer"), detail: "", status: "", active: here === "" }];
        let known = here === "" || here === null;
        machines.forEach((m, i) => {
            known = known || m.ssh === here;
            items.push({ id: "m:" + i, label: m.label, detail: m.session || "", status: "", active: m.ssh === here });
        });
        // A machine herdr was started on by hand (`fili-term mode herdr --remote …`) is shown too
        if (!known)
            items.push({ id: "", label: here, detail: "", status: "", active: true });
        return { key: "machines", title: "Machines", add: false, items: items };
    }
    // The tools of the header, left to right. `prio` says which stay when the window is narrow (1 first): the others go
    // into the More menu, which is then shown at the end of the row. `act` is the command (key and bar menu entry)
    readonly property var headerActions: [
        { id: "sidebar", icon: "sidebar", label: "Show Sidebar", act: "toggle-sidebar", prio: 3 },
        { id: "journal", icon: "list", label: "Show Command Journal", act: "toggle-journal", prio: 4 },
        { id: "split-right", icon: "layout-right", label: "Split Right", act: "split-right", prio: 6 },
        { id: "split-down", icon: "layout-below", label: "Split Down", act: "split-down", prio: 7 },
        { id: "resize", icon: "resize", label: "Resize Pane", act: "resize-mode", prio: 13 },
        { id: "broadcast", icon: "radio", label: "Type in Every Pane", act: "broadcast", prio: 5 },
        { id: "commands", icon: "terminal", label: "Commands", act: "commands", prio: 2 },
        { id: "next-agent", icon: "bell", label: "Next Agent Waiting", act: "next-agent", prio: 8 },
        { id: "new-workspace", icon: "folder", label: "New Workspace…", act: "new-workspace", prio: 9 },
        { id: "new-worktree", icon: "branch", label: "New Tab in Worktree…", act: "new-worktree", prio: 10 },
        { id: "machines", icon: "server", label: "Machines…", act: "machines", prio: 11 },
        { id: "history", icon: "compose", label: "Open History in the Editor", act: "edit-scrollback", prio: 12 }
    ]
    function headerOn(a) {
        return a.id === "sidebar" ? sidebarShown : a.id === "journal" ? journalOn : a.id === "broadcast" ? broadcasting : false;
    }
    function headerEnabled(a) {
        const native = tab !== null && tab.modeTab === "";
        const several = tab !== null && tab.leaves.length > 1;
        switch (a.id) {
        case "split-right": case "split-down": return tab !== null;
        case "resize": return several;
        case "broadcast": return native && several;
        case "new-workspace": return native;
        case "new-worktree": return native && view !== null && Aeroport.isRepo(view.cwd);
        case "history": return view !== null;
        default: return true;
        }
    }
    // What fits: the room between the title (kept at least 120 wide) and the search field holds the buttons, the new tab
    // button always; when not all fit, one slot goes to More and the least needed ones go into its menu
    readonly property var headerVisible: {
        const unit = 28 + FiliTheme.space1;
        const room = toolbar.searchLeft - 2 * FiliTheme.space3 - FiliTheme.margin - 120 - unit;
        let n = Math.floor((room + FiliTheme.space1) / unit);
        const all = headerActions.length;
        if (n < all)
            n = Math.max(0, n - 1);
        return headerActions.slice().sort((a, b) => a.prio - b.prio).slice(0, Math.min(n, all)).map(a => a.id);
    }
    // The tools that did not fit, under the More button of the header
    function moreMenu(x, y) {
        const hidden = headerActions.filter(a => headerVisible.indexOf(a.id) < 0);
        contextMenu.open(x, y, hidden.map(a => ({ id: "act:" + a.act, label: Aeroport.tr(a.label), hint: keyHint(a.act), checked: headerOn(a), enabled: headerEnabled(a) })));
    }
    // A small label under a button of the window after the pointer rested on it (IconButton asks for it)
    property Item tipOwner: null
    property string tipText: ""
    function showTip(owner, text) {
        tipOwner = owner;
        tipText = text;
    }
    function hideTip(owner) {
        if (owner === tipOwner) {
            tipOwner = null;
            tipText = "";
        }
    }
    // `fili-term ctl machine NAME`: a machine by its label, or this computer ("local")
    function runMachine(name) {
        const i = machines.findIndex(m => m.label === name);
        if (name === "local" || name === Aeroport.tr("This Computer"))
            switchMachine("local");
        else if (i >= 0)
            switchMachine("m:" + i);
        else
            showError(Aeroport.tr("No machine named %1").replace("%1", name));
    }
    // The machines under the top left of the terminal (action machines)
    function machinePicker() {
        const p = stack.mapToItem(null, FiliTheme.margin, FiliTheme.space4);
        const here = modeClient.state !== "" ? modeClient.host : null;
        const entries = [{ id: "machine:local", label: Aeroport.tr("This Computer"), checked: here === "" }]
            .concat(machines.map((m, i) => ({ id: "machine:m:" + i, label: m.label, checked: here === m.ssh })));
        contextMenu.open(p.x, p.y, entries);
    }
    // Menu "Integrate Program": the program of the tab, or leave the mode that runs
    function integrate() {
        if (modeClient.state !== "")
            leaveMode();
        else if (integrable(view) !== "")
            startMode(integrable(view), view);
    }
    // Back to herdr's own interface: the mode stops (its tabs close) and herdr's full client opens in a tab where they
    // were, for the same server (that machine's, through SSH, for a remote one); not integrated again while it runs
    function leaveMode() {
        if (modeClient.state === "")
            return;
        const kind = modeClient.kind, argv = modeClient.clientCommand();
        const at = Math.min(modeAt, tabs.filter(t => t.modeTab === "").length);
        modeClient.stop("herdr's own interface");
        if (argv.length === 0)
            return;
        const t = newTab();
        t.start({ cwd: view ? view.cwd : "", command: argv, declined: kind });
        const list = tabs.slice();
        list.splice(Math.min(at, list.length), 0, t);
        tabs = list;
        select(tabs.indexOf(t));
    }
    // herdr's "detach" key: asked first, since its prefix (Ctrl+B) is also typed to programs in the panes. Enter is left
    // to the terminal (a line being typed must not answer): the button, or the key a second time
    function askDetach() {
        if (asking !== null && asking.detach === true)
            answer(true);
        else
            asking = { text: Aeroport.tr("Detach %1? Its programs keep running.").replace("%1", modeClient.kind),
                       action: Aeroport.tr("Detach"), done: detachMode, detach: true };
    }
    // What was detached, for "Integrate Again" in the footer ("" none): a spec of startMode
    property string detached: ""
    function detachMode() {
        if (modeClient.state === "")
            return;
        const argv = modeClient.clientCommand(), at = argv.indexOf("--session");
        const spec = modeClient.host === "" ? modeClient.kind
            : modeClient.kind + "|" + modeClient.host + "|" + (at >= 0 ? argv[at + 1] : "");
        // A window with herdr's tabs only stays, with a shell, instead of closing under the user
        if (!tabs.some(t => t.modeTab === ""))
            addTab(0, view ? view.cwd : cwd, []);
        modeClient.stop("detach");
        detached = spec;
    }
    function modeAct(action) {
        // Any other action may move herdr's focus itself (a split, a new pane): followed at once
        if (action.op !== "focus-pane" && tab)
            tab.chosen = null;
        modeClient.act(JSON.stringify(action));
    }
    // A terminal attached to a pane of herdr. Right click as in herdr's client: its pane menu, or the program with the
    // modifier of its config
    function herdrProps(terminal, pane, cwd) {
        return { cwd: cwd || "", command: modeClient.attachCommand(terminal, pane), modeTerminal: terminal, modePane: pane,
                 menuFirst: true, selectFirst: true, passMods: modeClient.rightClickPass(), primaryScreen: true };
    }
    // A client of herdr ended while its pane goes on (the SSH link of a remote herdr dropped, herdr restarted): attached
    // again in place after a moment, as long as herdr still has the pane
    property var reattaching: []
    function reattach(v) {
        if (reattaching.indexOf(v) < 0)
            reattaching = reattaching.concat([v]);
        reattachTimer.restart();
    }
    Timer {
        id: reattachTimer
        interval: 1500
        onTriggered: {
            const list = win.reattaching;
            win.reattaching = [];
            const st = win.modeState;
            if (!st || !st.connected) {
                // Not back yet: tried again
                if (modeClient.state !== "" && list.length) {
                    win.reattaching = list;
                    restart();
                }
                return;
            }
            for (const v of list) {
                const t = v.paneTab;
                if (!t || t.leaves.indexOf(v) < 0)
                    continue;
                const info = st.tabs.find(x => x.id === t.modeTab);
                const p = info ? info.panes.find(x => x.terminal === v.modeTerminal) : null;
                if (p)
                    t.renew(v, win.herdrProps(v.modeTerminal, p.id, p.cwd || v.cwd));
            }
        }
    }
    // herdr's tabs as tabs of the window: one per tab of herdr's focused workspace, attached to the pane chosen in the
    // sidebar or else to the focused one; together at modeAt, in herdr's order
    function syncMode() {
        // The state itself, not modeState: its binding may not have followed yet
        const st = modeClient.state !== "" ? JSON.parse(modeClient.state) : null;
        if (st && !st.connected)
            return;
        syncing = true;
        const want = st ? st.tabs : [];
        let list = tabs.slice();
        const made = [];
        // Every terminal attached in herdr's tabs, by terminal: a pane moved to another tab keeps its own
        const pool = {};
        for (const t of list.filter(x => x.modeTab !== ""))
            for (const v of t.leaves)
                pool[v.modeTerminal] = v;
        for (const w of want) {
            // The panes of herdr's tab laid out as herdr has them, each attached to its terminal
            let t = list.find(x => x.modeTab === w.id);
            const fresh = !t;
            if (fresh)
                t = newTab({ modeTab: w.id });
            const tree = w.layout || w.panes.find(p => p.focused) || w.panes[0] || null;
            const props = n => herdrProps(n.terminal, n.id || "", n.cwd || w.cwd);
            if (!t.syncTree(tree, w.pane, w.zoomed === true, props, pool)) {
                if (fresh)
                    t.destroy();
                continue;
            }
            if (fresh)
                list.push(t);
            t.modeLabel = w.label;
            t.modeStatus = w.status || "";
            made.push(t);
        }
        // Panes of herdr gone (closed, another workspace, the mode stopped), then the tabs gone
        for (const k of Object.keys(pool)) {
            pool[k].closeSession();
            pool[k].destroy();
        }
        for (const t of list.filter(x => x.modeTab !== "" && made.indexOf(x) < 0))
            t.destroy();
        const shown = tab;
        const others = list.filter(x => x.modeTab === "");
        const at = Math.min(modeAt, others.length);
        tabs = others.slice(0, at).concat(made).concat(others.slice(at));
        syncing = false;
        // Show the tab herdr has active when it changed there (a click on an agent, another workspace), or when the tab
        // shown is gone
        const active = want.find(w => w.active);
        const activeTab = active ? made.find(t => t.modeTab === active.id) : null;
        if (activeTab && (active.id !== modeActive || tabs.indexOf(shown) < 0) && (shown === null || shown.modeTab !== "" || tabs.indexOf(shown) < 0 || modeActive === ""))
            select(tabs.indexOf(activeTab));
        else if (tabs.indexOf(shown) >= 0)
            current = tabs.indexOf(shown);
        else if (tabs.length > 0)
            select(Math.min(current, tabs.length - 1));
        modeActive = active ? active.id : "";
        if (tabs.length === 0 && !st && !switching)
            win.close();
    }
    // herdr's agents in the sidebar: grouped by workspace (a heading per workspace) or by priority (waiting for you, then
    // done, working, idle), as herdr's "grouped" / "priority"; kept between runs
    property string agentsSort: Aeroport.uiGet("herdr_agents") === "priority" ? "priority" : "grouped"
    function toggleAgentsSort() {
        agentsSort = agentsSort === "priority" ? "grouped" : "priority";
        Aeroport.uiSet("herdr_agents", agentsSort);
    }
    function sortedAgents(items) {
        if (agentsSort === "priority") {
            const rank = { blocked: 0, done: 1, working: 2, idle: 3 };
            return items.slice().sort((a, b) => (rank[a.status] ?? 4) - (rank[b.status] ?? 4)).map(a => Object.assign({}, a));
        }
        const out = [];
        let place = null;
        for (const a of items) {
            if (a.workspace !== place) {
                place = a.workspace;
                out.push({ id: "", heading: true, label: a.detail || "" });
            }
            out.push(Object.assign({}, a, { detail: "", indent: 0 }));
        }
        return out;
    }
    // Agents of the native panes: {t: tab, v: pane}
    readonly property var nativeAgents: {
        const out = [];
        for (const t of tabs)
            if (t.modeTab === "")
                for (const v of t.leaves)
                    if (v.agent !== "")
                        out.push({ t: t, v: v });
        return out;
    }
    function worstOf(states) {
        return ["blocked", "working", "done"].find(s => states.indexOf(s) >= 0) || "";
    }
    // The sidebar of the window itself: its workspaces (tab count, worst agent state) and its agents
    readonly property var nativeModel: {
        const spaces = nativeWorkspaces.map(w => ({ id: w.id, label: workspaceLabel(w.id), detail: w.tabs.length > 1 ? String(w.tabs.length) : "",
                                                    status: worstOf(w.tabs.map(t => agentStateOf(t))), active: w.id === workspace }));
        const agents = nativeAgents.map(a => ({ id: String(a.v.sessionId), label: a.v.paneName !== "" ? a.v.paneName : a.v.agent,
                                                detail: workspaceLabel(a.t.workspace), workspace: a.t.workspace, status: a.v.agentState, active: a.v === view }));
        return { connected: true, sections: [
            { key: "workspaces", title: "Workspaces", add: true, items: spaces },
            { key: "agents", title: "Agents", add: false, items: sortedAgents(agents), choice: agentsSort === "priority" ? Aeroport.tr("Priority") : Aeroport.tr("Grouped") }
        ] };
    }
    // The window's own sidebar, with the machines when there are some to start herdr on
    function nativeWithMachines() {
        const box = machinesSection();
        return box ? Object.assign({}, nativeModel, { sections: nativeModel.sections.concat([box]) }) : nativeModel;
    }
    // Show a workspace: the tab shown last in it
    function showWorkspace(id) {
        let t = lastInWorkspace[id];
        if (!t || tabs.indexOf(t) < 0 || t.workspace !== id)
            t = tabs.find(x => x.modeTab === "" && x.workspace === id);
        if (t)
            select(tabs.indexOf(t));
    }
    function stepWorkspace(delta) {
        const spaces = nativeWorkspaces;
        if (spaces.length > 1)
            showWorkspace(spaces[(spaces.findIndex(w => w.id === workspace) + delta + spaces.length) % spaces.length].id);
    }
    function nativeActivate(section, id) {
        if (section === "workspaces")
            showWorkspace(id);
        else if (section === "agents")
            showSession(parseInt(id));
    }
    // Ask for the folder of a workspace; done(folder, project) gets the folder typed and its project
    function askWorkspaceFolder(x, y, done) {
        namePrompt.open(x, y, 320, Aeroport.tr("Folder of the workspace"), view ? Aeroport.shortPath(view.cwd) : "~", text => {
            const dir = Aeroport.expandDir(text);
            if (dir === "")
                showError(Aeroport.tr("Not a folder: %1").replace("%1", text));
            else
                done(dir, Aeroport.projectRoot(dir));
        });
    }
    // A new workspace: a tab in the folder asked for (the one of that project when it exists)
    function newWorkspace() {
        const p = stack.mapToItem(null, FiliTheme.margin, FiliTheme.space4);
        askWorkspaceFolder(p.x, p.y, (dir, root) => {
            if (nativeWorkspaces.some(w => w.id === root))
                showWorkspace(root);
            else
                addTab(0, dir, [], root);
        });
    }
    function moveToWorkspace(t, id) {
        t.workspace = id;
        if (t === tab)
            workspace = id;
        lastInWorkspace[id] = t;
    }
    // Close a workspace with its tabs; a running command is confirmed first
    function closeWorkspace(id) {
        const list = tabs.filter(t => t.modeTab === "" && t.workspace === id);
        const go = () => list.forEach(t => closeTab(t, true));
        if (list.some(t => t.leaves.some(v => v.runningCommand() !== "")))
            confirm(Aeroport.tr("Close %1? A command is still running.").replace("%1", workspaceLabel(id)), Aeroport.tr("Close"), go);
        else
            go();
    }
    property var nativeTarget: null
    function nativeSidebarMenu(section, item, x, y) {
        if (section === "workspaces") {
            nativeTarget = { ws: item.id, x: x, y: y };
            const entries = [{ id: "native:rename-workspace", label: Aeroport.tr("Rename Workspace…") }, { separator: true }];
            // The worktrees of the project (a repository): open one in a tab, add one, remove one
            const wts = JSON.parse(Aeroport.worktrees(item.id));
            if (wts.length > 0) {
                const name = w => (w.branch !== "" ? w.branch : lastPart(w.path)) + (w.main ? " ·" : "");
                const linked = wts.filter(w => !w.main);
                entries.push({ id: "native:worktrees", label: Aeroport.tr("Worktrees"), children: wts.map(w => ({ id: "native:open-wt:" + w.path, label: name(w) })) },
                             { id: "native:new-worktree-ws", label: Aeroport.tr("New Worktree…") },
                             { id: "native:remove-worktree", label: Aeroport.tr("Remove Worktree…"), enabled: linked.length > 0, children: linked.map(w => ({ id: "native:remove-wt:" + w.path, label: name(w) })) },
                             { separator: true });
            }
            entries.push({ id: "native:close-workspace", label: Aeroport.tr("Close Workspace") });
            contextMenu.open(x, y, entries);
        } else if (section === "agents") {
            nativeTarget = { x: x, y: y };
            contextMenu.open(x, y, [{ id: "native:show-agent:" + item.id, label: Aeroport.tr("Show Agent") }]);
        }
    }
    function nativeTabMenu(t, x, y) {
        nativeTarget = { tab: t, ws: t.workspace, x: x, y: y };
        const others = nativeWorkspaces.filter(w => w.id !== t.workspace).map(w => ({ id: "native:move-ws:" + w.id, label: workspaceLabel(w.id) }));
        contextMenu.open(x, y, [{ id: "native:rename-tab", label: Aeroport.tr("Rename Tab…") },
                                { id: "native:new-tab", label: Aeroport.tr("New Tab") },
                                { id: "native:move", label: Aeroport.tr("Move to Workspace"), children: others.concat([{ id: "native:move-new", label: Aeroport.tr("New Workspace…") }]) },
                                { id: "native:new-worktree", label: Aeroport.tr("New Tab in Worktree…"), enabled: t.active !== null && Aeroport.isRepo(t.active.cwd) },
                                { separator: true }, { id: "native:close-tab", label: Aeroport.tr("Close Tab") }]);
    }
    function nativeMenuAction(name) {
        const m = nativeTarget;
        if (!m)
            return;
        if (name === "rename-workspace") {
            namePrompt.open(m.x, m.y, 240, Aeroport.tr("Name of the workspace"), workspaceLabel(m.ws), v => {
                const names = Object.assign({}, workspaceNames);
                if (v.trim() !== "") names[m.ws] = v.trim(); else delete names[m.ws];
                workspaceNames = names;
            });
        } else if (name === "close-workspace") closeWorkspace(m.ws);
        else if (name === "rename-tab") namePrompt.open(m.x, m.y, 240, Aeroport.tr("Name of the tab"), tabTitle(m.tab), v => { m.tab.name = v.trim() });
        else if (name === "new-tab") addTab(0, m.tab && m.tab.active ? m.tab.active.cwd : cwd, [], m.ws);
        else if (name === "close-tab") closeTab(m.tab, true);
        else if (name === "new-worktree") worktreeNew(m.x, m.y, m.tab && m.tab.active ? m.tab.active.cwd : m.ws, m.ws);
        else if (name === "new-worktree-ws") worktreeNew(m.x, m.y, m.ws, m.ws);
        else if (name.startsWith("open-wt:")) addTab(0, name.slice(8), [], m.ws);
        else if (name.startsWith("remove-wt:")) {
            const path = name.slice(10);
            confirm(Aeroport.tr("Remove the worktree %1?").replace("%1", lastPart(path)), Aeroport.tr("Remove"), () => Aeroport.removeWorktree(m.ws, path, worktreeJob({ remove: path })));
        }
        else if (name === "move-new") askWorkspaceFolder(m.x, m.y, (dir, root) => moveToWorkspace(m.tab, root));
        else if (name.startsWith("move-ws:")) moveToWorkspace(m.tab, name.slice(8));
        else if (name.startsWith("show-agent:")) showSession(parseInt(name.slice(11)));
    }
    // Sidebar: herdr's sections, agents sorted (the panes are in the tab itself)
    readonly property var sidebarModel: {
        if (!modeState)
            return nativeSidebarShown ? nativeWithMachines() : null;
        const v = tab;
        const sections = modeState.sections.map(sec => sec.key !== "agents" ? sec
            : Object.assign({}, sec, { items: sortedAgents(sec.items), choice: agentsSort === "priority" ? Aeroport.tr("Priority") : Aeroport.tr("Grouped") }));
        const machinesBox = machinesSection();
        return Object.assign({}, modeState, { sections: machinesBox ? sections.concat([machinesBox]) : sections });
    }

    // Context menus of herdr's tabs, workspaces, panes and agents (the entries of herdr's own right-click menus)
    property var menuTarget: null
    function herdrMenu(section, item, x, y) {
        menuTarget = { section: section, item: item, x: x, y: y };
        contextMenu.open(x, y, herdrEntries(section, item));
    }
    function herdrEntries(section, item) {
        let entries = [];
        if (section === "tabs")
            entries = [{ id: "rename-tab", label: Aeroport.tr("Rename Tab…") }, { id: "new-tab", label: Aeroport.tr("New Tab") },
                       { separator: true }, { id: "close-tab", label: Aeroport.tr("Close Tab") }];
        else if (section === "workspaces") {
            entries = [{ id: "rename-workspace", label: Aeroport.tr("Rename Workspace…") }, { separator: true },
                       { id: "new-worktree", label: Aeroport.tr("New Worktree…"), enabled: item.repo === true },
                       { id: "open-worktree", label: Aeroport.tr("Open Worktree…"), enabled: item.repo === true }];
            if (item.linked)
                entries.push({ id: "remove-worktree", label: Aeroport.tr("Delete Worktree Checkout…") });
            entries.push({ separator: true });
            if (item.group && !item.linked)
                entries.push({ id: "close-group", label: Aeroport.tr("Close Group…") });
            entries.push({ id: "close-workspace", label: Aeroport.tr("Close Workspace") });
        } else if (section === "panes" || section === "agents") {
            if (section === "agents")
                entries = [{ id: "rename-agent", label: Aeroport.tr("Rename Agent…") }, { id: "show-agent", label: Aeroport.tr("Show Agent") }, { separator: true }];
            entries = entries.concat([{ id: "rename-pane", label: Aeroport.tr("Rename Pane…") }, { id: "clear-pane-name", label: Aeroport.tr("Clear Pane Name") },
                       { separator: true }, { id: "swap-pane", label: Aeroport.tr("Swap with Focused Pane"), enabled: section === "panes" && !item.focused },
                       { id: "split-right", label: Aeroport.tr("Split Right") }, { id: "split-down", label: Aeroport.tr("Split Down") },
                       { separator: true }, { id: "close-pane", label: Aeroport.tr("Close Pane") }]);
        }
        return entries;
    }
    // The focused pane of the tab of a pane (swap)
    function focusedPaneOf(paneId) {
        for (const t of modeState ? modeState.tabs : [])
            if (t.panes.some(p => p.id === paneId))
                return t.pane;
        return "";
    }
    function herdrMenuAction(id) {
        const m = menuTarget;
        if (!m)
            return;
        const it = m.item || {};
        const ask = (title, text, done) => namePrompt.open(m.x, m.y, 240, title, text, done);
        if (id === "rename-tab") ask(Aeroport.tr("Name of the tab"), it.label, v => modeAct({ op: "rename-tab", id: it.id, label: v }));
        else if (id === "new-tab") modeAct({ op: "new-tab" });
        else if (id === "close-tab") modeAct({ op: "close-tab", id: it.id });
        else if (id === "rename-workspace") ask(Aeroport.tr("Name of the workspace"), it.label, v => modeAct({ op: "rename", section: "workspaces", id: it.id, label: v }));
        else if (id === "new-worktree") ask(Aeroport.tr("Branch of the new worktree"), "", v => modeAct({ op: "new-worktree", id: it.id, label: v }));
        else if (id === "open-worktree") modeAct({ op: "worktrees", id: it.id });
        else if (id === "remove-worktree") confirm(Aeroport.tr("Delete the checkout of %1?").replace("%1", it.label), Aeroport.tr("Delete"), () => modeAct({ op: "remove-worktree", id: it.id }));
        else if (id === "close-group") confirm(Aeroport.tr("Close %1 and its worktrees?").replace("%1", it.label), Aeroport.tr("Close"), () => modeAct({ op: "close", section: "workspaces", id: it.id, group: true }));
        else if (id === "close-workspace") modeAct({ op: "close", section: "workspaces", id: it.id });
        else if (id === "rename-agent") ask(Aeroport.tr("Name of the agent"), it.label, v => modeAct({ op: "rename", section: "agents", id: it.id, label: v }));
        else if (id === "show-agent") modeAct({ op: "select", section: "agents", id: it.id });
        else if (id === "rename-pane") ask(Aeroport.tr("Name of the pane"), it.label, v => modeAct({ op: "rename", section: "panes", id: it.id, label: v }));
        else if (id === "clear-pane-name") modeAct({ op: "rename", section: "panes", id: it.id });
        else if (id === "swap-pane") modeAct({ op: "swap", id: it.id, with: focusedPaneOf(it.id) });
        else if (id === "split-right" || id === "split-down") modeAct({ op: "split", id: it.id, direction: id === "split-right" ? "right" : "down" });
        else if (id === "close-pane") modeAct({ op: "close", section: "panes", id: it.id });
        else if (id.startsWith("worktree:")) modeAct({ op: "open-worktree", id: m.item.id, path: id.slice(9) });
        else if (id.startsWith("herdrkey:")) herdrKey(id.slice(9));
        else if (id.startsWith("space:")) modeAct({ op: "select", section: "workspaces", id: id.slice(6) });
    }
    Connections {
        target: modeClient
        function onReply(reply) {
            const r = JSON.parse(reply);
            if (r.op === "error")
                win.showError(r.message);
            else if (r.op === "worktrees" && win.menuTarget) {
                const items = (r.items || []).map(w => ({ id: "worktree:" + w.path, label: (w.branch || w.label) + (w.open_workspace_id ? " ·" : ""), enabled: true }));
                contextMenu.open(win.menuTarget.x, win.menuTarget.y, items.length ? items : [{ id: "", label: Aeroport.tr("No other worktree"), enabled: false }]);
            }
        }
    }
    // herdr's key bindings (its config's [keys], prefix Ctrl+B by default) in herdr's tabs: Aéroport shows herdr's panes
    // without herdr's client, so it answers them itself. Read when the mode starts and on reload_config.
    property var herdrKeys: []
    Connections {
        target: modeClient
        function onKindChanged() {
            win.herdrKeys = modeClient.kind === "herdr" ? JSON.parse(modeClient.keysJson()) : [];
            win.herdrCommands = modeClient.kind === "herdr" ? JSON.parse(modeClient.commandsJson()) : [];
        }
    }
    Instantiator {
        model: win.herdrKeys
        delegate: Shortcut {
            required property var modelData
            sequences: modelData.keys
            enabled: win.tab !== null && win.tab.modeTab !== "" && !contextMenu.visible && !namePrompt.visible && win.popup === null && !win.resizing
            onActivated: win.herdrKey(modelData.action)
        }
    }
    function modeSection(key) {
        const sec = modeState ? modeState.sections.find(x => x.key === key) : null;
        return sec ? sec.items : [];
    }
    function herdrKey(name) {
        const v = tab;
        if (!v || v.modeTab === "" || !modeState)
            return;
        const parts = name.split(":");
        const action = parts[0], n = parseInt(parts[1] || "0");
        const p = stack.mapToItem(null, FiliTheme.margin, FiliTheme.space4);
        const herdrTabs = tabs.filter(t => t.modeTab !== "");
        const here = herdrTabs.indexOf(v);
        const spaces = modeSection("workspaces"), agents = modeSection("agents");
        const space = spaces.find(w => w.active) || null;
        const pane = herdrPane(v);
        // An entry of a context menu, on an item, at the top left of the terminal
        const menuOn = (section, item, id) => { if (item) { menuTarget = { section: section, item: item, x: p.x, y: p.y }; herdrMenuAction(id) } };
        const showTab = t => { if (t) select(tabs.indexOf(t)) };
        const showSpace = w => { if (w) modeAct({ op: "select", section: "workspaces", id: w.id }) };
        const showAgent = a => { if (a) modeAct({ op: "select", section: "agents", id: a.id }) };
        const stepIn = (list, i, d) => list.length ? list[(i + d + list.length) % list.length] : null;
        if (action === "settings") Qt.openUrlExternally("file://" + modeClient.configPath());
        else if (action === "detach") win.askDetach();
        else if (action === "reload_config") { modeAct({ op: "reload-config" }); herdrKeys = JSON.parse(modeClient.keysJson()); herdrCommands = JSON.parse(modeClient.commandsJson()) }
        else if (action === "open_notification_target") showAgent(agents.find(a => a.status === "blocked") || agents.find(a => a.status === "done"));
        else if (action === "workspace_picker" || action === "goto") {
            menuTarget = { section: "picker", item: null, x: p.x, y: p.y };
            contextMenu.open(p.x, p.y, spaces.map(w => ({ id: "space:" + w.id, label: (w.indent ? "    " : "") + w.label, checked: w.active })));
        }
        else if (action === "new_workspace") modeAct({ op: "new", section: "workspaces" });
        else if (action === "new_worktree") menuOn("workspaces", space, "new-worktree");
        else if (action === "open_worktree") menuOn("workspaces", space, "open-worktree");
        else if (action === "remove_worktree") menuOn("workspaces", space && space.linked ? space : null, "remove-worktree");
        else if (action === "rename_workspace") menuOn("workspaces", space, "rename-workspace");
        else if (action === "close_workspace") menuOn("workspaces", space, "close-workspace");
        else if (action === "previous_workspace" || action === "next_workspace") showSpace(stepIn(spaces, spaces.indexOf(space), action === "next_workspace" ? 1 : -1));
        else if (action === "switch_workspace") showSpace(spaces[n - 1]);
        else if (action === "previous_agent" || action === "next_agent") showAgent(stepIn(agents, agents.findIndex(a => a.active), action === "next_agent" ? 1 : -1));
        else if (action === "focus_agent") showAgent(agents[n - 1]);
        else if (action === "new_tab") modeAct({ op: "new-tab" });
        else if (action === "rename_tab") menuOn("tabs", { id: v.modeTab, label: v.modeLabel }, "rename-tab");
        else if (action === "previous_tab" || action === "next_tab") showTab(stepIn(herdrTabs, here, action === "next_tab" ? 1 : -1));
        else if (action === "move_tab_previous" || action === "move_tab_next") {
            const to = here + (action === "move_tab_next" ? 1 : -1);
            if (to >= 0 && to < herdrTabs.length) modeAct({ op: "move-tab", id: v.modeTab, index: to });
        }
        else if (action === "switch_tab") showTab(herdrTabs[n - 1]);
        else if (action === "close_tab") modeAct({ op: "close-tab", id: v.modeTab });
        else if (action === "rename_pane") menuOn("panes", pane, "rename-pane");
        else if (action === "cycle_pane_next") v.cycle(1);
        else if (action === "cycle_pane_previous" || action === "last_pane") v.cycle(-1);
        else if (action.startsWith("focus_pane_")) paneAction("focus-" + action.slice(11));
        else if (action.startsWith("resize_pane_")) paneAction("resize-" + action.slice(12));
        else if (action === "zoom") paneAction("zoom");
        else if (action === "split_vertical") split("right");
        else if (action === "split_horizontal") split("down");
        else if (action === "close_pane") closePane(view, true);
        else if (action.startsWith("swap_pane_")) swapPane(action.slice(10));
        else if (action === "resize_mode") resizing = true;
        else if (action === "edit_scrollback") { if (pane) modeAct({ op: "edit-scrollback", id: pane.id }) }
        else if (action === "clear_pane") { if (pane) modeAct({ op: "clear", id: pane.id }) }
        else if (action === "help") herdrHelp(p);
        else if (action === "command") runCommand(herdrCommands[n], pane, space);
        else if (action === "toggle_sidebar") toggleSidebar();
    }
    // herdr's custom commands ([[keys.command]] of its config): shell in the background, pane beside (in herdr), popup over
    // the tab (here)
    property var herdrCommands: []
    function runCommand(c, pane, space) {
        if (!c)
            return;
        const cwd = view ? view.cwd : "";
        const paneId = pane ? pane.id : "", ws = space ? space.id : "";
        const type = c.type || "popup";
        if (type === "shell")
            modeClient.runShell(c.command, cwd, paneId, ws);
        else if (type === "pane") {
            if (pane) modeAct({ op: "run-pane", id: pane.id, command: c.command });
        } else
            popup = { command: modeClient.commandLine(c.command, paneId, ws), cwd: cwd, width: c.width || "80%", height: c.height || "80%" };
    }
    // A popup of herdr: a terminal over the tab until its command ends
    property var popup: null
    function closePopup() {
        popup = null;
        refocus();
    }
    // Resize mode of herdr (prefix+r): arrows or h j k l move the active pane's dividers until Esc or Enter
    property bool resizing: false
    onCurrentChanged: resizing = false
    // Help of herdr (prefix+?): its bindings, by family, each runnable from the menu
    function herdrHelp(p) {
        const groups = [["Workspaces", /workspace|worktree|goto/], ["Tabs", /tab/], ["Panes", /pane|split|zoom|resize|scrollback/], ["Agents", /agent|notification/], ["Commands", /^command:/]];
        const label = k => {
            if (k.action.startsWith("command:")) {
                const c = herdrCommands[parseInt(k.action.slice(8))];
                return c ? (c.description || c.command) : k.action;
            }
            const t = k.action.replace(/:(\d)$/, " $1").replace(/_/g, " ");
            return t.charAt(0).toUpperCase() + t.slice(1);
        };
        const used = new Set();
        const entries = [];
        for (const [title, re] of groups.concat([["Other", /./]])) {
            const items = herdrKeys.filter(k => !used.has(k.action) && re.test(k.action) && k.action !== "help");
            items.forEach(k => used.add(k.action));
            if (items.length)
                entries.push({ id: "", label: Aeroport.tr(title), children: items.map(k => ({ id: "herdrkey:" + k.action, label: label(k), hint: k.keys[0] })) });
        }
        menuTarget = { section: "help", item: null, x: p.x, y: p.y };
        contextMenu.open(p.x, p.y, entries);
    }

    // A question in the footer before a close or a delete (Cancel, then the action), as the HIG's inline confirmation
    property var asking: null
    function confirm(text, action, done) {
        asking = { text: text, action: action, done: done };
    }
    // The question answered from the keyboard: Enter for its action (the default button), Escape cancels
    function answer(go) {
        const a = asking;
        asking = null;
        if (go && a)
            a.done();
        refocus();
    }
    Shortcut { sequences: ["Return", "Enter"]; enabled: win.asking !== null && win.asking.detach !== true; onActivated: win.answer(true) }
    Shortcut { sequence: "Esc"; enabled: !win.resizing && (win.asking !== null || win.error !== ""); onActivated: { win.error = ""; win.answer(false) } }
    // Resize mode: the keys of herdr's resize mode, the footer says how to leave it
    Shortcut { sequences: ["Left", "H"]; enabled: win.resizing; onActivated: win.paneAction("resize-left") }
    Shortcut { sequences: ["Right", "L"]; enabled: win.resizing; onActivated: win.paneAction("resize-right") }
    Shortcut { sequences: ["Up", "K"]; enabled: win.resizing; onActivated: win.paneAction("resize-up") }
    Shortcut { sequences: ["Down", "J"]; enabled: win.resizing; onActivated: win.paneAction("resize-down") }
    Shortcut { sequences: ["Esc", "Return", "Enter", "Q"]; enabled: win.resizing; onActivated: win.resizing = false }
    // An error of herdr, in the footer for a few seconds
    property string error: ""
    function showError(text) {
        error = text;
        errorTimer.restart();
    }
    Timer { id: errorTimer; interval: 6000; onTriggered: win.error = "" }

    // Context for the assistant (Mod+Y): the terminal of the active window, a moment after each change
    Timer {
        id: contextTimer
        interval: 150
        onTriggered: if (win.active && win.view) Aeroport.publishContext(win.view.contextJson(), 0)
    }
    onActiveChanged: { contextTimer.restart(); if (active) attentionText = ""; }
    // Another pane takes the keyboard: the resize mode ends (its keys would be taken from that pane's program)
    onViewChanged: { contextTimer.restart(); resizing = false; if (searching && view !== searchView) closeSearch() }
    Connections {
        target: win.view
        function onBlocksRevisionChanged() { contextTimer.restart() }
        function onCwdChanged() { contextTimer.restart() }
    }

    // Search in the history (Ctrl+Shift+F): the bar at the top right of the terminal, the matches are lit in the grid
    property bool searching: false
    // The terminal searched (the bar acts on it; another pane or tab ends the search)
    property var searchView: null
    function openSearch() {
        searching = true;
        searchView = view;
        searchField.forceActiveFocus();
        searchField.selectAll();
        if (view && searchField.text !== "")
            view.search(searchField.text);
    }
    function closeSearch() {
        searching = false;
        searchField.text = "";
        if (searchView)
            searchView.searchClose();
        searchView = null;
        refocus();
    }

    function refocus() {
        if (popupLoader.item)
            popupLoader.item.forceActiveFocus();
        else if (view && !aboutCard.visible && !windowPanel.visible && !contextMenu.visible && !namePrompt.visible)
            view.forceActiveFocus();
    }

    // Commands of the fili-bar menu (fili-term ctl action NAME), for the active window
    function run(name) {
        const v = win.view;
        if (name === "about") aboutCard.show();
        // In herdr's tabs, a new tab of herdr
        else if (name === "new-tab") { if (win.tab && win.tab.modeTab !== "" && modeState) modeAct({ op: "new-tab" }); else win.addTab(0, v ? v.cwd : win.cwd, []) }
        else if (name === "new-window") Instance.newWindow(v ? v.cwd : win.cwd);
        else if (name === "close-tab") { if (win.tab) win.closeTab(win.tab, true) }
        else if (name === "close-pane") { if (v) win.closePane(v, true) }
        else if (name === "split-right") win.split("right");
        else if (name === "split-down") win.split("down");
        else if (name === "zoom-pane") win.paneAction("zoom");
        else if (name === "context-menu") { if (v) win.paneMenu(v, FiliTheme.space4, FiliTheme.space4) }
        else if (name === "rename-pane") win.renamePane();
        else if (name === "resize-mode") win.resizeMode();
        else if (name === "edit-scrollback") win.editScrollback();
        else if (name === "next-agent") win.nextAgent();
        else if (name === "commands") win.commandPicker();
        else if (name === "machines") win.machinePicker();
        else if (name === "toggle-journal") win.toggleJournal();
        else if (name === "broadcast") win.toggleBroadcast();
        else if (name === "new-worktree") { if (v && win.tab && win.tab.modeTab === "") { const p = stack.mapToItem(null, FiliTheme.margin, FiliTheme.space4); win.worktreeNew(p.x, p.y, v.cwd, win.tab.workspace) } }
        else if (name.startsWith("focus-") || name.startsWith("resize-")) win.paneAction(name);
        else if (name === "close-window") win.close();
        else if (name.startsWith("tab-")) { const row = win.rowTabs, n = parseInt(name.slice(4)); const t = row[n === 9 ? row.length - 1 : n - 1]; if (t) win.select(win.tabs.indexOf(t)) }
        else if (name === "next-workspace") win.stepWorkspace(1);
        else if (name === "previous-workspace") win.stepWorkspace(-1);
        else if (name === "new-workspace") win.newWorkspace();
        else if (name === "next-tab") win.step(1);
        else if (name === "previous-tab") win.step(-1);
        else if (name === "zoom-in") win.zoom(1);
        else if (name === "zoom-out") win.zoom(-1);
        else if (name === "zoom-reset") win.zoom(0);
        else if (name === "show-in-files") Aeroport.showInFiles(v ? v.cwd : win.cwd);
        else if (name === "window-actions") windowPanel.visible ? windowPanel.close() : windowPanel.open();
        else if (name === "toggle-window-buttons") win.toggleWindowButtons();
        else if (name === "toggle-sidebar") win.toggleSidebar();
        else if (name === "debug") debug.open = !debug.open;
        else if (name === "attention") win.attend("");
        else if (name === "attention-clear") win.attentionText = "";
        else if (v) {
            if (name === "copy") v.copy();
            else if (name === "paste") v.paste();
            else if (name === "paste-one-line") v.pasteOneLine();
            else if (name === "page-up") v.scrollPage(-1);
            else if (name === "page-down") v.scrollPage(1);
            else if (name === "scroll-top") v.scrollPage(-2);
            else if (name === "scroll-bottom") v.scrollPage(2);
            else if (name === "previous-command") v.jumpBlock(-1);
            else if (name === "next-command") v.jumpBlock(1);
            else if (name === "copy-last-output") v.copyBlock(v.lastBlock(), 0);
            else if (name === "copy-last-command") v.copyCommand(v.lastBlock());
            else if (name === "ask-lia") win.askLia(v.lastBlock());
            else if (name === "edit-output") v.editBlock(v.lastBlock());
            else if (name === "find") win.openSearch();
            else if (name === "integrate") win.integrate();
            else if (name === "find-next") { if (v.searchActive) v.searchStep(1); else win.openSearch() }
            else if (name === "find-previous") { if (v.searchActive) v.searchStep(-1); else win.openSearch() }
        }
    }

    // The layout of this window as JSON for the next run (windows.json), "" when it is not worth keeping: a window that
    // runs a command (a script's) or has only herdr's tabs (herdr restores itself; only the mode is noted)
    function layoutJson() {
        if (command.length > 0)
            return "";
        const out = [];
        let shown = 0;
        for (const t of tabs) {
            if (t.modeTab !== "" || !t.root)
                continue;
            if (t === tab)
                shown = out.length;
            out.push({ workspace: t.workspace, tree: t.describe(t.root) });
        }
        const mode = modeState !== null && modeClient.host === "" ? modeClient.kind : "";
        if (out.length === 0 && mode === "")
            return "";
        return JSON.stringify({ current: shown, names: workspaceNames, mode: mode, tabs: out });
    }
    // A window of the last run (the JSON of layoutJson) and the sessions the daemon still has
    property string restore: ""
    property var restoreLive: []
    function restoreLayout() {
        let saved = {};
        try { saved = JSON.parse(restore) } catch (e) { saved = {} }
        workspaceNames = saved.names || {};
        for (const d of saved.tabs || []) {
            const t = newTab({ workspace: d.workspace || Aeroport.projectRoot("") });
            t.restoreTree(d.tree, restoreLive);
            tabs = tabs.concat([t]);
        }
        if (tabs.length > 0)
            select(Math.max(0, Math.min(saved.current || 0, tabs.length - 1)));
        if (saved.mode)
            startMode(saved.mode, null);
        else if (tabs.length === 0)
            addTab(0, cwd, []);
    }
    // `fili-term mode herdr`: the window opens on herdr's tabs only
    property string initialMode: ""
    Component.onCompleted: { modeClient.refreshMachines(); restore !== "" ? restoreLayout() : initialMode !== "" ? startMode(initialMode, null) : addTab(attachId, cwd, command) }
    signal closed()
    // Layout of the panes that keep a running agent or command after the window closed ("" when none): the daemon holds
    // their sessions, the next bare `fili-term` brings them back
    property string keptLayout: ""
    onClosing: {
        const kept = [];
        for (const t of tabs) {
            const keep = command.length === 0 && t.modeTab === "" && t.root;
            const tree = keep ? t.describeKept(t.root) : null;
            if (tree)
                kept.push({ workspace: t.workspace, tree: tree });
            keep ? t.closeIdle() : t.closeAll();
        }
        keptLayout = kept.length > 0 ? JSON.stringify({ current: 0, names: workspaceNames, mode: "", tabs: kept }) : "";
        win.closed();
        win.destroy();
    }

    Component {
        id: termComponent
        TerminalView {
            id: term
            // The tab (Tab.qml) whose tree holds this pane
            property var paneTab: null
            // In a tab of herdr: the terminal of herdr attached here and its pane
            property string modeTerminal: ""
            property string modePane: ""
            // The user said "Not Now" to the offer, or went back to herdr's interface: not integrated again while the
            // program stays in the foreground (a launcher before it, `env`, does not count)
            property string declined: ""
            property bool declinedSeen: false
            // Name given to the pane (Rename Pane…), shown at its top right when the tab has several
            property string paneName: ""
            // Width of the journal margin at its left (set by Tab.layout)
            property real inset: 0
            // The grid is as wide as the pane again for a program on the alternate screen, and back
            onAltScreenChanged: if (paneTab) paneTab.layout()
            onScrollbackReady: argv => win.openScrollback(term, argv)
            onTyped: (text, paste) => win.broadcastTyped(term, text, paste)
            // An agent waits for you or finished while nobody looks at its pane: a notification (a click shows the pane)
            onAgentStateChanged: {
                if ((agentState !== "blocked" && agentState !== "done") || win.watchedPane(term) || !term.paneTab || term.paneTab.modeTab !== "")
                    return;
                if (term.paneTab !== win.tab)
                    term.paneTab.unseen = true;
                const who = agent.charAt(0).toUpperCase() + agent.slice(1);
                const where = term.paneName !== "" ? term.paneName : win.tabTitle(term.paneTab);
                Aeroport.notifyThen(agentState === "blocked" ? Aeroport.tr("%1 is waiting for you").replace("%1", who) : Aeroport.tr("%1 finished").replace("%1", who),
                                    where, "show-session\t" + term.sessionId);
            }
            onForegroundChanged: {
                const kind = win.modeKind(foreground);
                if (kind !== "" && kind === declined)
                    declinedSeen = true;
                else if (kind === "" && declinedSeen) {
                    declined = "";
                    declinedSeen = false;
                } else if (win.integrable(term) !== "" && win.modePolicies[kind] === "auto" && declined !== kind)
                    win.startMode(kind, term);
            }
            onActiveFocusChanged: if (activeFocus && paneTab) paneTab.setActive(term)
            onContextRequested: (x, y) => win.paneMenu(term, x, y)
            fontFamily: FiliTheme.mono
            fontPixelSize: win.fontSize
            padding: win.settings.padding
            lineSpacing: win.settings.line_spacing
            colors: win.terminalColors
            onExited: {
                if (term.modeTerminal !== "" && modeClient.state !== "")
                    win.reattach(term);
                else if (!(win.hold && term.command.length > 0))
                    win.closePane(term, false);
            }
            onBell: win.alert(0)
            // A long command ended while nobody watches this terminal: a notification with its result
            onCommandFinished: (command, exit, duration) => {
                const after = win.settings.notify_after;
                const watched = term.paneTab === win.tab && term.visible;
                if (term.paneTab !== win.tab) { term.paneTab.unseen = true; term.paneTab.lastExit = exit }
                if (after <= 0 || duration < after * 1000 || (win.active && watched))
                    return;
                const text = command.trim().replace(/\s+/g, " ");
                Aeroport.notify(exit === 0 ? Aeroport.tr("Command finished") : Aeroport.tr("Command failed (status %1)").replace("%1", exit),
                                (text.length > 100 ? text.slice(0, 100) + "…" : text) + " · " + Aeroport.duration(duration));
            }
        }
    }

    Component {
        id: tabComponent
        Tab {
            anchors.fill: parent
            maker: termComponent
            journal: win.journalOn && !Aeroport.sober()
            onUserFocused: v => win.paneFocused(v)
        }
    }

    // Header: title of the shell (what it runs), new tab, window buttons
    Rectangle {
        id: toolbar
        width: parent.width
        visible: win.headerShown
        height: win.headerShown ? FiliTheme.toolbarHeight : 0
        color: win.attending ? FiliTheme.accentColor : FiliTheme.background
        MouseArea { anchors.fill: parent; z: -1; enabled: win.attending; onClicked: win.attentionText = "" }
        Text {
            anchors { left: parent.left; leftMargin: FiliTheme.margin; right: tools.left; rightMargin: FiliTheme.space3; verticalCenter: parent.verticalCenter }
            text: win.tabTitle(win.tab)
            elide: Text.ElideRight
            font.family: FiliTheme.font
            font.pixelSize: FiliTheme.size
            font.weight: FiliTheme.weightAccent
            color: win.attending ? win.onAccent : FiliTheme.text
        }
        // Where the search field starts: at the left of the window buttons (the field and its two arrows)
        readonly property real windowEdge: liaButton.visible ? liaButton.x : win.windowButtons ? windowButton.x : width - FiliTheme.margin
        readonly property real searchLeft: windowEdge - FiliTheme.space3 - searchNav.width - FiliTheme.space1 - 200
        // The tools, left of the search field: as many buttons as the window has room for (win.headerActions), More for
        // those that did not fit, and the new tab button. Each is also a key and an entry of the bar menu: the header
        // can be hidden
        Row {
            id: tools
            x: toolbar.searchLeft - FiliTheme.space3 - width
            anchors.verticalCenter: parent.verticalCenter
            spacing: FiliTheme.space1
            Repeater {
                model: win.headerActions
                delegate: FiliIconButton {
                    required property var modelData
                    visible: win.headerVisible.indexOf(modelData.id) >= 0
                    name: modelData.icon
                    tip: Aeroport.tr(modelData.label)
                    hint: win.keyHint(modelData.act)
                    accented: win.attending
                    ink: win.onAccent
                    toggled: win.headerOn(modelData)
                    enabledState: win.headerEnabled(modelData)
                    onClicked: win.run(modelData.act)
                }
            }
            FiliIconButton {
                id: moreButton
                visible: win.headerVisible.length < win.headerActions.length
                name: "more"
                accented: win.attending
                ink: win.onAccent
                tip: Aeroport.tr("More")
                onClicked: { const p = moreButton.mapToItem(null, 0, moreButton.height + FiliTheme.space1); win.moreMenu(p.x, p.y) }
            }
            FiliIconButton { name: "plus"; accented: win.attending; ink: win.onAccent; tip: Aeroport.tr("New Tab"); hint: win.keyHint("new-tab"); onClicked: win.run("new-tab") }
        }
        // Window buttons at the far right: close, and the panel of window actions (niri)
        Rectangle {
            id: closeButton
            visible: win.windowButtons
            anchors { right: parent.right; rightMargin: (toolbar.height - height) / 2; verticalCenter: parent.verticalCenter }
            width: 28
            height: 24
            radius: FiliTheme.radiusControl
            color: closeArea.pressed ? FiliTheme.danger : closeArea.containsMouse ? FiliTheme.alpha(FiliTheme.danger, 0.75) : "transparent"
            WindowGlyph {
                anchors.centerIn: parent
                kind: "close"
                width: 16
                height: 16
                color: closeArea.containsMouse ? "#ffffff" : win.attending ? win.onAccent : FiliTheme.text
            }
            MouseArea { id: closeArea; anchors.fill: parent; hoverEnabled: true; onClicked: win.close() }
            Accessible.role: Accessible.Button
            Accessible.name: Aeroport.tr("Close window")
        }
        FiliWindowButton {
            id: windowButton
            visible: win.windowButtons
            panel: windowPanel
            anchors { right: closeButton.left; rightMargin: FiliTheme.space1; verticalCenter: parent.verticalCenter }
            ink: win.attending ? win.onAccent : FiliTheme.text
            hoverColor: win.attending ? win.tintHover : FiliTheme.hoverFill
        }
        // Ask Lia about this application (the failed-command button of a block asks about the command instead)
        FiliLiaButton {
            id: liaButton
            visible: Aeroport.liaAvailable()
            anchors { right: win.windowButtons ? windowButton.left : parent.right; rightMargin: win.windowButtons ? FiliTheme.space1 : FiliTheme.margin; verticalCenter: parent.verticalCenter }
            ink: win.attending ? win.onAccent : FiliTheme.text
        }
    }
    Rectangle {
        id: toolbarLine
        anchors.top: toolbar.bottom
        width: parent.width
        visible: win.headerShown
        height: win.headerShown ? FiliTheme.borderWidth : 0
        color: FiliTheme.divider
    }

    // Tabs, from two: one per shell of the window, the kit's tab row (move, close, detach). Each item shows what the tab does:
    // a spinner while a command runs, a check or a cross when one ended while the tab was not shown, a bell when an agent waits
    function tabItem(t) {
        const pane = t.active;
        const running = pane ? (pane.blocksRevision, pane.runningCommand()) : "";
        // An agent's state first (Claude Code at its prompt is no running command)
        const agentState = t.modeTab !== "" ? t.modeStatus : agentStateOf(t);
        const hasAgent = t.modeTab === "" && t.leaves.some(v => v.agent !== "");
        const state = agentState === "working" ? "running" : agentState === "blocked" ? "waiting" : agentState === "done" ? "ok"
            : t.modeTab !== "" || hasAgent ? "" : running !== "" ? "running" : t.unseen ? (t.lastExit === 0 ? "ok" : "failed") : "";
        return {
            label: running !== "" && t.modeTab === "" && t.name === "" ? running : tabTitle(t),
            icon: state === "running" ? "refresh" : state === "ok" ? "check" : state === "waiting" ? "bell" : state === "failed" ? "x" : "",
            iconColor: (state === "failed" ? FiliTheme.danger : state === "waiting" ? FiliTheme.warning : state === "running" ? FiliTheme.accentColor : FiliTheme.textSecondary).toString(),
            spin: state === "running"
        };
    }
    // The model of the row follows the tabs; it is replaced only when something shown changed (a new model rebuilds the row)
    property var rowItems: []
    readonly property var rowItemsNow: rowTabs.map(t => tabItem(t))
    onRowItemsNowChanged: if (JSON.stringify(rowItemsNow) !== JSON.stringify(rowItems)) rowItems = rowItemsNow
    FiliTabBar {
        id: tabRow
        visible: win.rowTabs.length > 1 || win.modeState !== null
        anchors { left: parent.left; right: parent.right; top: toolbarLine.bottom }
        height: visible ? FiliTheme.tabBarHeight : 0
        model: win.rowItems
        currentIndex: win.rowTabs.indexOf(win.tab)
        onTabClicked: index => win.select(win.tabs.indexOf(win.rowTabs[index]))
        onCloseRequested: index => win.closeTab(win.rowTabs[index], true)
        onReordered: (from, to) => win.moveTab(from, to)
        onDetachRequested: index => win.detachTab(win.rowTabs[index])
        // + after the last tab; a tab let go over the panes of another joins it as a split
        addable: true
        onAddRequested: win.run("new-tab")
        dropInto: (index, x, y) => win.tabDropInto(index, x, y)
        onTabDragMoved: (index, x, y) => win.dropAt = win.tabDropAt(index, x, y)
        onTabDragEnded: win.dropAt = null
        onContextRequested: (index, x, y) => {
            const t = win.rowTabs[index];
            // herdr's tab menu on a tab of herdr
            if (t.modeTab !== "")
                win.herdrMenu("tabs", { id: t.modeTab, label: t.modeLabel }, x, y);
            else
                win.nativeTabMenu(t, x, y);
        }
    }

    // Sidebar of herdr: workspaces, agents, the panes of the tab shown
    Sidebar {
        id: sidebar
        visible: win.sidebarShown
        anchors { left: parent.left; top: tabRow.visible ? tabRow.bottom : toolbarLine.bottom; bottom: debug.top }
        width: visible ? FiliTheme.sidebarWidth : 0
        mode: win.sidebarModel
        canLeave: win.modeState !== null
        onActivated: (section, id) => {
            if (section === "machines")
                win.switchMachine(id);
            else if (win.modeState)
                win.modeAct({ op: "select", section: section, id: id });
            else
                win.nativeActivate(section, id);
            win.refocus();
        }
        onAdded: section => { if (win.modeState) win.modeAct({ op: "new", section: section }); else win.newWorkspace(); win.refocus() }
        onContextRequested: (section, item, x, y) => { if (section === "machines") return; if (win.modeState) win.herdrMenu(section, item, x, y); else win.nativeSidebarMenu(section, item, x, y) }
        onChoiceClicked: section => { if (section === "agents") win.toggleAgentsSort() }
        onLeave: { win.leaveMode(); win.refocus() }
    }

    // The terminals of the window, one shown
    Item {
        id: stack
        anchors { left: sidebar.right; right: parent.right; top: tabRow.visible ? tabRow.bottom : toolbarLine.bottom; bottom: debug.top }
    }

    // Search in the history: in the header, the look of the kit's search field (fili-ui 0.9: 30 high, radius 8, a magnifier,
    // no frame until it has the focus, tinted while a search is applied); without a header it appears over the top right of
    // the terminal while it is used. Counter inside, Enter / Shift+Enter move
    Rectangle {
        id: searchBar
        readonly property bool inHeader: win.headerShown
        visible: inHeader || win.searching
        x: inHeader ? toolbar.x + toolbar.searchLeft : stack.x + stack.width - width - searchNav.width - FiliTheme.space4 - 12 - FiliTheme.space1
        y: inHeader ? (toolbar.height - height) / 2 : stack.y + FiliTheme.space3
        z: 60
        width: inHeader ? 200 : 240
        height: 30
        radius: 8
        readonly property bool tinted: win.attending && inHeader
        readonly property bool applied: searchField.text !== "" && win.view !== null && win.view.searchActive
        color: tinted ? win.tintSurface : applied ? FiliTheme.alpha(FiliTheme.accentColor, 0.14) : FiliTheme.surface
        // Floating over the terminal it keeps a frame; in the header only while focused or applied
        border.width: !inHeader || searchField.activeFocus || applied || tinted ? FiliTheme.borderWidth : 0
        border.color: tinted ? (searchField.activeFocus ? win.onAccent : win.tintBorder) : searchField.activeFocus || applied ? FiliTheme.accentColor : FiliTheme.border
        readonly property bool none: win.view !== null && win.view.searchActive && win.view.searchCount === 0
        FiliIcon {
            id: lens
            anchors { left: parent.left; leftMargin: FiliTheme.space2 + 2; verticalCenter: parent.verticalCenter }
            name: "search"
            size: 15
            color: searchBar.tinted ? FiliTheme.alpha(win.onAccent, 0.7) : searchField.activeFocus || searchBar.applied ? FiliTheme.textSecondary : FiliTheme.muted
            MouseArea { anchors { fill: parent; margins: -6 } onClicked: searchField.forceActiveFocus() }
        }
        Text {
            anchors { left: lens.right; leftMargin: FiliTheme.space2; verticalCenter: parent.verticalCenter }
            visible: searchField.text === ""
            text: Aeroport.tr("Search")
            font.family: FiliTheme.font
            font.pixelSize: FiliTheme.size
            color: searchBar.tinted ? FiliTheme.alpha(win.onAccent, 0.6) : FiliTheme.muted
        }
        TextInput {
            id: searchField
            anchors { left: lens.right; leftMargin: FiliTheme.space2; right: counter.visible ? counter.left : clear.visible ? clear.left : parent.right; rightMargin: FiliTheme.space2; verticalCenter: parent.verticalCenter }
            clip: true
            selectByMouse: true
            font.family: FiliTheme.font
            font.pixelSize: FiliTheme.size
            color: searchBar.tinted ? win.onAccent : FiliTheme.text
            selectionColor: FiliTheme.selectionText
            selectedTextColor: FiliTheme.text
            Accessible.name: Aeroport.tr("Find in History")
            onTextChanged: if (win.view) win.view.search(text)
            onActiveFocusChanged: {
                if (activeFocus)
                    win.searching = true;
                else if (text === "")
                    win.searching = false;
            }
            Keys.onPressed: e => {
                if (e.key === Qt.Key_Return || e.key === Qt.Key_Enter) {
                    if (win.view) win.view.searchStep(e.modifiers & Qt.ShiftModifier ? -1 : 1);
                    e.accepted = true;
                } else if (e.key === Qt.Key_Escape) {
                    win.closeSearch();
                    e.accepted = true;
                }
            }
        }
        Text {
            id: counter
            anchors { right: clear.visible ? clear.left : parent.right; rightMargin: FiliTheme.space2; verticalCenter: parent.verticalCenter }
            visible: searchField.text !== "" && win.view !== null && win.view.searchActive
            text: searchBar.none ? Aeroport.tr("No results") : Aeroport.tr("%1 of %2").replace("%1", win.view ? win.view.searchPosition : 0).replace("%2", win.view ? win.view.searchCount : 0)
            font.family: FiliTheme.font
            font.pixelSize: FiliTheme.sizeSmall
            color: searchBar.none ? FiliTheme.danger : FiliTheme.textSecondary
        }
        // Clears the search (without a header it also closes the field)
        Rectangle {
            id: clear
            visible: searchField.text !== ""
            anchors { right: parent.right; rightMargin: FiliTheme.space1; verticalCenter: parent.verticalCenter }
            width: 20
            height: 20
            radius: FiliTheme.radiusControl
            color: clearArea.containsMouse ? FiliTheme.alpha(FiliTheme.text, 0.12) : "transparent"
            FiliIcon { anchors.centerIn: parent; name: "x"; size: 12; color: FiliTheme.textSecondary }
            MouseArea {
                id: clearArea
                anchors.fill: parent
                hoverEnabled: true
                onClicked: { if (searchBar.inHeader) { searchField.text = ""; searchField.forceActiveFocus() } else win.closeSearch() }
            }
            Accessible.role: Accessible.Button
            Accessible.name: Aeroport.tr("Clear")
        }
    }

    // Previous and next match, at the right of the field
    Row {
        id: searchNav
        visible: searchBar.visible
        x: searchBar.x + searchBar.width + FiliTheme.space1
        y: searchBar.y + (searchBar.height - 24) / 2
        z: 60
        FiliIconButton { name: "chevron-left"; accented: searchBar.tinted; ink: win.onAccent; tip: Aeroport.tr("Previous Match"); enabledState: win.view !== null && win.view.searchCount > 0; onClicked: win.run("find-previous") }
        FiliIconButton { name: "chevron-right"; accented: searchBar.tinted; ink: win.onAccent; tip: Aeroport.tr("Next Match"); enabledState: win.view !== null && win.view.searchCount > 0; onClicked: win.run("find-next") }
    }

    // Moving a pane or a tab with the mouse: where it would go (half of the pane under the pointer, or all of it for an
    // exchange), a band for a new tab when the row is hidden, and the name of the dragged pane under the pointer
    Item {
        anchors.fill: stack
        z: 45
        Rectangle {
            readonly property rect r: win.dropRect(win.dropAt) ?? Qt.rect(0, 0, 0, 0)
            visible: r.width > 0
            x: r.x + FiliTheme.space1
            y: r.y + FiliTheme.space1
            width: Math.max(0, r.width - 2 * FiliTheme.space1)
            height: Math.max(0, r.height - 2 * FiliTheme.space1)
            radius: FiliTheme.radiusControl
            color: FiliTheme.alpha(FiliTheme.accentColor, 0.18)
            border.width: 2
            border.color: FiliTheme.accentColor
        }
        Rectangle {
            id: newTabBand
            readonly property bool hot: win.dropAt !== null && win.dropAt.kind === "new-tab"
            visible: win.paneDrag !== null && !tabRow.visible && win.tab !== null && win.tab.leaves.length > 1
            width: parent.width
            height: FiliTheme.tabBarHeight
            color: hot ? FiliTheme.alpha(FiliTheme.accentColor, 0.25) : FiliTheme.alpha(FiliTheme.backgroundDeep, 0.92)
            border.width: hot ? 2 : 0
            border.color: FiliTheme.accentColor
            Text {
                anchors.centerIn: parent
                text: Aeroport.tr("New Tab")
                font.family: FiliTheme.font
                font.pixelSize: FiliTheme.sizeList
                color: newTabBand.hot ? FiliTheme.text : FiliTheme.textSecondary
            }
        }
    }
    Rectangle {
        id: dragGhost
        visible: win.paneDrag !== null
        z: 95
        x: win.dragPoint.x + 12
        y: win.dragPoint.y + 12
        width: Math.min(ghostText.implicitWidth + 2 * FiliTheme.space3, 260)
        height: 24
        radius: FiliTheme.radiusControl
        color: FiliTheme.surface
        border.width: FiliTheme.borderWidth
        border.color: FiliTheme.border
        Text {
            id: ghostText
            anchors { fill: parent; leftMargin: FiliTheme.space3; rightMargin: FiliTheme.space3 }
            verticalAlignment: Text.AlignVCenter
            elide: Text.ElideRight
            text: !win.paneDrag ? "" : win.dropAt && win.dropAt.kind === "window" ? Aeroport.tr("New Window")
                : win.paneDrag.paneName || win.paneDrag.title || Aeroport.shortPath(win.paneDrag.cwd)
            font.family: FiliTheme.font
            font.pixelSize: FiliTheme.sizeSmall
            color: FiliTheme.text
        }
    }

    // Dividers of the tab shown: a line, and a wider band around it that takes the drag (the cursor says which way)
    Item {
        anchors.fill: stack
        z: 40
        Repeater {
            model: win.tab ? win.tab.dividerCount : 0
            Item {
                id: divider
                required property int index
                readonly property var d: win.tab ? win.tab.dividers[index] || null : null
                readonly property bool across: d !== null && d.dir === "right"
                readonly property int grab: 7
                x: d ? (across ? d.x - (grab - FiliTheme.borderWidth) / 2 : d.x) : 0
                y: d ? (across ? d.y : d.y - (grab - FiliTheme.borderWidth) / 2) : 0
                width: d ? (across ? grab : d.w) : 0
                height: d ? (across ? d.h : grab) : 0
                z: 20
                Rectangle {
                    x: divider.across ? (divider.grab - FiliTheme.borderWidth) / 2 : 0
                    y: divider.across ? 0 : (divider.grab - FiliTheme.borderWidth) / 2
                    width: divider.across ? FiliTheme.borderWidth : parent.width
                    height: divider.across ? parent.height : FiliTheme.borderWidth
                    color: drag.pressed || drag.containsMouse ? FiliTheme.accentColor : FiliTheme.border
                }
                MouseArea {
                    id: drag
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: divider.across ? Qt.SplitHCursor : Qt.SplitVCursor
                    onPositionChanged: m => {
                        if (!pressed || !divider.d)
                            return;
                        const p = mapToItem(stack, m.x, m.y);
                        win.tab.setRatio(divider.d, divider.across ? p.x : p.y);
                    }
                    // A double click shares the space evenly again
                    onDoubleClicked: if (divider.d) { divider.d.node.ratio = 0.5; win.tab.layout(); win.dividerMoved(divider.d) }
                    onPressed: win.tab.dragging = true
                    onReleased: { win.tab.dragging = false; win.dividerMoved(divider.d); win.tab.focusActive() }
                }
            }
        }
    }

    // Over each pane of the tab shown: its scroll bar, files dropped on it, the actions of the command block under the
    // pointer
    Item {
        anchors.fill: stack
        z: 30
        Repeater {
            model: win.tab ? win.tab.leaves : []
            Item {
                id: pane
                required property var modelData
                readonly property var v: modelData
                x: v?.x ?? 0
                y: v?.y ?? 0
                width: v?.width ?? 0
                height: v?.height ?? 0
                visible: v?.visible ?? false
                // The pane of herdr shown here (its name, its agent)
                readonly property var info: { win.modeState; return win.herdrPaneOf(v) }

                // The command journal: the margin left of the grid, one entry per block on screen
                Item {
                    id: journalMargin
                    visible: (pane.v?.inset ?? 0) > 0
                    x: -(pane.v?.inset ?? 0)
                    width: pane.v?.inset ?? 0
                    height: parent.height
                    clip: true
                    readonly property int rowHeight: pane.v?.cellHeight ?? 1
                    readonly property var entries: { if (!pane.v) return []; pane.v.blocksRevision; return pane.v.inset > 0 ? JSON.parse(pane.v.journalJson()) : [] }
                    Rectangle { anchors.fill: parent; color: FiliTheme.backgroundDeep }
                    Rectangle { anchors { top: parent.top; bottom: parent.bottom; right: parent.right } width: FiliTheme.borderWidth; color: FiliTheme.border }
                    Repeater {
                        model: journalMargin.entries
                        delegate: Item {
                            id: entry
                            required property var modelData
                            // The block's first row, kept at the top while it began above the view (its command stays in sight)
                            readonly property int first: Math.max(0, modelData.start)
                            readonly property bool tall: height >= 2 * journalMargin.rowHeight
                            // When it was launched: the time today, the date before (nothing from an older daemon)
                            readonly property var when: modelData.at !== null ? new Date(modelData.at * 1000) : null
                            readonly property string clock: when === null ? ""
                                : when.toDateString() === new Date().toDateString() ? Qt.formatTime(when, "HH:mm") : Qt.formatDate(when, "dd/MM")
                            readonly property bool failed: modelData.state === 2 && modelData.exit !== null && modelData.exit !== 0
                            y: win.settings.padding + first * journalMargin.rowHeight
                            width: journalMargin.width - FiliTheme.borderWidth
                            height: Math.max(journalMargin.rowHeight, (modelData.end - first + 1) * journalMargin.rowHeight)
                            // The line between two blocks
                            Rectangle { visible: entry.modelData.start > 0; width: parent.width; height: FiliTheme.borderWidth; color: FiliTheme.alpha(FiliTheme.border, 0.7) }
                            Row {
                                id: status
                                spacing: FiliTheme.space1
                                anchors { right: parent.right; rightMargin: FiliTheme.space3 }
                                y: entry.tall ? journalMargin.rowHeight : 0
                                height: journalMargin.rowHeight
                                FiliIcon {
                                    visible: entry.modelData.state === 2
                                    anchors.verticalCenter: parent.verticalCenter
                                    name: entry.failed ? "x" : "check"
                                    size: 12
                                    color: entry.failed ? FiliTheme.danger : FiliTheme.textSecondary
                                }
                                Text {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: entry.modelData.state === 1 ? Aeroport.tr("Running")
                                        : (entry.failed ? entry.modelData.exit + " · " : "") + (entry.modelData.ms !== null ? Aeroport.duration(entry.modelData.ms) : "")
                                    font.family: FiliTheme.font
                                    font.pixelSize: FiliTheme.sizeSmall
                                    color: entry.failed ? FiliTheme.danger : entry.modelData.state === 1 ? FiliTheme.accentColor : FiliTheme.textSecondary
                                }
                            }
                            Text {
                                id: clockText
                                visible: entry.clock !== ""
                                x: FiliTheme.space3
                                width: 38
                                height: journalMargin.rowHeight
                                verticalAlignment: Text.AlignVCenter
                                text: entry.clock
                                font.family: FiliTheme.font
                                font.pixelSize: FiliTheme.sizeSmall
                                color: FiliTheme.muted
                            }
                            Text {
                                anchors { left: parent.left; leftMargin: FiliTheme.space3 + (clockText.visible ? clockText.width + FiliTheme.space1 : 0); right: entry.tall ? parent.right : status.left; rightMargin: FiliTheme.space2 }
                                height: journalMargin.rowHeight
                                verticalAlignment: Text.AlignVCenter
                                text: entry.modelData.command
                                elide: Text.ElideRight
                                font.family: FiliTheme.mono
                                font.pixelSize: FiliTheme.sizeSmall
                                color: FiliTheme.text
                            }
                        }
                    }
                }

                // Typing in every pane: a coloured border says which panes get what is typed
                Rectangle {
                    anchors.fill: parent
                    visible: win.tab !== null && win.tab.broadcast && win.tab.leaves.length > 1 && !win.tab.zoomed
                    z: 3
                    color: "transparent"
                    border.width: 2
                    border.color: FiliTheme.warning
                }

                // Name of a pane of herdr (given in herdr, or its agent's) at its top right, when the tab has several:
                // it steps aside while the pointer is over it
                Rectangle {
                    id: nameChip
                    // Its name: herdr's for a pane of herdr, the one given here (Rename Pane…) for the others, else its agent
                    readonly property string label: pane.info ? (pane.info.named === true ? pane.info.label : "") : !pane.v ? "" : pane.v.paneName !== "" ? pane.v.paneName : pane.v.agent
                    // The state of the agent in a pane of this window (herdr's panes have theirs in its sidebar)
                    readonly property string status: pane.info || !pane.v ? "" : pane.v.agentState
                    readonly property bool dotShown: status !== "" && status !== "idle"
                    visible: label !== "" && win.tab !== null && win.tab.leaves.length > 1 && !win.tab.zoomed
                    anchors { top: parent.top; right: parent.right; topMargin: FiliTheme.space1; rightMargin: FiliTheme.space3 }
                    z: 2
                    width: Math.min(nameText.implicitWidth + 2 * FiliTheme.space2 + (dotShown ? 6 + FiliTheme.space1 : 0), parent.width / 2)
                    height: 20
                    radius: FiliTheme.radiusControl
                    color: FiliTheme.alpha(FiliTheme.backgroundDeep, 0.85)
                    border.width: FiliTheme.borderWidth
                    border.color: pane.v === win.view ? FiliTheme.accentColor : FiliTheme.border
                    opacity: chipHover.containsMouse ? 0.15 : 1
                    Behavior on opacity { NumberAnimation { duration: 120 } }
                    // Same colours as the sidebar: waiting for you, working, finished
                    Rectangle {
                        id: chipDot
                        visible: nameChip.dotShown
                        anchors { left: parent.left; leftMargin: FiliTheme.space2; verticalCenter: parent.verticalCenter }
                        width: 6
                        height: 6
                        radius: 3
                        color: nameChip.status === "blocked" ? FiliTheme.warning : nameChip.status === "working" ? FiliTheme.accentColor : FiliTheme.text
                        SequentialAnimation on opacity {
                            running: nameChip.status === "working" && win.active
                            loops: Animation.Infinite
                            onRunningChanged: if (!running) chipDot.opacity = 1
                            NumberAnimation { from: 1; to: 0.35; duration: 700 }
                            NumberAnimation { from: 0.35; to: 1; duration: 700 }
                        }
                    }
                    Text {
                        id: nameText
                        anchors { fill: parent; leftMargin: nameChip.dotShown ? FiliTheme.space2 + 6 + FiliTheme.space1 : FiliTheme.space2; rightMargin: FiliTheme.space2 }
                        verticalAlignment: Text.AlignVCenter
                        text: nameChip.label
                        elide: Text.ElideRight
                        font.family: FiliTheme.font
                        font.pixelSize: FiliTheme.sizeSmall
                        color: pane.v === win.view ? FiliTheme.text : FiliTheme.textSecondary
                    }
                    MouseArea { id: chipHover; anchors.fill: parent; hoverEnabled: true; acceptedButtons: Qt.NoButton }
                }

                // Tools of the pane at its top right while the pointer is over it: split it right or down, and a grip to drag
                // it elsewhere (another place of the tab, another tab, a new tab, a window of its own)
                Rectangle {
                    id: paneTools
                    readonly property bool movable: win.tab !== null && win.tab.modeTab === "" && (win.tab.leaves.length > 1 || win.rowTabs.length > 1)
                    // (the grip keeps them while it drags: hiding it would end the drag)
                    // Shown while the pointer is over the pane (the hover of the block bar's area, no handler of their own: one on each
                    // pane cost 2 % CPU at rest) or over the tools themselves
                    readonly property bool hovered: blockHover.containsMouse || splitRight.containsMouse || splitDown.containsMouse || paneGrip.containsMouse
                    visible: pane.v !== null && (paneGrip.pressed || hovered && win.paneDrag === null && !win.searching)
                    anchors {
                        top: parent.top
                        topMargin: FiliTheme.space1
                        right: zoomChip.visible ? zoomChip.left : nameChip.visible ? nameChip.left : parent.right
                        rightMargin: zoomChip.visible || nameChip.visible ? FiliTheme.space1 : FiliTheme.space3 + 14
                    }
                    z: 5
                    width: toolsRow.width + 2 * FiliTheme.space1
                    height: 28
                    radius: FiliTheme.radiusControl
                    color: FiliTheme.background
                    border.width: FiliTheme.borderWidth
                    border.color: FiliTheme.border
                    Row {
                        id: toolsRow
                        anchors.centerIn: parent
                        spacing: FiliTheme.space1
                        FiliIconButton {
                            id: splitRight
                            name: "layout-right"
                            tip: Aeroport.tr("Split Right")
                            onClicked: win.splitPane(pane.v, "right")
                        }
                        FiliIconButton {
                            id: splitDown
                            name: "layout-below"
                            tip: Aeroport.tr("Split Down")
                            onClicked: win.splitPane(pane.v, "down")
                        }
                        Item {
                            visible: paneTools.movable
                            width: 24
                            height: 24
                            anchors.verticalCenter: parent.verticalCenter
                            Accessible.role: Accessible.Button
                            Accessible.name: Aeroport.tr("Move Pane")
                            Rectangle {
                                anchors.fill: parent
                                radius: FiliTheme.radiusControl
                                color: paneGrip.containsMouse || paneGrip.pressed ? FiliTheme.hoverFill : "transparent"
                            }
                            FiliIcon {
                                anchors.centerIn: parent
                                name: "move"
                                size: 14
                                color: paneGrip.containsMouse || paneGrip.pressed ? FiliTheme.text : FiliTheme.textSecondary
                            }
                            MouseArea {
                                id: paneGrip
                                anchors.fill: parent
                                hoverEnabled: true
                                preventStealing: true
                                cursorShape: pressed ? Qt.ClosedHandCursor : Qt.OpenHandCursor
                                property point from: Qt.point(0, 0)
                                property bool moved: false
                                onPressed: m => { from = mapToItem(null, m.x, m.y); moved = false; win.hideTip(paneGrip) }
                                onPositionChanged: m => {
                                    if (!pressed)
                                        return;
                                    const p = mapToItem(null, m.x, m.y);
                                    if (!moved && Math.abs(p.x - from.x) + Math.abs(p.y - from.y) < 6)
                                        return;
                                    moved = true;
                                    win.paneDragMoved(pane.v, p.x, p.y);
                                }
                                onReleased: if (moved) win.paneDragEnded(pane.v)
                                onCanceled: { win.paneDrag = null; win.dropAt = null; tabRow.dropTarget = -1 }
                                onEntered: win.showTip(paneGrip, Aeroport.tr("Move Pane"))
                                onExited: win.hideTip(paneGrip)
                            }
                        }
                    }
                }

                // This pane fills the tab (Zoom Pane): a chip at its top right says so and gives the way back; a click shows all
                // the panes again
                Rectangle {
                    id: zoomChip
                    visible: win.tab !== null && pane.v !== null && win.tab.zoomed === pane.v
                    anchors { top: parent.top; right: parent.right; topMargin: FiliTheme.space1; rightMargin: FiliTheme.space3 + 14 }
                    z: 4
                    width: zoomText.implicitWidth + 2 * FiliTheme.space2
                    height: 20
                    radius: FiliTheme.radiusControl
                    color: zoomHover.containsMouse ? FiliTheme.alpha(FiliTheme.accentColor, 0.25) : FiliTheme.alpha(FiliTheme.backgroundDeep, 0.85)
                    border.width: FiliTheme.borderWidth
                    border.color: FiliTheme.accentColor
                    Text {
                        id: zoomText
                        anchors.centerIn: parent
                        text: Aeroport.tr("Zoomed") + " · " + (win.keyHint("zoom-pane") || Aeroport.tr("Show All Panes"))
                        font.family: FiliTheme.font
                        font.pixelSize: FiliTheme.sizeSmall
                        color: FiliTheme.text
                    }
                    MouseArea { id: zoomHover; anchors.fill: parent; hoverEnabled: true; cursorShape: Qt.PointingHandCursor; onClicked: win.run("zoom-pane") }
                }

                // Scroll bar of the history: a thin handle at the right edge, shown while scrolling, on hover and when dragged
                Item {
                    id: scrollBar
                    readonly property var v: pane.v
                    readonly property int history: v ? v.historySize : 0
                    readonly property int rows: v ? Math.max(1, v.lines) : 1
                    readonly property real thumbHeight: Math.max(32, Math.min(height, height * rows / (rows + history)))
                    // 0 at the top of the history, 1 at the prompt
                    readonly property real fraction: history > 0 ? 1 - v.scrollOffset / history : 1
                    anchors { right: parent.right; top: parent.top; bottom: parent.bottom }
                    width: 14
                    z: 50
                    visible: history > 0
                    Rectangle {
                        id: thumb
                        x: parent.width - width - 3
                        width: grip.containsMouse || grip.drag.active ? 8 : 6
                        height: scrollBar.thumbHeight
                        radius: width / 2
                        color: FiliTheme.alpha(FiliTheme.text, grip.drag.active ? 0.55 : grip.containsMouse ? 0.45 : 0.3)
                        opacity: grip.containsMouse || grip.drag.active || hold.running ? 1 : 0
                        Behavior on opacity { NumberAnimation { duration: 180 } }
                        Behavior on width { NumberAnimation { duration: 100 } }
                    }
                    Binding { target: thumb; property: "y"; value: scrollBar.fraction * (scrollBar.height - thumb.height); when: !grip.drag.active }
                    Timer { id: hold; interval: 700 }
                    Connections {
                        target: scrollBar.v
                        function onScrollOffsetChanged() { hold.restart() }
                        function onHistorySizeChanged() { hold.restart() }
                    }
                    MouseArea {
                        id: grip
                        anchors.fill: parent
                        hoverEnabled: true
                        drag.target: thumb
                        drag.axis: Drag.YAxis
                        drag.minimumY: 0
                        drag.maximumY: scrollBar.height - thumb.height
                        function follow(y) {
                            const span = scrollBar.height - thumb.height;
                            if (span > 0 && scrollBar.v)
                                scrollBar.v.scrollToOffset(Math.round((1 - Math.max(0, Math.min(1, y / span))) * scrollBar.history));
                        }
                        // A click beside the handle jumps there; the handle then follows the cursor
                        onPressed: e => { if (e.y < thumb.y || e.y > thumb.y + thumb.height) follow(e.y - thumb.height / 2) }
                        onPositionChanged: if (grip.drag.active) follow(thumb.y)
                    }
                }

                // Files dragged from Casier (or any file manager): their paths are typed at the prompt
                DropArea {
                    anchors.fill: parent
                    keys: ["text/uri-list"]
                    onDropped: drop => {
                        if (drop.hasUrls && pane.v) {
                            pane.v.dropPaths(drop.urls.join("\n"));
                            drop.accept();
                            pane.v.forceActiveFocus();
                        }
                    }
                }

                // Command blocks: actions on the block under the pointer, at the right of its first line (pinned to the top of
                // the view while that line is scrolled out). Takes no button: clicks and the wheel go on to the terminal.
                MouseArea {
                    id: blockHover
                    anchors.fill: parent
                    hoverEnabled: true
                    acceptedButtons: Qt.NoButton
                    property var block: null
                    // A link under the pointer with Ctrl held: underlined, hand cursor
                    property bool link: false
                    cursorShape: link ? Qt.PointingHandCursor : Qt.ArrowCursor
                    function look() {
                        const v = pane.v;
                        const j = v && containsMouse ? v.blockAt(mouseY) : "";
                        block = j ? JSON.parse(j) : null;
                    }
                    onPositionChanged: mouse => { look(); link = pane.v !== null && pane.v.linkAt(mouseX, mouseY, (mouse.modifiers & Qt.ControlModifier) !== 0) }
                    onContainsMouseChanged: { look(); if (!containsMouse) { link = false; if (pane.v) pane.v.linkAt(0, 0, false) } }
                    Connections {
                        target: pane.v
                        function onBlocksRevisionChanged() { blockHover.look() }
                        function onScrollOffsetChanged() { blockHover.look() }
                    }

                    Rectangle {
                        id: blockBar
                        readonly property var b: blockHover.block
                        visible: b !== null && b.state !== "prompt"
                        x: parent.width - width - FiliTheme.space4
                        // Below the pane's tools while they show
                        y: b ? Math.max(b.top - (height - win.fontSize * 1.2) / 2, paneTools.visible ? paneTools.y + paneTools.height + FiliTheme.space1 : FiliTheme.space1) : 0
                        width: barRow.width + 2 * FiliTheme.space1
                        height: 28
                        radius: FiliTheme.radiusControl
                        color: FiliTheme.background
                        border.width: FiliTheme.borderWidth
                        border.color: FiliTheme.border
                        Row {
                            id: barRow
                            anchors.centerIn: parent
                            spacing: FiliTheme.space1
                            Text {
                                anchors.verticalCenter: parent.verticalCenter
                                readonly property var hovered: [copyOut, copyCmd, rerun, edit, files, lia].find(x => x.hovered)
                                text: hovered ? hovered.tip : blockBar.status()
                                leftPadding: FiliTheme.space3
                                rightPadding: FiliTheme.space2
                                font.family: FiliTheme.font
                                font.pixelSize: FiliTheme.sizeSmall
                                color: !hovered && blockBar.b && blockBar.b.exit ? FiliTheme.danger : FiliTheme.textSecondary
                            }
                            FiliIconButton {
                                id: copyOut
                                readonly property bool hovered: containsMouse
                                name: "copy"
                                tip: Aeroport.tr("Copy Output")
                                enabledState: blockBar.b !== null && blockBar.b.outputTop >= 0
                                onClicked: pane.v.copyBlock(blockBar.b.id, 0)
                            }
                            FiliIconButton {
                                id: copyCmd
                                readonly property bool hovered: containsMouse
                                name: "terminal"
                                tip: Aeroport.tr("Copy Command")
                                onClicked: pane.v.copyCommand(blockBar.b.id)
                            }
                            FiliIconButton {
                                id: rerun
                                readonly property bool hovered: containsMouse
                                name: "refresh"
                                tip: Aeroport.tr("Run Again")
                                enabledState: pane.v !== null && blockBar.b !== null && pane.v.blocksRevision >= 0 && pane.v.canRerun()
                                onClicked: pane.v.rerunBlock(blockBar.b.id)
                            }
                            FiliIconButton {
                                id: edit
                                readonly property bool hovered: containsMouse
                                name: "compose"
                                tip: Aeroport.tr("Edit Output")
                                enabledState: blockBar.b !== null && blockBar.b.outputTop >= 0
                                onClicked: pane.v.editBlock(blockBar.b.id)
                            }
                            FiliIconButton {
                                id: files
                                readonly property bool hovered: containsMouse
                                name: "folder"
                                tip: Aeroport.tr("Show in Casier")
                                onClicked: Aeroport.showInFiles(blockBar.b.cwd)
                            }
                            FiliIconButton {
                                id: lia
                                readonly property bool hovered: containsMouse
                                name: "chat"
                                tip: blockBar.b && blockBar.b.exit ? Aeroport.tr("Ask Lia Why It Failed") : Aeroport.tr("Ask Lia About This Command")
                                onClicked: win.askLia(blockBar.b.id, pane.v)
                            }
                        }
                        // "Running", "Failed (2) · 3.4 s", "Done · 850 ms"
                        function status() {
                            if (!b)
                                return "";
                            if (b.state === "running")
                                return Aeroport.tr("Running");
                            const parts = [b.exit ? Aeroport.tr("Failed (%1)").replace("%1", b.exit) : Aeroport.tr("Done")];
                            if (b.duration !== null)
                                parts.push(Aeroport.duration(b.duration));
                            return parts.join(" · ");
                        }
                    }
                }
            }
        }
    }

    // Debug panel (View > Debug Logs, Ctrl+Shift+L): the log of the window process, a band above the footer
    FiliDebugPanel {
        id: debug
        anchors { bottom: footer.top; left: parent.left; right: parent.right }
    }

    // Footer: where the shell started, size of the grid or place in the history; a confirmation or an error takes it whole
    Rectangle {
        id: footer
        anchors { left: parent.left; right: parent.right; bottom: parent.bottom }
        visible: win.footerShown
        height: win.footerShown ? FiliTheme.statusHeight : 0
        color: win.attending ? FiliTheme.accentColor : FiliTheme.backgroundDeep
        Rectangle { anchors { left: parent.left; right: parent.right; top: parent.top } height: FiliTheme.borderWidth; color: FiliTheme.divider }
        // What the window waits for, over the usual content (a question or an error of the footer stays above it)
        Rectangle {
            visible: win.attending
            anchors { fill: parent; topMargin: FiliTheme.borderWidth }
            z: 4
            color: FiliTheme.accentColor
            Text {
                anchors { fill: parent; leftMargin: FiliTheme.margin; rightMargin: FiliTheme.margin }
                verticalAlignment: Text.AlignVCenter
                horizontalAlignment: Text.AlignHCenter
                elide: Text.ElideRight
                text: win.attentionText
                font.family: FiliTheme.font
                font.pixelSize: FiliTheme.sizeSmall
                font.weight: FiliTheme.weightAccent
                color: win.onAccent
            }
            MouseArea { anchors.fill: parent; onClicked: win.attentionText = "" }
        }
        Rectangle {
            id: question
            visible: win.asking !== null || win.error !== "" || win.resizing || win.broadcasting
            anchors { fill: parent; topMargin: FiliTheme.borderWidth }
            z: 5
            color: FiliTheme.backgroundDeep
            Text {
                anchors { left: parent.left; leftMargin: FiliTheme.margin; right: answers.left; rightMargin: FiliTheme.space4; verticalCenter: parent.verticalCenter }
                text: win.asking ? win.asking.text : win.resizing ? Aeroport.tr("Resizing the pane: arrows or H J K L, Esc when done") : win.error !== "" ? win.error : Aeroport.tr("Typing in every pane of the tab")
                elide: Text.ElideRight
                font.family: FiliTheme.font
                font.pixelSize: FiliTheme.sizeSmall
                color: win.asking || win.resizing ? FiliTheme.text : win.error === "" ? FiliTheme.warning : FiliTheme.danger
            }
            Row {
                id: answers
                anchors { right: parent.right; rightMargin: FiliTheme.margin; verticalCenter: parent.verticalCenter }
                spacing: FiliTheme.space4
                Repeater {
                    model: win.asking ? [{ label: Aeroport.tr("Cancel"), go: false }, { label: win.asking.action, go: true }] : win.resizing ? [{ label: Aeroport.tr("Done"), go: false }] : win.error !== "" ? [{ label: Aeroport.tr("OK"), go: false }] : [{ label: Aeroport.tr("Stop"), go: false, stop: true }]
                    Text {
                        required property var modelData
                        anchors.verticalCenter: parent.verticalCenter
                        text: modelData.label
                        font.family: FiliTheme.font
                        font.pixelSize: FiliTheme.sizeSmall
                        font.weight: modelData.go ? FiliTheme.weightAccent : Font.Normal
                        color: modelData.go ? FiliTheme.danger : answerArea.containsMouse ? FiliTheme.text : FiliTheme.textSecondary
                        MouseArea {
                            id: answerArea
                            anchors { fill: parent; margins: -4 }
                            hoverEnabled: true
                            cursorShape: Qt.PointingHandCursor
                            onClicked: {
                                // Read before the question goes: clearing it destroys this button
                                const a = win.asking, go = parent.modelData.go, stop = parent.modelData.stop === true;
                                if (stop)
                                    win.toggleBroadcast(false);
                                win.resizing = false;
                                win.asking = null;
                                win.error = "";
                                if (go && a)
                                    a.done();
                                win.refocus();
                            }
                        }
                        Accessible.role: Accessible.Button
                        Accessible.name: text
                    }
                }
            }
        }
        Text {
            id: where
            anchors { left: parent.left; leftMargin: FiliTheme.margin; right: modeOffer.wanted ? modeOffer.left : modeNote.visible ? modeNote.left : detachedNote.visible ? detachedNote.left : txNotice.wanted ? txNotice.left : size.left; rightMargin: FiliTheme.space4; verticalCenter: parent.verticalCenter }
            text: win.view ? Aeroport.shortPath(win.view.cwd) : ""
            elide: Text.ElideMiddle
            font.family: FiliTheme.font
            font.pixelSize: FiliTheme.sizeSmall
            color: FiliTheme.textSecondary
        }
        // herdr's tabs are shown: the way back to herdr's own interface. Always there with the footer; without it, for a
        // few seconds after herdr was integrated on its own
        Row {
            id: modeNote
            readonly property bool wanted: win.tab !== null && win.tab.modeTab !== "" && modeClient.state !== ""
            property bool flash: false
            visible: wanted && (win.showFooter || flash)
            anchors { right: txNotice.wanted ? txNotice.left : size.left; rightMargin: FiliTheme.space5; verticalCenter: parent.verticalCenter }
            spacing: FiliTheme.space3
            Timer { id: modeNoteTimer; interval: 8000; onTriggered: modeNote.flash = false }
            function show() { flash = true; modeNoteTimer.restart() }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: modeClient.host !== "" ? Aeroport.tr("herdr on %1, integrated").replace("%1", modeClient.host) : Aeroport.tr("herdr integrated")
                font.family: FiliTheme.font
                font.pixelSize: FiliTheme.sizeSmall
                color: FiliTheme.textSecondary
            }
            Repeater {
                model: [
                    { label: Aeroport.tr("Use herdr's Interface"), act: "leave" },
                    { label: Aeroport.tr("Always Use herdr's Interface"), act: "never" }
                ]
                Text {
                    required property var modelData
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData.label
                    font.family: FiliTheme.font
                    font.pixelSize: FiliTheme.sizeSmall
                    color: modelData.act === "leave" ? FiliTheme.accentColor : noteArea.containsMouse ? FiliTheme.text : FiliTheme.textSecondary
                    MouseArea {
                        id: noteArea
                        anchors { fill: parent; margins: -4 }
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            const kind = modeClient.kind;
                            if (parent.modelData.act === "never") {
                                // Asked in the footer next time (Integrate · Not Now · Don't Ask Again)
                                Aeroport.setModePolicy(kind, "ask");
                                const p = Object.assign({}, win.modePolicies);
                                p[kind] = "ask";
                                win.modePolicies = p;
                            }
                            modeNote.flash = false;
                            win.leaveMode();
                            win.refocus();
                        }
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: text
                }
            }
        }
        // herdr was detached: said until answered, so that its tabs never go without a word
        Row {
            id: detachedNote
            readonly property bool wanted: win.detached !== "" && modeClient.state === ""
            visible: wanted && !modeOffer.wanted
            anchors { right: txNotice.wanted ? txNotice.left : size.left; rightMargin: FiliTheme.space5; verticalCenter: parent.verticalCenter }
            spacing: FiliTheme.space3
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: Aeroport.tr("%1 detached").replace("%1", win.detached.split("|")[0])
                font.family: FiliTheme.font
                font.pixelSize: FiliTheme.sizeSmall
                color: FiliTheme.textSecondary
            }
            Repeater {
                model: [
                    { label: Aeroport.tr("Integrate Again"), again: true },
                    { label: Aeroport.tr("OK"), again: false }
                ]
                Text {
                    required property var modelData
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData.label
                    font.family: FiliTheme.font
                    font.pixelSize: FiliTheme.sizeSmall
                    color: modelData.again ? FiliTheme.accentColor : detachedArea.containsMouse ? FiliTheme.text : FiliTheme.textSecondary
                    MouseArea {
                        id: detachedArea
                        anchors { fill: parent; margins: -4 }
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            if (parent.modelData.again)
                                win.startMode(win.detached, null);
                            else
                                win.detached = "";
                            win.refocus();
                        }
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: text
                }
            }
        }
        // A program with a mode runs in the tab (herdr): offer to integrate it, never on its own unless [modes] says "auto"
        Row {
            id: modeOffer
            readonly property string kind: win.integrable(win.view)
            readonly property bool wanted: kind !== "" && win.modePolicies[kind] === "ask" && win.view.declined !== kind
            visible: wanted
            anchors { right: txNotice.wanted ? txNotice.left : size.left; rightMargin: FiliTheme.space5; verticalCenter: parent.verticalCenter }
            spacing: FiliTheme.space3
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: Aeroport.tr("%1 is running").replace("%1", modeOffer.kind)
                font.family: FiliTheme.font
                font.pixelSize: FiliTheme.sizeSmall
                color: FiliTheme.textSecondary
            }
            Repeater {
                model: [
                    { label: Aeroport.tr("Integrate"), act: "integrate", accent: true },
                    { label: Aeroport.tr("Not Now"), act: "later", accent: false },
                    { label: Aeroport.tr("Don't Ask Again"), act: "never", accent: false }
                ]
                Text {
                    required property var modelData
                    anchors.verticalCenter: parent.verticalCenter
                    text: modelData.label
                    font.family: FiliTheme.font
                    font.pixelSize: FiliTheme.sizeSmall
                    color: modelData.accent ? FiliTheme.accentColor : offerArea.containsMouse ? FiliTheme.text : FiliTheme.textSecondary
                    MouseArea {
                        id: offerArea
                        anchors { fill: parent; margins: -4 }
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: {
                            const v = win.view, kind = modeOffer.kind;
                            if (parent.modelData.act === "integrate") win.startMode(kind, v);
                            else if (parent.modelData.act === "later") v.declined = kind;
                            else {
                                Aeroport.setModePolicy(kind, "off");
                                const p = Object.assign({}, win.modePolicies);
                                p[kind] = "off";
                                win.modePolicies = p;
                            }
                            win.refocus();
                        }
                    }
                    Accessible.role: Accessible.Button
                    Accessible.name: text
                }
            }
        }
        // The latest file transaction (fili-tx: what Lia or a tool just changed), for a couple of minutes, with Undo
        Row {
            id: txNotice
            property var tx: null
            readonly property bool undone: tx !== null && tx.state === "undone"
            readonly property bool wanted: tx !== null && tx.changes > 0 && tx.age < 120 && (tx.state === "open" || tx.state === "committed" || undone)
            visible: wanted
            anchors { right: size.left; rightMargin: FiliTheme.space5; verticalCenter: parent.verticalCenter }
            spacing: FiliTheme.space3
            function refresh() { const j = Aeroport.txState(); tx = j ? JSON.parse(j) : null }
            Timer { interval: 2000; repeat: true; running: win.active; triggeredOnStart: true; onTriggered: txNotice.refresh() }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                readonly property string what: !txNotice.tx ? ""
                    : txNotice.tx.label && txNotice.tx.label !== "auto" ? txNotice.tx.label
                    : Aeroport.tr("Files changed: %1").replace("%1", txNotice.tx.changes)
                text: txNotice.undone ? Aeroport.tr("%1 undone").replace("%1", what) : what
                elide: Text.ElideRight
                width: Math.min(implicitWidth, 260)
                font.family: FiliTheme.font
                font.pixelSize: FiliTheme.sizeSmall
                color: FiliTheme.textSecondary
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: txNotice.undone ? Aeroport.tr("Redo") : Aeroport.tr("Undo")
                font.family: FiliTheme.font
                font.pixelSize: FiliTheme.sizeSmall
                color: FiliTheme.accentColor
                MouseArea {
                    anchors { fill: parent; margins: -4 }
                    cursorShape: Qt.PointingHandCursor
                    onClicked: { Aeroport.txRun(txNotice.undone ? "redo" : "undo"); txNotice.refresh() }
                }
                Accessible.role: Accessible.Button
                Accessible.name: text
            }
        }
        Text {
            id: size
            anchors { right: parent.right; rightMargin: FiliTheme.margin; verticalCenter: parent.verticalCenter }
            readonly property bool back: win.view !== null && win.view.scrollOffset > 0
            text: !win.view ? ""
                : back ? Aeroport.tr("%1 of %2 lines back").replace("%1", win.view.scrollOffset).replace("%2", win.view.historySize)
                : Aeroport.tr("%1 × %2").replace("%1", win.view.columns).replace("%2", win.view.lines)
            font.family: FiliTheme.font
            font.pixelSize: FiliTheme.sizeSmall
            color: back ? FiliTheme.accentColor : FiliTheme.textSecondary
            MouseArea {
                anchors.fill: parent
                enabled: size.back
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: win.run("scroll-bottom")
            }
        }
    }

    // Popup of herdr over the tab: the rest dimmed and out of reach until the command ends (a cell count or a percentage)
    Rectangle {
        anchors.fill: stack
        visible: win.popup !== null
        z: 70
        color: FiliTheme.alpha(FiliTheme.backgroundDeep, 0.55)
        MouseArea { anchors.fill: parent; acceptedButtons: Qt.AllButtons; onWheel: w => w.accepted = true }
        Rectangle {
            id: popupFrame
            readonly property real cellW: win.view && win.view.columns > 0 ? win.view.width / win.view.columns : win.fontSize * 0.6
            readonly property real cellH: win.view && win.view.lines > 0 ? win.view.height / win.view.lines : win.fontSize * 1.2
            function popupSize(spec, cell, whole) {
                const t = String(spec || "80%");
                const v = t.endsWith("%") ? whole * parseInt(t) / 100 : parseInt(t) * cell + 2 * win.settings.padding;
                return Math.max(120, Math.min(whole - 2 * FiliTheme.space4, isNaN(v) ? whole * 0.8 : v));
            }
            width: win.popup ? popupFrame.popupSize(win.popup.width, popupFrame.cellW, parent.width) : 0
            height: win.popup ? popupFrame.popupSize(win.popup.height, popupFrame.cellH, parent.height) : 0
            anchors.centerIn: parent
            radius: FiliTheme.radiusControl
            color: FiliTheme.background
            border.width: FiliTheme.borderWidth
            border.color: FiliTheme.border
            Loader {
                id: popupLoader
                anchors { fill: parent; margins: FiliTheme.borderWidth }
                active: win.popup !== null
                sourceComponent: TerminalView {
                    cwd: win.popup ? win.popup.cwd : ""
                    command: win.popup ? win.popup.command : []
                    fontFamily: FiliTheme.mono
                    fontPixelSize: win.fontSize
                    padding: win.settings.padding
                    lineSpacing: win.settings.line_spacing
                    colors: win.terminalColors
                    onExited: win.closePopup()
                    Component.onCompleted: forceActiveFocus()
                }
            }
        }
    }

    // The label under a button (win.showTip), over everything
    Rectangle {
        id: tooltip
        visible: win.tipText !== ""
        z: 100
        readonly property point below: win.tipOwner ? win.tipOwner.mapToItem(win.contentItem, win.tipOwner.width / 2, win.tipOwner.height) : Qt.point(0, 0)
        width: tipLabel.implicitWidth + 2 * FiliTheme.space2
        height: tipLabel.implicitHeight + 2 * FiliTheme.space1
        x: Math.max(FiliTheme.space1, Math.min(win.width - width - FiliTheme.space1, below.x - width / 2))
        y: below.y + FiliTheme.space1
        radius: FiliTheme.radiusControl
        color: FiliTheme.backgroundDeep
        border.width: FiliTheme.borderWidth
        border.color: FiliTheme.border
        Text {
            id: tipLabel
            anchors.centerIn: parent
            text: win.tipText
            font.family: FiliTheme.font
            font.pixelSize: FiliTheme.sizeSmall
            color: FiliTheme.text
        }
    }

    FiliMenu {
        id: contextMenu
        onActivated: id => win.menuAction(id)
        onVisibleChanged: if (!visible && !namePrompt.visible) win.refocus()
    }
    TextPrompt {
        id: namePrompt
        onVisibleChanged: if (!visible) win.refocus()
    }
    FiliWindowPanel {
        id: windowPanel
        anchorRight: win.headerShown ? width - (toolbar.height - closeButton.height) / 2 : width - FiliTheme.margin
        anchorTop: toolbar.height + 1
        onVisibleChanged: if (!visible) win.refocus()
    }
    FiliAboutCard {
        id: aboutCard
        z: 210
        appName: "Aéroport"
        tagline: Aeroport.tr("The terminal of Filigrane")
        iconSource: "qrc:/qt/qml/Fili/Term/data/icons/hicolor/scalable/apps/fili-term.svg"
        onVisibleChanged: if (!visible) win.refocus()
    }

    // Keys of the menu (appmenu/fili-term.json shows those of the default preset); Ctrl+Shift so that Ctrl+letter stays the shell's
    // The keys come from the preset and the [keys] section of fili-term.toml (Settings > Aéroport), reread live
    property var keymap: JSON.parse(Aeroport.keysJson())
    Connections {
        target: Aeroport
        function onWindowChanged() { win.keymap = JSON.parse(Aeroport.keysJson()) }
    }
    // The keys of the custom commands (not while a popup holds the keyboard)
    Instantiator {
        model: win.commands.filter(c => c.keys.length > 0)
        delegate: Shortcut {
            required property var modelData
            sequences: modelData.keys
            enabled: win.popup === null
            onActivated: win.runCustom(modelData)
        }
    }
    Instantiator {
        model: win.keymap
        delegate: Shortcut {
            required property var modelData
            sequences: modelData.keys
            onActivated: win.run(modelData.action)
        }
    }
}
