// A tab of a window: the kit's split view (FiliSplitView: the tree of panes, its layout, focus, zoom and moves) whose
// leaves are terminals, each with its own session of the daemon. Here: what is a terminal's own (sessions kept or ended,
// the command journal's margin, herdr's tabs). Main.qml draws the dividers and the pane tools (FiliSplitDividers,
// FiliPaneTools, FiliPaneDrop).
import QtQuick
import Fili.Term
import Fili.UI

FiliSplitView {
    id: tab

    // Makes one terminal (Main.qml's component), given its properties
    property Component maker
    shown: false
    // The command journal's margin (journalInset) is kept at the left of each pane
    insetOf: journalInset
    // Result of a command that ended while this tab was not shown, until the tab is selected
    property bool unseen: false
    // Name given with Rename Tab… (empty: the title of the terminal), for the life of the window
    property string name: ""
    property int lastExit: 0
    // A tab of herdr: its tab id, its label and the status of its agents (its panes come from herdr's layout, each
    // terminal attached to one pane: modePane / modeTerminal of the view)
    // Workspace of the tab (a project folder: the git root of its first pane); "" for the tabs of herdr
    property string workspace: ""
    // The command journal: a margin at the left of each pane (Main.qml draws it), taken from the pane's width
    property bool journal: false
    onJournalChanged: layout()
    function journalInset(v, w) {
        // None for herdr's panes, for a program on the alternate screen (nvim, htop), or a pane too narrow to spare it
        if (!journal || modeTab !== "" || v.altScreen || w < 560)
            return 0;
        return Math.max(150, Math.min(280, Math.round(w * 0.2)));
    }
    // Typing in every pane: what is typed in one pane goes to all the others of the tab
    property bool broadcast: false
    property string modeTab: ""
    property string modeLabel: ""
    property string modeStatus: ""
    // The pane the user chose last and when: a state of herdr older than that choice does not take the keyboard back
    property var chosen: null
    property real chosenAt: 0

    // A terminal is owned by the window's stack, not by the tab (create): it moves between tabs, and a tab emptied by a
    // move goes away without taking it along. paneTab follows the tab the terminal is in.
    function newView(props) {
        return create(maker, props);
    }
    onAdopted: v => v.paneTab = tab
    // The pane the user chose last (click, keys), and when
    onUserFocused: v => { chosen = v; chosenAt = Date.now() }
    onTaken: v => { if (chosen === v) chosen = null }
    // The first terminal of the tab
    function startNew(props) {
        return start(newView(props));
    }
    // The layout to keep (windows.json): leaves {session, cwd, name, active, resume}, splits {dir, ratio, a, b}
    function describe(n) {
        if (n.view)
            return { session: n.view.sessionId, cwd: n.view.cwd, name: n.view.paneName || "", active: n.view === active, resume: n.view.resumeLine() };
        return { dir: n.dir, ratio: n.ratio, a: describe(n.a), b: describe(n.b) };
    }
    // Bring a saved layout back: a pane attaches to its session when the daemon still has it (`live`: ids), else it is a
    // fresh shell in the saved folder, which resumes the agent conversation the pane had
    function restoreTree(saved, live) {
        const resume = JSON.parse(Aeroport.settingsJson()).resume_agents !== false;
        loadTree(saved, n => {
            const alive = live.indexOf(n.session) >= 0;
            return newView({ sessionId: alive ? n.session : 0, cwd: n.cwd || "", command: [], paneName: n.name || "",
                             resume: !alive && resume ? n.resume || "" : "" });
        });
    }
    function closeAll() {
        for (const v of leaves)
            v.closeSession();
    }
    // A pane with an agent or a command running keeps its session when the window closes (the daemon holds it)
    function keepOnClose(v) {
        return v.agent !== "" || v.runningCommand() !== "";
    }
    // Close the idle shells only
    function closeIdle() {
        for (const v of leaves)
            if (!keepOnClose(v))
                v.closeSession();
    }
    // The saved layout of the panes that stay (splits collapse around the ones that go), null when none stays
    function describeKept(n) {
        if (n.view)
            return keepOnClose(n.view) ? describe(n) : null;
        const a = describeKept(n.a), b = describeKept(n.b);
        return a && b ? { dir: n.dir, ratio: n.ratio, a: a, b: b } : (a || b);
    }
    // Split the active pane: the new terminal goes right of it or below it and takes the keyboard
    function split(dir, props) {
        return active ? insert(newView(props), dir) : null;
    }

    // The panes of a tab of herdr from herdr's layout: a tree of {dir, ratio, path, a, b} and panes {id, terminal, cwd}.
    // `pool` holds the terminals already attached in the window's herdr tabs, by terminal id: a pane takes its own (even
    // from another tab, when it moved: its history goes with it), a new pane gets one (props(pane) gives its
    // properties). What stays in the pool is the caller's to end. focusedPane takes the keyboard, zoomedTab shows it alone.
    function syncTree(tree, focusedPane, zoomedTab, props, pool) {
        const old = pool;
        const ratios = {};
        const keep = n => {
            if (n && !n.view) {
                ratios[JSON.stringify(n.path || [])] = n.ratio;
                keep(n.a);
                keep(n.b);
            }
        };
        if (dragging)
            keep(root);
        const used = [];
        const build = n => {
            if (!n)
                return null;
            if (n.dir) {
                const a = build(n.a), b = build(n.b);
                if (!a || !b)
                    return a || b;
                const k = JSON.stringify(n.path || []);
                return { dir: n.dir, ratio: k in ratios ? ratios[k] : n.ratio, path: n.path || [], a: a, b: b };
            }
            if (!n.terminal)
                return null;
            let v = old[n.terminal];
            if (v) {
                delete old[n.terminal];
                adopt(v);
            } else {
                v = newView(Object.assign(props(n), { modeTerminal: n.terminal }));
            }
            v.modePane = n.id;
            used.push(v);
            return { view: v };
        };
        const next = build(tree);
        if (!next)
            return false;
        const hadFocus = active !== null && active.activeFocus;
        root = next;
        // herdr confirmed the choice: its own focus moves are followed again
        if (chosen !== null && chosen.modePane === focusedPane)
            chosen = null;
        const recent = chosen !== null && used.indexOf(chosen) >= 0 && Date.now() - chosenAt < 1500;
        active = recent ? chosen : used.find(v => v.modePane === focusedPane) || used[0];
        zoomed = zoomedTab && used.length > 1 ? active : null;
        layout();
        if (hadFocus)
            focusActive();
        return true;
    }
    // A new terminal in the place of one that ended (a pane of herdr whose client left: attached again), same focus
    function renew(v, props) {
        const f = find(v);
        if (!f)
            return null;
        const n = newView(props);
        const had = v.activeFocus;
        replace(v, n);
        if (chosen === v)
            chosen = n;
        v.destroy();
        if (had || (shown && active === n))
            n.forceActiveFocus();
        return n;
    }
}
