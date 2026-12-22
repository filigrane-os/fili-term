//! `TerminalView` (QML: `TerminalView {}` in Fili.Term): one terminal session painted with `QPainter`.
//!
//! The session lives in the daemon (daemon/src/session.rs); this item receives the damaged lines of the screen over
//! the daemon's socket, paints those lines, and sends keys, mouse reports, size and scroll requests back. A reader
//! thread parses the daemon's messages and hands them to the Qt thread; frames are acknowledged once painted, so the
//! daemon never sends faster than the window paints.
// Pixel and cell geometry: rows, columns, pixels and colours move between u16, i32, usize and f64 all the time,
// always in ranges a screen bounds (thousands at most)
#![allow(clippy::cast_possible_truncation, clippy::cast_possible_wrap, clippy::cast_sign_loss, clippy::cast_precision_loss)]

use std::collections::HashMap;
use std::fmt::Write as _;
use std::os::unix::net::UnixStream;
use std::pin::Pin;
use std::time::Instant;

use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::{
    KeyboardModifiers, MouseButton, MouseButtons, QColor, QFont, QFontHintingPreference, QFontSpacingType, QFontStyleHint,
    QFontStyleStrategy, QPen, QPoint, QPointF, QRect, QRectF, QSize, QString, QStringList, QVariant,
};

use super::i18n::tr;
use crate::proto::{self, Reader};

#[cxx_qt::bridge]
pub mod qobject {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qstringlist.h");
        type QStringList = cxx_qt_lib::QStringList;
        include!("cxx-qt-lib/qrect.h");
        type QRect = cxx_qt_lib::QRect;
        include!("cxx-qt-lib/qrectf.h");
        type QRectF = cxx_qt_lib::QRectF;
        include!("cxx-qt-lib/qpoint.h");
        type QPoint = cxx_qt_lib::QPoint;
        include!("cxx-qt-lib/qpointf.h");
        type QPointF = cxx_qt_lib::QPointF;
        include!("cxx-qt-lib/qsize.h");
        type QSize = cxx_qt_lib::QSize;
        include!("cxx-qt-lib/qcolor.h");
        type QColor = cxx_qt_lib::QColor;
        include!("cxx-qt-lib/qfont.h");
        type QFont = cxx_qt_lib::QFont;
        include!("cxx-qt-lib/qpainter.h");
        type QPainter = cxx_qt_lib::QPainter;
        include!("cxx-qt-lib/qvariant.h");
        type QVariant = cxx_qt_lib::QVariant;
    }

    #[namespace = "Qt"]
    unsafe extern "C++" {
        include!("cxx-qt-lib/qt.h");
        type KeyboardModifiers = cxx_qt_lib::KeyboardModifiers;
        type MouseButtons = cxx_qt_lib::MouseButtons;
        type MouseButton = cxx_qt_lib::MouseButton;
    }

    // Qt classes cxx-qt-lib does not wrap: declared here, bound straight to Qt's own members
    unsafe extern "C++" {
        include!(<QtGui/QKeyEvent>);
        type QKeyEvent;
        type QMouseEvent;
        type QWheelEvent;
        type QInputMethodEvent;
        type QFocusEvent;

        fn key(self: &QKeyEvent) -> i32;
        fn modifiers(self: &QKeyEvent) -> KeyboardModifiers;
        fn text(self: &QKeyEvent) -> QString;
        fn accept(self: Pin<&mut QKeyEvent>);
        fn ignore(self: Pin<&mut QKeyEvent>);

        fn position(self: &QMouseEvent) -> QPointF;
        fn button(self: &QMouseEvent) -> MouseButton;
        fn buttons(self: &QMouseEvent) -> MouseButtons;
        fn modifiers(self: &QMouseEvent) -> KeyboardModifiers;

        #[cxx_name = "angleDelta"]
        fn angle_delta(self: &QWheelEvent) -> QPoint;
        #[cxx_name = "pixelDelta"]
        fn pixel_delta(self: &QWheelEvent) -> QPoint;
        fn position(self: &QWheelEvent) -> QPointF;
        fn modifiers(self: &QWheelEvent) -> KeyboardModifiers;

        #[cxx_name = "commitString"]
        fn commit_string(self: &QInputMethodEvent) -> &QString;
        #[cxx_name = "preeditString"]
        fn preedit_string(self: &QInputMethodEvent) -> &QString;
        fn accept(self: Pin<&mut QInputMethodEvent>);

        include!(<QtGui/QFontMetricsF>);
        type QFontMetricsF;
        #[cxx_name = "horizontalAdvance"]
        fn horizontal_advance(self: &QFontMetricsF, text: &QString, length: i32) -> f64;
        fn ascent(self: &QFontMetricsF) -> f64;
        fn height(self: &QFontMetricsF) -> f64;
        #[cxx_name = "inFontUcs4"]
        fn in_font_ucs4(self: &QFontMetricsF, ucs4: u32) -> bool;

        include!(<QtGui/QClipboard>);
        type QClipboard;
        #[cxx_name = "setText"]
        fn set_text(self: Pin<&mut QClipboard>, text: &QString, mode: ClipboardMode);
        fn text(self: &QClipboard, mode: ClipboardMode) -> QString;
        include!(<QtGui/QGuiApplication>);
        #[cxx_name = "QGuiApplication"]
        type GuiApplication;
        #[Self = "GuiApplication"]
        fn clipboard() -> *mut QClipboard;
    }

    #[namespace = "rust::cxxqtlib1"]
    unsafe extern "C++" {
        include!("cxx-qt-lib/common.h");
        #[cxx_name = "make_unique"]
        fn font_metrics_new(font: &QFont) -> UniquePtr<QFontMetricsF>;
    }

    /// Qt::InputMethodQuery (the values the terminal answers)
    #[namespace = "Qt"]
    #[repr(i32)]
    enum InputMethodQuery {
        ImEnabled = 0x1,
        ImCursorRectangle = 0x2,
        ImFont = 0x4,
        ImHints = 0x100,
    }

    unsafe extern "C++" {
        #[namespace = "Qt"]
        type InputMethodQuery;
    }

    #[namespace = "QClipboard"]
    unsafe extern "C++" {
        #[cxx_name = "Mode"]
        type ClipboardMode = super::ClipboardMode;
    }

    unsafe extern "C++Qt" {
        include!(<QtQuick/QQuickPaintedItem>);
        #[qobject]
        type QQuickPaintedItem;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[base = QQuickPaintedItem]
        #[qproperty(i32, session_id, cxx_name = "sessionId")]
        #[qproperty(QString, cwd)]
        #[qproperty(QStringList, command)]
        #[qproperty(QString, font_family, cxx_name = "fontFamily")]
        #[qproperty(i32, font_pixel_size, cxx_name = "fontPixelSize")]
        #[qproperty(i32, padding)]
        #[qproperty(bool, shift_enter_csi_u, cxx_name = "shiftEnterCsiU")]
        /// Extra pixels of height per line (half above the text, half below), so a block's hairline does not touch text
        #[qproperty(i32, line_spacing, cxx_name = "lineSpacing")]
        #[qproperty(QString, title)]
        #[qproperty(i32, scroll_offset, cxx_name = "scrollOffset")]
        #[qproperty(i32, history_size, cxx_name = "historySize")]
        /// Columns and rows of the grid
        #[qproperty(i32, columns)]
        #[qproperty(i32, lines)]
        /// "fg bg selection cursor c0 … c15" (#rrggbb), from the theme
        #[qproperty(QString, colors)]
        /// Changes with each change of the command blocks (on screen or their state): hover strip, menus
        #[qproperty(i32, blocks_revision, cxx_name = "blocksRevision")]
        /// Search in the history: matches found, position of the current one (1-based, 0: none), search open
        #[qproperty(i32, search_count, cxx_name = "searchCount")]
        #[qproperty(i32, search_position, cxx_name = "searchPosition")]
        #[qproperty(bool, search_active, cxx_name = "searchActive")]
        /// Name of the process in the foreground of the terminal ("zsh" at the prompt, "herdr", "nvim"…)
        #[qproperty(QString, foreground)]
        /// Line that resumes the agent conversation of a restored pane, typed at its first prompt (see resume.rs)
        #[qproperty(QString, resume)]
        /// A tab of herdr: the left button selects text even when the program takes the mouse
        #[qproperty(bool, select_first, cxx_name = "selectFirst")]
        /// Right click as herdr's client has it (a tab of herdr): the menu always, even when the program takes the mouse,
        /// unless the modifiers of passMods are held (herdr's right_click_passthrough_modifier; 0: never)
        #[qproperty(bool, menu_first, cxx_name = "menuFirst")]
        #[qproperty(i32, pass_mods, cxx_name = "passMods")]
        /// The program draws a whole screen on the main one (proto::NEW_PRIMARY_SCREEN): herdr's terminal attach
        #[qproperty(bool, primary_screen, cxx_name = "primaryScreen")]
        /// A program draws on the alternate screen (nvim, htop…): there are no command blocks then
        #[qproperty(bool, alt_screen, cxx_name = "altScreen")]
        /// Height of a row in pixels (the journal lines up with the rows)
        #[qproperty(i32, cell_height, cxx_name = "cellHeight")]
        /// The AI agent in the foreground ("claude", "codex"…, "" for none: see agents.rs) and its state ("working",
        /// "blocked", "done", "idle"; "" without an agent), updated by agentTick
        #[qproperty(QString, agent)]
        #[qproperty(QString, agent_state, cxx_name = "agentState")]
        type TerminalView = super::TerminalViewRust;

        /// The shell ended (status), or the daemon went away (-1)
        #[qsignal]
        fn exited(self: Pin<&mut TerminalView>, status: i32);
        #[qsignal]
        fn bell(self: Pin<&mut TerminalView>);
        /// A command that was running ended (one seen running, so not the old ones of a reattached session)
        #[qsignal]
        #[cxx_name = "commandFinished"]
        fn command_finished(self: Pin<&mut TerminalView>, command: &QString, exit: i32, duration: i32);
        /// What the user typed or pasted here (text, and whether it was a paste): the window sends it to the other
        /// panes of the tab while it types in every pane
        #[qsignal]
        fn typed(self: Pin<&mut TerminalView>, text: &QString, paste: bool);
        /// Right click not taken by the program (no mouse reporting, or Shift held): the window opens its menu there
        #[qsignal]
        #[cxx_name = "contextRequested"]
        fn context_requested(self: Pin<&mut TerminalView>, x: f64, y: f64);
        /// The history and screen were written to a file (editScrollback): the editor's command line, a JSON list
        #[qsignal]
        #[cxx_name = "scrollbackReady"]
        fn scrollback_ready(self: Pin<&mut TerminalView>, argv: &QString);

        #[qinvokable]
        fn copy(self: Pin<&mut TerminalView>);
        #[qinvokable]
        fn paste(self: Pin<&mut TerminalView>);
        /// Paste the clipboard on one line: each line trimmed, joined with one space (text copied from a program that
        /// wraps its own lines, such as an agent's)
        #[qinvokable]
        #[cxx_name = "pasteOneLine"]
        fn paste_one_line(self: Pin<&mut TerminalView>);
        #[qinvokable]
        #[cxx_name = "scrollPage"]
        /// -2 top of the history, -1 page up, 1 page down, 0 or 2 back to the bottom
        fn scroll_page(self: Pin<&mut TerminalView>, direction: i32);
        /// Hang the session up (its tab or window closes)
        #[qinvokable]
        #[cxx_name = "closeSession"]
        fn close_session(self: Pin<&mut TerminalView>);
        /// The tab is shown or hidden (a hidden tab keeps no screen-sized image)
        #[qinvokable]
        #[cxx_name = "setShown"]
        fn set_shown(self: Pin<&mut TerminalView>, shown: bool);

        /// Command block under a point (y in the item), JSON {id, top, bottom, outputTop, state, exit, duration,
        /// command, cwd} (pixels; outputTop -1: no output), "" when none
        #[qinvokable]
        #[cxx_name = "blockAt"]
        fn block_at(self: &TerminalView, y: f64) -> QString;
        /// Latest block that ran a command (0: none)
        /// What the assistant may know of this terminal (context file): session, directory, last commands
        #[qinvokable]
        #[cxx_name = "contextJson"]
        fn context_json(self: &TerminalView) -> QString;
        #[qinvokable]
        #[cxx_name = "lastBlock"]
        fn last_block(self: &TerminalView) -> i32;
        /// Copy a block's output (part 0) or the whole block, prompt and command included (part 1)
        #[qinvokable]
        #[cxx_name = "copyBlock"]
        fn copy_block(self: Pin<&mut TerminalView>, id: i32, part: i32);
        #[qinvokable]
        #[cxx_name = "copyCommand"]
        fn copy_command(self: Pin<&mut TerminalView>, id: i32);
        /// Run a block's command again (only while the shell waits at its prompt)
        #[qinvokable]
        #[cxx_name = "rerunBlock"]
        fn rerun_block(self: Pin<&mut TerminalView>, id: i32);
        #[qinvokable]
        #[cxx_name = "canRerun"]
        fn can_rerun(self: &TerminalView) -> bool;
        /// Open a block's output in the default editor ($VISUAL, $EDITOR, else nvim), in a new tab
        #[qinvokable]
        #[cxx_name = "editBlock"]
        fn edit_block(self: Pin<&mut TerminalView>, id: i32);
        /// Write the whole history and the screen to a private file, then signal scrollbackReady with the editor's
        /// command line on it (the window opens it in a pane)
        #[qinvokable]
        #[cxx_name = "editScrollback"]
        fn edit_scrollback(self: Pin<&mut TerminalView>);
        /// Text typed (as keys) or pasted (in this terminal's own paste mode) in another pane, sent to this one
        #[qinvokable]
        #[cxx_name = "sendTyped"]
        fn send_typed(self: Pin<&mut TerminalView>, text: &QString);
        #[qinvokable]
        #[cxx_name = "sendPasted"]
        fn send_pasted(self: Pin<&mut TerminalView>, text: &QString);
        /// The command blocks on screen for the journal margin, JSON [{id, start, end, state, exit, ms, at, command}]; rows
        /// of the view, start negative when the block began above it
        #[qinvokable]
        #[cxx_name = "journalJson"]
        fn journal_json(self: &TerminalView) -> QString;
        /// Once a second from the window: the agent's state from its screen and output (`watched`: someone looks at
        /// this pane)
        #[qinvokable]
        #[cxx_name = "agentTick"]
        fn agent_tick(self: Pin<&mut TerminalView>, watched: bool);
        /// A state reported by the agent's hooks (`fili-term report`), with its name when given
        #[qinvokable]
        #[cxx_name = "agentReport"]
        fn agent_report(self: Pin<&mut TerminalView>, state: &QString, agent: &QString);
        /// The line that resumes the pane's agent conversation ("" without one), for the saved layout
        #[qinvokable]
        #[cxx_name = "resumeLine"]
        fn resume_line(self: &TerminalView) -> QString;
        /// Command line being run now ("" at a prompt), for the tab
        #[qinvokable]
        #[cxx_name = "runningCommand"]
        fn running_command(self: &TerminalView) -> QString;
        /// Scroll to the command before (-1) or after (1) the one at the top of the view
        #[qinvokable]
        #[cxx_name = "jumpBlock"]
        fn jump_block(self: Pin<&mut TerminalView>, direction: i32);
        /// Search the history for a text (smart case); an empty text ends the search
        #[qinvokable]
        fn search(self: Pin<&mut TerminalView>, text: &QString);
        /// Hover with Ctrl held: underline the link under the point (item coordinates) and say whether there is one
        #[qinvokable]
        #[cxx_name = "linkAt"]
        fn link_at(self: Pin<&mut TerminalView>, x: f64, y: f64, ctrl: bool) -> bool;
        /// Files dropped on the terminal (addresses, one per line): their paths are typed at the prompt, quoted
        #[qinvokable]
        #[cxx_name = "dropPaths"]
        fn drop_paths(self: Pin<&mut TerminalView>, urls: &QString);
        /// Scroll so that this many lines of history are above the view's bottom (the scroll bar's handle)
        #[qinvokable]
        #[cxx_name = "scrollToOffset"]
        fn scroll_to_offset(self: Pin<&mut TerminalView>, offset: i32);
        /// Go to the next (1) or previous (-1) match
        #[qinvokable]
        #[cxx_name = "searchStep"]
        fn search_step(self: Pin<&mut TerminalView>, direction: i32);
        /// End the search: the highlights go away
        #[qinvokable]
        #[cxx_name = "searchClose"]
        fn search_close(self: Pin<&mut TerminalView>);
        /// Process in the foreground (its pid): Integrate replaces a herdr client started by hand
        #[qinvokable]
        #[cxx_name = "foregroundPid"]
        fn foreground_pid(self: &TerminalView) -> i32;
    }

    unsafe extern "RustQt" {
        #[cxx_override]
        unsafe fn paint(self: Pin<&mut TerminalView>, painter: *mut QPainter);
        #[cxx_override]
        #[cxx_name = "componentComplete"]
        fn component_complete(self: Pin<&mut TerminalView>);
        #[cxx_override]
        #[cxx_name = "geometryChange"]
        fn geometry_change(self: Pin<&mut TerminalView>, new_geometry: &QRectF, old_geometry: &QRectF);
        #[cxx_override]
        #[cxx_name = "keyPressEvent"]
        unsafe fn key_press_event(self: Pin<&mut TerminalView>, event: *mut QKeyEvent);
        #[cxx_override]
        #[cxx_name = "inputMethodEvent"]
        unsafe fn input_method_event(self: Pin<&mut TerminalView>, event: *mut QInputMethodEvent);
        #[cxx_override]
        #[cxx_name = "inputMethodQuery"]
        fn input_method_query(self: &TerminalView, query: InputMethodQuery) -> QVariant;
        #[cxx_override]
        #[cxx_name = "focusInEvent"]
        unsafe fn focus_in_event(self: Pin<&mut TerminalView>, event: *mut QFocusEvent);
        #[cxx_override]
        #[cxx_name = "focusOutEvent"]
        unsafe fn focus_out_event(self: Pin<&mut TerminalView>, event: *mut QFocusEvent);
        #[cxx_override]
        #[cxx_name = "mousePressEvent"]
        unsafe fn mouse_press_event(self: Pin<&mut TerminalView>, event: *mut QMouseEvent);
        #[cxx_override]
        #[cxx_name = "mouseMoveEvent"]
        unsafe fn mouse_move_event(self: Pin<&mut TerminalView>, event: *mut QMouseEvent);
        #[cxx_override]
        #[cxx_name = "mouseReleaseEvent"]
        unsafe fn mouse_release_event(self: Pin<&mut TerminalView>, event: *mut QMouseEvent);
        #[cxx_override]
        #[cxx_name = "mouseDoubleClickEvent"]
        unsafe fn mouse_double_click_event(self: Pin<&mut TerminalView>, event: *mut QMouseEvent);
        #[cxx_override]
        #[cxx_name = "wheelEvent"]
        unsafe fn wheel_event(self: Pin<&mut TerminalView>, event: *mut QWheelEvent);

        #[inherit]
        #[cxx_name = "componentComplete"]
        fn component_complete_super(self: Pin<&mut TerminalView>);
        #[inherit]
        #[cxx_name = "geometryChange"]
        fn geometry_change_super(self: Pin<&mut TerminalView>, new_geometry: &QRectF, old_geometry: &QRectF);
        #[inherit]
        #[cxx_name = "inputMethodQuery"]
        fn input_method_query_super(self: &TerminalView, query: InputMethodQuery) -> QVariant;
        #[inherit]
        fn update(self: Pin<&mut TerminalView>, rect: &QRect);
        #[inherit]
        fn width(self: &TerminalView) -> f64;
        #[inherit]
        fn height(self: &TerminalView) -> f64;
        #[inherit]
        #[cxx_name = "setAcceptedMouseButtons"]
        fn set_accepted_mouse_buttons(self: Pin<&mut TerminalView>, buttons: MouseButtons);
        #[inherit]
        #[cxx_name = "setOpaquePainting"]
        fn set_opaque_painting(self: Pin<&mut TerminalView>, opaque: bool);
        #[inherit]
        #[cxx_name = "setFillColor"]
        fn set_fill_color(self: Pin<&mut TerminalView>, color: &QColor);
        #[inherit]
        #[cxx_name = "setTextureSize"]
        fn set_texture_size(self: Pin<&mut TerminalView>, size: &QSize);
        #[inherit]
        #[cxx_name = "setActiveFocusOnTab"]
        fn set_active_focus_on_tab(self: Pin<&mut TerminalView>, on: bool);
        #[inherit]
        #[cxx_name = "forceActiveFocus"]
        fn force_active_focus(self: Pin<&mut TerminalView>);
    }

    impl cxx_qt::Threading for TerminalView {}
    impl cxx_qt::Constructor<()> for TerminalView {}
}

use qobject::InputMethodQuery;

/// `QClipboard::Mode`, a class-nested enum cxx cannot declare itself: same layout (an int), named by its C++ path
#[repr(transparent)]
#[derive(Clone, Copy)]
pub struct ClipboardMode(i32);

impl ClipboardMode {
    #[allow(non_upper_case_globals)]
    pub const Clipboard: Self = Self(0);
    #[allow(non_upper_case_globals)]
    pub const Selection: Self = Self(1);
}

// SAFETY: QClipboard::Mode is a plain enum of int size, trivially copyable
unsafe impl cxx::ExternType for ClipboardMode {
    type Id = cxx::type_id!("QClipboard::Mode");
    type Kind = cxx::kind::Trivial;
}

// Message kinds and bits shared with the daemon (alacritty_terminal's TermMode and cell Flags)
mod mode {
    pub const APP_CURSOR: u32 = 1 << 1;
    pub const MOUSE_REPORT_CLICK: u32 = 1 << 3;
    pub const BRACKETED_PASTE: u32 = 1 << 4;
    pub const SGR_MOUSE: u32 = 1 << 5;
    pub const MOUSE_MOTION: u32 = 1 << 6;
    pub const FOCUS_IN_OUT: u32 = 1 << 11;
    pub const ALT_SCREEN: u32 = 1 << 12;
    pub const MOUSE_DRAG: u32 = 1 << 13;
    pub const ALTERNATE_SCROLL: u32 = 1 << 15;
    pub const MOUSE_MODE: u32 = MOUSE_REPORT_CLICK | MOUSE_MOTION | MOUSE_DRAG;
}
mod flags {
    pub const INVERSE: u16 = 1;
    pub const BOLD: u16 = 2;
    pub const ITALIC: u16 = 4;
    pub const UNDERLINE: u16 = 8;
    pub const WRAPLINE: u16 = 0x10;
    pub const WIDE_CHAR: u16 = 0x20;
    pub const WIDE_CHAR_SPACER: u16 = 0x40;
    pub const DIM: u16 = 0x80;
    pub const HIDDEN: u16 = 0x100;
    pub const STRIKEOUT: u16 = 0x200;
    pub const LEADING_WIDE_CHAR_SPACER: u16 = 0x400;
    pub const DOUBLE_UNDERLINE: u16 = 0x800;
    pub const ALL_UNDERLINES: u16 = UNDERLINE | DOUBLE_UNDERLINE | 0x1000 | 0x2000 | 0x4000;
    pub const SPACERS: u16 = WIDE_CHAR_SPACER | LEADING_WIDE_CHAR_SPACER;
}

/// Colours of the terminal: the 16 ANSI colours, text, background, selection and cursor. Set by QML (`colors`, from
/// the theme: FiliTheme.terminalColors); the defaults are the dark palette of Filigrane's foot theme.
#[derive(Clone, Copy)]
struct Pal {
    ansi: [u32; 16],
    fg: u32,
    bg: u32,
    selection: u32,
    cursor: u32,
}

impl Default for Pal {
    fn default() -> Self {
        Self {
            ansi: [
                0x002d_3744,
                0x00c9_8f93,
                0x00a3_bfa8,
                0x00d2_bf92,
                0x009d_bbd6,
                0x00b3_a8c9,
                0x0095_c0c6,
                0x00a9_b8c8,
                0x005f_7894,
                0x00d9_a5a9,
                0x00b8_d0bc,
                0x00e0_d0a8,
                0x00b9_d0e4,
                0x00c6_bdd8,
                0x00ad_d2d7,
                0x00db_e7f4,
            ],
            fg: 0x00db_e7f4,
            bg: 0x001c_222b,
            selection: 0x003c_4858,
            cursor: 0x00db_e7f4,
        }
    }
}

impl Pal {
    /// "fg bg selection cursor c0 … c15"; None unless all 20 colours are valid
    fn parse(text: &str) -> Option<Self> {
        // #rgb, #rrggbb or #aarrggbb (alpha dropped: the terminal is opaque)
        let hex = |c: &str| -> Option<u32> {
            let h = c.strip_prefix('#')?;
            let v = u32::from_str_radix(h, 16).ok()?;
            match h.len() {
                3 => Some(((((v >> 8) & 0xf) * 0x11) << 16) | ((((v >> 4) & 0xf) * 0x11) << 8) | ((v & 0xf) * 0x11)),
                6 | 8 => Some(v & 0xff_ffff),
                _ => None,
            }
        };
        let v: Vec<u32> = text.split_whitespace().map(hex).collect::<Option<_>>()?;
        if v.len() != 20 {
            return None;
        }
        let mut ansi = [0; 16];
        ansi.copy_from_slice(&v[4..]);
        Some(Self { ansi, fg: v[0], bg: v[1], selection: v[2], cursor: v[3] })
    }
}

// Qt::Key values and modifier bits
mod key {
    pub const ESCAPE: i32 = 0x0100_0000;
    pub const TAB: i32 = 0x0100_0001;
    pub const BACKTAB: i32 = 0x0100_0002;
    pub const BACKSPACE: i32 = 0x0100_0003;
    pub const RETURN: i32 = 0x0100_0004;
    pub const ENTER: i32 = 0x0100_0005;
    pub const INSERT: i32 = 0x0100_0006;
    pub const DELETE: i32 = 0x0100_0007;
    pub const HOME: i32 = 0x0100_0010;
    pub const END: i32 = 0x0100_0011;
    pub const LEFT: i32 = 0x0100_0012;
    pub const UP: i32 = 0x0100_0013;
    pub const RIGHT: i32 = 0x0100_0014;
    pub const DOWN: i32 = 0x0100_0015;
    pub const PAGE_UP: i32 = 0x0100_0016;
    pub const PAGE_DOWN: i32 = 0x0100_0017;
    pub const F1: i32 = 0x0100_0030;
    pub const F12: i32 = 0x0100_003b;
    pub const SHIFT: u32 = 0x0200_0000;
    pub const CONTROL: u32 = 0x0400_0000;
    pub const ALT: u32 = 0x0800_0000;
}

fn rgb(v: u32) -> QColor {
    QColor::from_rgb((v >> 16 & 0xff) as i32, (v >> 8 & 0xff) as i32, (v & 0xff) as i32)
}

/// a over b by t (0: b, 1: a)
// the usual names of a blend: the colours, the weight and the channels
#[allow(clippy::many_single_char_names)]
fn mix(a: u32, b: u32, t: f64) -> u32 {
    let c = |s: u32| {
        let (x, y) = (f64::from(a >> s & 0xff), f64::from(b >> s & 0xff));
        ((x * t + y * (1.0 - t)).round() as u32 & 0xff) << s
    };
    c(16) | c(8) | c(0)
}

/// 850 ms, 3.4 s, 2 min 05 s, 1 h 02 min
pub fn human_duration(ms: u32) -> String {
    let s = ms / 1000;
    if ms < 1000 {
        format!("{ms} ms")
    } else if s < 60 {
        tr("%1.%2 s").replace("%1", &s.to_string()).replace("%2", &(ms % 1000 / 100).to_string())
    } else if s < 3600 {
        format!("{} min {:02} s", s / 60, s % 60)
    } else {
        format!("{} h {:02} min", s / 3600, s % 3600 / 60)
    }
}

pub(crate) fn json_string(s: &str) -> String {
    let mut o = String::with_capacity(s.len() + 2);
    o.push('"');
    for c in s.chars() {
        match c {
            '"' => o.push_str("\\\""),
            '\\' => o.push_str("\\\\"),
            c if (c as u32) < 0x20 => {
                let _ = write!(o, "\\u{:04x}", c as u32);
            }
            c => o.push(c),
        }
    }
    o.push('"');
    o
}

fn dim(v: u32) -> u32 {
    let c = |s: u32| ((v >> s & 0xff) * 2 / 3) << s;
    c(16) | c(8) | c(0)
}

/// Colour of the 256-colour palette
fn palette(i: u32, pal: &Pal) -> u32 {
    match i {
        0..=15 => pal.ansi[i as usize],
        16..=231 => {
            const STEPS: [u32; 6] = [0, 95, 135, 175, 215, 255];
            let i = i - 16;
            STEPS[(i / 36) as usize] << 16 | STEPS[(i / 6 % 6) as usize] << 8 | STEPS[(i % 6) as usize]
        }
        _ => {
            let g = 8 + 10 * (i.min(255) - 232);
            g << 16 | g << 8 | g
        }
    }
}

/// Wire colour (see daemon `color`) → 0xRRGGBB
fn resolve(c: u32, pal: &Pal) -> u32 {
    let (tag, v) = (c >> 24, c & 0xff_ffff);
    match tag {
        0 => v,
        2 => palette(v & 0xff, pal),
        _ => match v {
            0..=15 => pal.ansi[v as usize],
            257 => pal.bg,
            259..=266 => dim(pal.ansi[(v - 259) as usize]),
            268 => dim(pal.fg),
            _ => pal.fg,
        },
    }
}

#[derive(Clone, Copy)]
struct Cell {
    c: char,
    fg: u32,
    bg: u32,
    flags: u16,
    extra: bool,
}

impl Default for Cell {
    fn default() -> Self {
        Self { c: ' ', fg: 0x0100_0100, bg: 0x0100_0101, flags: 0, extra: false }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq)]
struct Pos {
    col: i32,
    line: i32,
}

/// A line of a frame: its number, its cells and the hyperlinks in it (column, address)
type FrameLine = (usize, Vec<Cell>, Vec<(usize, String)>);

/// A FRAME message decoded by the reader thread
struct Frame {
    cols: usize,
    rows: usize,
    mode: u32,
    cursor_col: i32,
    cursor_line: i32,
    cursor_shape: u8,
    offset: i32,
    history: i32,
    lines: Vec<FrameLine>,
    blocks: Vec<Shown>,
    found: Vec<Found>,
}

/// A match of the search on screen: a row of the view and its columns (inclusive)
#[derive(Clone, Copy, PartialEq, Debug)]
struct Found {
    row: i32,
    from: i32,
    to: i32,
    current: bool,
}

/// A command block on screen (rows of the view; start may be above it, output is `i32::MIN` when there is none)
#[derive(Clone, Copy, PartialEq, Debug)]
struct Shown {
    start: i32,
    output: i32,
    end: i32,
    id: u32,
}

/// What the daemon said of a block
#[derive(Clone, Default)]
struct BlockInfo {
    /// When the command was launched, seconds since the epoch (None from an older daemon)
    started: Option<u32>,
    /// 0 prompt, 1 running, 2 done
    state: u8,
    exit: Option<i32>,
    duration: Option<u32>,
    command: String,
    cwd: String,
}

/// What to do with a block's text when the daemon sends it
enum TextUse {
    Clipboard,
    /// A selection just made: primary selection and clipboard
    Publish,
    /// The output of a block, to edit
    Edit(u32),
    /// The whole history and screen, to edit in a pane
    Scrollback,
}

enum Message {
    Session(u32),
    Frame(Frame),
    Title(String),
    Clipboard(String),
    Bell,
    Exit(i32),
    Block(u32, BlockInfo),
    Cwd(String),
    SearchState(u32, u32, bool),
    BlockText(u32, String),
    Foreground(u32, String),
    Gone,
}

/// Socket to the daemon; shutting it down ends the reader thread
struct Conn(UnixStream);

impl Drop for Conn {
    fn drop(&mut self) {
        let _ = self.0.shutdown(std::net::Shutdown::Both);
    }
}

/// Regular, bold, italic, bold italic (index: bold + 2 × italic), and the metrics of the regular face
pub struct Fonts {
    faces: [QFont; 4],
    metrics: cxx::UniquePtr<qobject::QFontMetricsF>,
}

// the state of the item as QML sees it: each flag is a property
#[allow(clippy::struct_excessive_bools)]
pub struct TerminalViewRust {
    alt_screen: bool,
    cell_height: i32,
    agent: QString,
    agent_state: QString,
    tracker: super::agents::Tracker,
    /// The agent named by a hook while the foreground process is not one of the known programs
    reported_agent: String,
    /// The foreground process when the hook reported (the name goes with it)
    reported_pid: u32,
    /// Last key, paste, resize or scroll sent: output right after it is no agent's work
    quiet_at: std::cell::Cell<Option<Instant>>,
    select_first: bool,
    menu_first: bool,
    pass_mods: i32,
    primary_screen: bool,
    /// The right press opened the menu: its release is not the program's
    menu_press: bool,
    session_id: i32,
    cwd: QString,
    command: QStringList,
    font_family: QString,
    font_pixel_size: i32,
    padding: i32,
    shift_enter_csi_u: bool,
    line_spacing: i32,
    title: QString,
    scroll_offset: i32,
    history_size: i32,
    columns: i32,
    lines: i32,
    colors: QString,
    pal: Pal,

    conn: Option<Conn>,
    complete: bool,
    need_ack: bool,
    full: bool,
    fonts: Option<Fonts>,
    cw: i32,
    ch: i32,
    ascent: i32,
    cols: usize,
    rows: usize,
    want_cols: usize,
    want_rows: usize,
    cells: Vec<Cell>,
    extras: HashMap<usize, String>,
    mode: u32,
    cur_col: i32,
    cur_line: i32,
    cur_shape: u8,
    focused: bool,
    preedit: String,
    selecting: bool,
    has_selection: bool,
    sel_a: Pos,
    sel_b: Pos,
    // Block selection (Ctrl + drag): the columns between sel_a and sel_b on each line, not the text in between
    sel_block: bool,
    // Ctrl pressed on an address: opened on release if the pointer did not drag a block
    press_url: Option<String>,
    last_mouse: Pos,
    in_font: HashMap<char, bool>,
    blocks_revision: i32,
    search_count: i32,
    search_position: i32,
    search_active: bool,
    foreground: QString,
    resume: QString,
    /// Process in the foreground (Integrate replaces a herdr client started by hand)
    foreground_pid: u32,
    shown_blocks: Vec<Shown>,
    /// Link under the pointer while Ctrl is held: its address and the cells to underline (row, first, last column)
    link_url: String,
    link: Vec<(i32, i32, i32)>,
    found: Vec<Found>,
    /// `found` by row of the view, for painting
    found_rows: Vec<Vec<Found>>,
    block_info: HashMap<u32, BlockInfo>,
    requests: HashMap<u32, TextUse>,
    next_request: u32,
    // FILI_TERM_TRACE=1: keystroke → paint latency and frame sizes on stderr
    trace: bool,
    key_at: Option<Instant>,
}

impl Default for TerminalViewRust {
    fn default() -> Self {
        Self {
            select_first: false,
            menu_first: false,
            pass_mods: 0,
            primary_screen: false,
            menu_press: false,
            session_id: 0,
            cwd: QString::default(),
            command: QStringList::default(),
            font_family: QString::from("JetBrains Mono"),
            font_pixel_size: 12,
            padding: 10,
            shift_enter_csi_u: false,
            line_spacing: 0,
            title: QString::default(),
            scroll_offset: 0,
            history_size: 0,
            columns: 0,
            lines: 0,
            colors: QString::default(),
            pal: Pal::default(),
            conn: None,
            complete: false,
            need_ack: false,
            full: true,
            fonts: None,
            cw: 7,
            ch: 15,
            ascent: 11,
            cols: 0,
            rows: 0,
            want_cols: 0,
            want_rows: 0,
            cells: Vec::new(),
            extras: HashMap::new(),
            mode: 0,
            cur_col: 0,
            cur_line: -1,
            cur_shape: 1,
            focused: false,
            preedit: String::new(),
            selecting: false,
            has_selection: false,
            sel_block: false,
            press_url: None,
            sel_a: Pos::default(),
            sel_b: Pos::default(),
            last_mouse: Pos { col: -1, line: -1 },
            in_font: HashMap::new(),
            blocks_revision: 0,
            shown_blocks: Vec::new(),
            link_url: String::new(),
            link: Vec::new(),
            found: Vec::new(),
            found_rows: Vec::new(),
            search_count: 0,
            search_position: 0,
            search_active: false,
            foreground: QString::default(),
            resume: QString::default(),
            foreground_pid: 0,
            block_info: HashMap::new(),
            requests: HashMap::new(),
            next_request: 1,
            trace: std::env::var_os("FILI_TERM_TRACE").is_some(),
            key_at: None,
            alt_screen: false,
            cell_height: 15,
            agent: QString::default(),
            agent_state: QString::default(),
            tracker: super::agents::Tracker::default(),
            reported_agent: String::new(),
            reported_pid: 0,
            quiet_at: std::cell::Cell::new(None),
        }
    }
}

impl cxx_qt::Constructor<()> for qobject::TerminalView {
    type BaseArguments = ();
    type NewArguments = ();
    type InitializeArguments = ();

    fn route_arguments((): ()) -> ((), (), ()) {
        ((), (), ())
    }

    fn new((): ()) -> TerminalViewRust {
        TerminalViewRust::default()
    }

    fn initialize(mut self: Pin<&mut Self>, (): ()) {
        // Input method: enabled by the ImEnabled answer of input_method_query (QQuickItem::Flag is out of cxx's reach)
        let mut all = MouseButtons::from(MouseButton::LeftButton);
        all.set_flag(MouseButton::RightButton, true).set_flag(MouseButton::MiddleButton, true);
        self.as_mut().set_accepted_mouse_buttons(all);
        self.as_mut().set_opaque_painting(true);
        self.as_mut().set_fill_color(&rgb(Pal::default().bg));
        self.as_mut()
            .on_colors_changed(|mut v| {
                if let Some(pal) = Pal::parse(&v.colors.to_string()) {
                    v.as_mut().rust_mut().pal = pal;
                    v.as_mut().set_fill_color(&rgb(pal.bg));
                    v.as_mut().send_palette();
                    v.mark_all();
                }
            })
            .release();
        self.as_mut().set_active_focus_on_tab(true);
        self.as_mut().measure();
        self.as_mut().on_font_family_changed(qobject::TerminalView::measure).release();
        self.as_mut().on_font_pixel_size_changed(qobject::TerminalView::measure).release();
        self.as_mut()
            .on_padding_changed(|mut v| {
                if v.as_mut().compute_grid() {
                    v.as_mut().send_size();
                }
                v.mark_all();
            })
            .release();
    }
}

// ---------------------------------------------------------------- connection

fn put16(b: &mut Vec<u8>, v: usize) {
    proto::put_u16(b, v.min(u16::MAX as usize) as u16);
}

/// Reader thread: daemon messages → Qt thread
fn read_loop(mut stream: UnixStream, thread: &cxx_qt::CxxQtThread<qobject::TerminalView>) {
    loop {
        let msg = match proto::read_msg(&mut stream) {
            Ok((kind, payload)) => match decode(kind, &payload) {
                Some(m) => m,
                None => continue,
            },
            Err(_) => Message::Gone,
        };
        let gone = matches!(msg, Message::Gone | Message::Exit(_));
        if thread.queue(move |view| view.handle(msg)).is_err() || gone {
            return;
        }
    }
}

fn decode(kind: u8, payload: &[u8]) -> Option<Message> {
    let mut r = Reader::new(payload);
    Some(match kind {
        proto::SESSION => Message::Session(r.u32().ok()?),
        proto::FRAME => Message::Frame(decode_frame(&mut r).ok()?),
        proto::TITLE => Message::Title(r.string().ok()?),
        proto::CLIPBOARD => Message::Clipboard(r.string().ok()?),
        proto::BELL => Message::Bell,
        proto::EXIT => Message::Exit(r.i32().ok()?),
        proto::BLOCK => {
            let id = r.u32().ok()?;
            let state = r.u8().ok()?;
            let exit = r.i32().ok()?;
            let duration = r.u32().ok()?;
            let command = r.string().ok()?;
            let cwd = r.string().ok()?;
            // From a daemon that sends it: when the command was launched (seconds since the epoch)
            let started = r.u32().ok().filter(|t| *t != u32::MAX);
            let info = BlockInfo {
                started,
                state,
                exit: (exit != i32::MIN).then_some(exit),
                duration: (duration != u32::MAX).then_some(duration),
                command,
                cwd,
            };
            Message::Block(id, info)
        }
        proto::CWD => Message::Cwd(r.string().ok()?),
        proto::FOREGROUND => {
            let pid = r.u32().ok()?;
            Message::Foreground(pid, String::from_utf8_lossy(r.rest()).into_owned())
        }
        proto::SEARCH_STATE => Message::SearchState(r.u32().ok()?, r.u32().ok()?, r.u8().ok()? != 0),
        proto::BLOCK_TEXT => {
            let request = r.u32().ok()?;
            Message::BlockText(request, String::from_utf8_lossy(r.rest()).into_owned())
        }
        _ => return None,
    })
}

fn decode_frame(r: &mut Reader<'_>) -> std::io::Result<Frame> {
    let cols = r.u16()? as usize;
    let rows = r.u16()? as usize;
    let mode = r.u32()?;
    let cursor_col = i32::from(r.u16()?);
    let cursor_line = i32::from(r.u16()? as i16);
    let cursor_shape = r.u8()?;
    let offset = r.u32()? as i32;
    let history = r.u32()? as i32;
    r.u8()?; // full
    let count = r.u16()? as usize;
    let mut lines = Vec::with_capacity(count);
    for _ in 0..count {
        let line = r.u16()? as usize;
        let mut cells = Vec::with_capacity(cols);
        let mut extras = Vec::new();
        for col in 0..cols {
            let c = r.u32()?;
            let fg = r.u32()?;
            let bg = r.u32()?;
            let flags = r.u16()?;
            let extra = c & 0x8000_0000 != 0;
            if extra {
                let n = r.u8()?;
                let mut z = String::new();
                for _ in 0..n {
                    z.extend(char::from_u32(r.u32()?));
                }
                extras.push((col, z));
            }
            cells.push(Cell { c: char::from_u32(c & 0x1f_ffff).unwrap_or(' '), fg, bg, flags, extra });
        }
        lines.push((line, cells, extras));
    }
    let mut blocks = Vec::new();
    // Older daemons send no blocks
    if let Ok(n) = r.u16() {
        for _ in 0..n {
            let (start, output, end) = (r.i32()?, r.i32()?, r.i32()?);
            blocks.push(Shown { start, output, end, id: r.u32()? });
        }
    }
    let mut found = Vec::new();
    if let Ok(n) = r.u16() {
        for _ in 0..n {
            let (row, from, to) = (i32::from(r.u16()?), i32::from(r.u16()?), i32::from(r.u16()?));
            found.push(Found { row, from, to, current: r.u8()? != 0 });
        }
    }
    Ok(Frame { cols, rows, mode, cursor_col, cursor_line, cursor_shape, offset, history, lines, blocks, found })
}

fn sgr_or_x10(mode: u32, button: i32, col: i32, line: i32, press: bool) -> Vec<u8> {
    if mode & mode::SGR_MOUSE != 0 {
        format!("\x1b[<{button};{};{}{}", col + 1, line + 1, if press { 'M' } else { 'm' }).into_bytes()
    } else {
        let b = if press { button } else { 3 + (button & !3) };
        vec![0x1b, b'[', b'M', (32 + b).min(255) as u8, (33 + col).min(255) as u8, (33 + line).min(255) as u8]
    }
}

fn clipboard_text(mode: ClipboardMode) -> String {
    let cb = qobject::GuiApplication::clipboard();
    if cb.is_null() {
        return String::new();
    }
    // SAFETY: the application's clipboard lives as long as the application
    unsafe { (*cb).text(mode) }.to_string()
}

/// A finished selection goes to the primary selection and to the clipboard (copy on select)
/// The address around character `i` of a logical line (characters with their row and column): `http(s)://`, `ftp://`,
/// `file://` or `www.` up to the next space or quote, without the punctuation that ends a sentence. Also the cells to
/// underline, one span (row, first column, last column) per row.
/// A link found on the screen: its address and the runs it covers (line, first column, last column)
type UrlSpans = (String, Vec<(i32, i32, i32)>);

fn url_in(chars: &[(char, i32, i32)], i: usize) -> Option<UrlSpans> {
    let ends = |c: char| c <= ' ' || "\"'`<>|{}^\\".contains(c);
    if ends(chars[i].0) {
        return None;
    }
    let mut a = i;
    while a > 0 && !ends(chars[a - 1].0) {
        a -= 1;
    }
    let mut b = i;
    while b + 1 < chars.len() && !ends(chars[b + 1].0) {
        b += 1;
    }
    // Brackets that open the address, punctuation that closes the sentence (a closing bracket stays when it was opened)
    while a < b && "([".contains(chars[a].0) {
        a += 1;
    }
    while b > a {
        let t: String = chars[a..=b].iter().map(|c| c.0).collect();
        let count = |c: char| t.matches(c).count();
        let last = chars[b].0;
        let trim =
            ".,;:!?".contains(last) || (last == ')' && count(')') > count('(')) || (last == ']' && count(']') > count('['));
        if !trim {
            break;
        }
        b -= 1;
    }
    let url: String = chars[a..=b].iter().map(|c| c.0).collect();
    let scheme_end = url.find("://");
    let ok = match scheme_end {
        Some(n) => {
            n > 0 && url.len() > n + 3 && ["http", "https", "ftp", "file"].contains(&url[..n].to_ascii_lowercase().as_str())
        }
        None => url.starts_with("www.") && url[4..].contains('.') && url.len() > 8,
    };
    if !ok {
        return None;
    }
    let mut spans: Vec<(i32, i32, i32)> = Vec::new();
    for &(_, row, col) in &chars[a..=b] {
        match spans.last_mut() {
            Some(s) if s.0 == row => s.2 = col,
            _ => spans.push((row, col, col)),
        }
    }
    Some((if scheme_end.is_some() { url } else { format!("https://{url}") }, spans))
}

/// A path as one word for the shell: left alone when it has nothing special, else in single quotes
fn shell_quote(path: &str) -> String {
    if !path.is_empty() && path.chars().all(|c| c.is_ascii_alphanumeric() || "_@%+=:,./-".contains(c)) {
        path.to_string()
    } else {
        format!("'{}'", path.replace('\'', "'\\''"))
    }
}

/// The paths of dropped addresses (`file://…`, percent-encoded; a plain path is kept), quoted, each followed by a space
fn paths_to_text(urls: &str) -> String {
    let mut out = String::new();
    for line in urls.lines().map(str::trim).filter(|l| !l.is_empty()) {
        let path = match line.strip_prefix("file://") {
            Some(rest) => {
                // file://host/path: the host is empty or localhost for a local file
                let rest = rest.strip_prefix("localhost").unwrap_or(rest);
                percent_decode(rest)
            }
            None => line.to_string(),
        };
        out.push_str(&shell_quote(&path));
        out.push(' ');
    }
    out
}

fn percent_decode(s: &str) -> String {
    let b = s.as_bytes();
    let mut out = Vec::with_capacity(b.len());
    let mut i = 0;
    while i < b.len() {
        if b[i] == b'%'
            && i + 2 < b.len()
            && let Ok(v) = u8::from_str_radix(&s[i + 1..i + 3], 16)
        {
            out.push(v);
            i += 3;
        } else {
            out.push(b[i]);
            i += 1;
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

/// Write a block's output to a file and open it in the default editor, in a tab of the window in use
/// The user's editor ($VISUAL, $EDITOR, else nvim) as words, the file last
fn editor_argv(file: &std::path::Path) -> Vec<String> {
    let editor = ["VISUAL", "EDITOR"]
        .iter()
        .find_map(|v| std::env::var(v).ok().filter(|e| !e.trim().is_empty()))
        .unwrap_or_else(|| "nvim".to_string());
    let mut words: Vec<String> = editor.split_whitespace().map(str::to_string).collect();
    words.push(file.to_string_lossy().into_owned());
    words
}

/// Write a terminal's history and screen to `scrollback-<session>.txt` (0600, replaced at each use, in the runtime
/// directory) and give the editor's command line on it as a JSON list
fn scrollback_file(session: i32, text: &str) -> Option<String> {
    use std::{io::Write, os::unix::fs::OpenOptionsExt};
    let dir = proto::runtime_dir();
    std::fs::create_dir_all(&dir).ok()?;
    let file = dir.join(format!("scrollback-{}.txt", session.max(0)));
    let _ = std::fs::remove_file(&file);
    let mut f = std::fs::OpenOptions::new().write(true).create_new(true).mode(0o600).open(&file).ok()?;
    let body: String = text.lines().map(str::trim_end).collect::<Vec<_>>().join("\n");
    f.write_all(body.trim_end().as_bytes()).ok()?;
    f.write_all(b"\n").ok()?;
    let words: Vec<String> = editor_argv(&file).iter().map(|w| json_string(w)).collect();
    Some(format!("[{}]", words.join(",")))
}

fn edit_text(id: u32, text: &str) {
    let dir = proto::runtime_dir().join("edit");
    if std::fs::create_dir_all(&dir).is_err() {
        return;
    }
    let file = dir.join(format!("output-{id}.txt"));
    if std::fs::write(&file, text).is_err() {
        return;
    }
    let words = editor_argv(&file);
    let exe = std::env::current_exe().unwrap_or_else(|_| "fili-term".into());
    let _ = std::process::Command::new(exe)
        .args(["--tab", "-T", "Output", "-e"])
        .args(words)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn()
        .map(|mut c| std::thread::spawn(move || c.wait()));
}

/// Open an address with the user's default application, without waiting for it
fn open_url(url: &str) {
    let _ = std::process::Command::new("xdg-open")
        .arg(url)
        .stdin(std::process::Stdio::null())
        .stdout(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .spawn();
}

fn publish_selection(text: &str) {
    set_clipboard_text(text, ClipboardMode::Selection);
    set_clipboard_text(text, ClipboardMode::Clipboard);
}

/// Text for the clipboard (the Debug panel's Copy)
pub fn copy_to_clipboard(text: &str) {
    set_clipboard_text(text, ClipboardMode::Clipboard);
}

fn set_clipboard_text(text: &str, mode: ClipboardMode) {
    let cb = qobject::GuiApplication::clipboard();
    if cb.is_null() {
        return;
    }
    // SAFETY: as above; Qt thread
    unsafe { Pin::new_unchecked(&mut *cb) }.set_text(&QString::from(text), mode);
}

impl qobject::TerminalView {
    fn send(&self, kind: u8, payload: &[u8]) {
        if matches!(kind, proto::INPUT | proto::SCROLL | proto::RESIZE) {
            self.quiet_at.set(Some(Instant::now()));
        }
        if let Some(conn) = &self.conn {
            let _ = proto::write_msg(&mut &conn.0, kind, payload);
        }
    }

    fn send_input(mut self: Pin<&mut Self>, bytes: &[u8]) {
        if bytes.is_empty() {
            return;
        }
        if self.has_selection {
            self.as_mut().rust_mut().has_selection = false;
            self.as_mut().mark_all();
        }
        self.send(proto::INPUT, bytes);
    }

    fn size_payload(&self) -> Vec<u8> {
        let mut b = Vec::new();
        put16(&mut b, self.want_cols);
        put16(&mut b, self.want_rows);
        put16(&mut b, self.cw as usize);
        put16(&mut b, self.ch as usize);
        b
    }

    fn send_size(self: Pin<&mut Self>) {
        let b = self.size_payload();
        self.send(proto::RESIZE, &b);
    }

    fn connect_daemon(mut self: Pin<&mut Self>) {
        if self.conn.is_some() {
            return;
        }
        self.as_mut().compute_grid();
        let Ok(stream) = UnixStream::connect(proto::daemon_socket()) else {
            self.exited(-1);
            return;
        };
        let mut b = Vec::new();
        if self.session_id > 0 {
            proto::put_u32(&mut b, self.session_id as u32);
            b.extend(self.size_payload());
            let _ = proto::write_msg(&mut &stream, proto::ATTACH, &b);
        } else {
            b.extend(self.size_payload());
            proto::put_string(&mut b, &self.cwd.to_string());
            let argv: Vec<String> = self.command.iter().map(std::string::ToString::to_string).take(255).collect();
            b.push(argv.len() as u8);
            for a in &argv {
                proto::put_string(&mut b, a);
            }
            b.push(if self.primary_screen { proto::NEW_PRIMARY_SCREEN } else { 0 });
            let _ = proto::write_msg(&mut &stream, proto::NEW, &b);
        }
        let Ok(reader) = stream.try_clone() else { return };
        let thread = self.qt_thread();
        std::thread::spawn(move || read_loop(reader, &thread));
        self.as_mut().rust_mut().conn = Some(Conn(stream));
        self.send_palette();
    }

    /// Colours the programs get when they ask (OSC 4/10/11): those of the theme
    fn send_palette(self: Pin<&mut Self>) {
        let mut b = Vec::with_capacity(72);
        for v in self.pal.ansi.iter().chain([&self.pal.fg, &self.pal.bg]) {
            proto::put_u32(&mut b, *v);
        }
        self.send(proto::PALETTE, &b);
    }

    fn bump_blocks(mut self: Pin<&mut Self>) {
        let r = self.blocks_revision.wrapping_add(1);
        self.as_mut().set_blocks_revision(r);
    }

    // one arm per message of the daemon
    #[allow(clippy::too_many_lines)]
    fn handle(mut self: Pin<&mut Self>, msg: Message) {
        match msg {
            Message::Session(id) => self.set_session_id(id as i32),
            Message::Frame(f) => {
                if !self.agent.is_empty() {
                    let quiet = self.quiet_at.take();
                    let mut r = self.as_mut().rust_mut();
                    if let Some(q) = quiet {
                        r.tracker.input(q);
                    }
                    r.tracker.output(Instant::now());
                }
                self.apply_frame(f);
            }
            Message::Title(t) => self.set_title(QString::from(&t)),
            Message::Clipboard(t) => set_clipboard_text(&t, ClipboardMode::Clipboard),
            Message::Bell => {
                self.as_mut().rust_mut().tracker.bell(Instant::now());
                self.bell();
            }
            Message::Block(id, info) => {
                let prompt = info.state == 0;
                let on_screen = self.shown_blocks.iter().any(|b| b.id == id);
                let was_running = self.block_info.get(&id).is_some_and(|b| b.state == 1);
                let finished = (was_running && info.state == 2).then(|| {
                    (QString::from(&info.command), info.exit.unwrap_or(0), info.duration.unwrap_or(0).min(i32::MAX as u32) as i32)
                });
                {
                    let mut r = self.as_mut().rust_mut();
                    r.block_info.insert(id, info);
                    // Old blocks the window will not show again
                    if r.block_info.len() > 4000 {
                        let mut ids: Vec<u32> = r.block_info.keys().copied().collect();
                        ids.sort_unstable();
                        for old in &ids[..ids.len() - 2000] {
                            r.block_info.remove(old);
                        }
                    }
                }
                if on_screen {
                    self.as_mut().mark_all();
                }
                self.as_mut().bump_blocks();
                // The first prompt of a restored pane: the agent's conversation comes back
                if prompt && !self.resume.is_empty() {
                    let line = super::resume::claim(&self.resume.to_string());
                    self.as_mut().set_resume(QString::default());
                    if let Some(line) = line {
                        self.as_mut().send_input(line.as_bytes());
                    }
                }
                if let Some((command, exit, duration)) = finished {
                    self.command_finished(&command, exit, duration);
                }
            }
            Message::SearchState(count, position, active) => {
                self.as_mut().set_search_count(count as i32);
                self.as_mut().set_search_position(position as i32);
                self.as_mut().set_search_active(active);
            }
            Message::Foreground(pid, name) => {
                self.as_mut().rust_mut().foreground_pid = pid;
                let found = super::agents::detect(pid, &name).unwrap_or_default();
                if self.reported_pid != pid {
                    self.as_mut().rust_mut().reported_agent.clear();
                }
                let agent = if found.is_empty() { self.reported_agent.clone() } else { found };
                if self.agent.to_string() != agent {
                    self.as_mut().rust_mut().tracker.reset();
                    self.as_mut().set_agent(QString::from(&agent));
                    self.as_mut().set_agent_state(QString::from(if agent.is_empty() { "" } else { "idle" }));
                }
                if self.foreground.to_string() != name {
                    self.set_foreground(QString::from(&name));
                }
            }
            Message::Cwd(dir) => {
                if !dir.is_empty() && self.cwd.to_string() != dir {
                    self.set_cwd(QString::from(&dir));
                }
            }
            Message::BlockText(request, text) => {
                let action = self.as_mut().rust_mut().requests.remove(&request);
                match action {
                    Some(TextUse::Clipboard) if !text.is_empty() => set_clipboard_text(&text, ClipboardMode::Clipboard),
                    Some(TextUse::Publish) if !text.is_empty() => publish_selection(&text),
                    Some(TextUse::Edit(id)) => edit_text(id, &text),
                    Some(TextUse::Scrollback) => {
                        if let Some(argv) = scrollback_file(self.session_id, &text) {
                            self.as_mut().scrollback_ready(&QString::from(&argv));
                        }
                    }
                    _ => {}
                }
            }
            Message::Exit(status) => {
                self.as_mut().rust_mut().conn = None;
                self.exited(status);
            }
            Message::Gone => {
                if self.conn.is_some() {
                    self.as_mut().rust_mut().conn = None;
                    self.exited(-1);
                }
            }
        }
    }

    fn apply_frame(mut self: Pin<&mut Self>, f: Frame) {
        if f.cols == 0 || f.rows == 0 {
            return;
        }
        if self.trace {
            eprintln!("frame {} lines", f.lines.len());
        }
        if f.cols != self.cols || f.rows != self.rows {
            let mut r = self.as_mut().rust_mut();
            r.cols = f.cols;
            r.rows = f.rows;
            r.cells = vec![Cell::default(); f.cols * f.rows];
            r.extras.clear();
            r.has_selection = false;
            self.as_mut().mark_all();
        }
        if self.cur_line != f.cursor_line || self.cur_col != f.cursor_col || self.cur_shape != f.cursor_shape {
            let old = self.cur_line;
            self.as_mut().mark_line(old);
            self.as_mut().mark_line(f.cursor_line);
        }
        {
            let mut r = self.as_mut().rust_mut();
            r.mode = f.mode;
            r.cur_col = f.cursor_col;
            r.cur_line = f.cursor_line;
            r.cur_shape = f.cursor_shape;
        }
        if f.offset != self.scroll_offset {
            self.as_mut().set_scroll_offset(f.offset);
        }
        let alt = f.mode & mode::ALT_SCREEN != 0;
        if alt != self.alt_screen {
            self.as_mut().set_alt_screen(alt);
        }
        if f.history != self.history_size {
            self.as_mut().set_history_size(f.history);
        }
        if f.blocks != self.shown_blocks {
            self.as_mut().rust_mut().shown_blocks = f.blocks;
            self.as_mut().mark_all();
            self.as_mut().bump_blocks();
        }
        if f.found != self.found {
            let mut by_row = vec![Vec::new(); f.rows];
            for m in &f.found {
                if let Some(v) = by_row.get_mut(m.row as usize) {
                    v.push(*m);
                }
            }
            let mut r = self.as_mut().rust_mut();
            r.found = f.found;
            r.found_rows = by_row;
            self.as_mut().mark_all();
        }
        let cols = self.cols;
        let mut dirty = Vec::with_capacity(f.lines.len());
        {
            let mut r = self.as_mut().rust_mut();
            for (line, cells, extras) in f.lines {
                if line >= r.rows || cells.len() != cols {
                    continue;
                }
                let base = line * cols;
                for col in 0..cols {
                    if r.cells[base + col].extra {
                        r.extras.remove(&(base + col));
                    }
                }
                r.cells[base..base + cols].copy_from_slice(&cells);
                for (col, z) in extras {
                    r.extras.insert(base + col, z);
                }
                dirty.push(line as i32);
            }
            r.need_ack = true;
        }
        for line in dirty {
            self.as_mut().mark_line(line);
        }
        // Nothing visible changed (title only…): still paint once so the daemon gets its acknowledgement
        let line = self.cur_line.max(0);
        self.mark_line(line);
    }

    // ------------------------------------------------------------ geometry

    /// Cell size from the font: whole pixels (crisp backgrounds), the glyph advance forced to the cell width so a
    /// run of text drawn at once lines up with the grid
    fn measure(mut self: Pin<&mut Self>) {
        let mut font = QFont::default();
        font.set_family(&self.font_family);
        font.set_pixel_size(self.font_pixel_size.max(4));
        font.set_style_hint(QFontStyleHint::Monospace, QFontStyleStrategy::PreferDefault);
        font.set_hinting_preference(QFontHintingPreference::PreferFullHinting);
        font.set_kerning(false);
        let (advance, height, ascent) = {
            let fm = qobject::font_metrics_new(&font);
            (fm.horizontal_advance(&QString::from("M"), -1), fm.height(), fm.ascent())
        };
        let cw = advance.round().max(1.0) as i32;
        let spacing = self.line_spacing.clamp(0, 24);
        let ch = height.ceil().max(1.0) as i32 + spacing;
        let height = height + f64::from(spacing);
        font.set_letter_spacing(QFontSpacingType::AbsoluteSpacing, f64::from(cw) - advance);
        let mut bold = font.clone();
        bold.set_bold(true);
        let mut italic = font.clone();
        italic.set_italic(true);
        let mut bold_italic = bold.clone();
        bold_italic.set_italic(true);
        {
            let mut r = self.as_mut().rust_mut();
            r.cw = cw;
            r.ch = ch;
            r.cell_height = ch;
            r.ascent = (ascent + (f64::from(ch) - height) / 2.0).round() as i32;
            let metrics = qobject::font_metrics_new(&font);
            r.fonts = Some(Fonts { faces: [font, bold, italic, bold_italic], metrics });
            r.in_font.clear();
        }
        if self.as_mut().compute_grid() {
            self.as_mut().send_size();
        }
        self.mark_all();
    }

    fn compute_grid(mut self: Pin<&mut Self>) -> bool {
        let pad = f64::from(self.padding);
        let cols = (((self.width() - 2.0 * pad) / f64::from(self.cw)) as usize).max(2);
        let rows = (((self.height() - 2.0 * pad) / f64::from(self.ch)) as usize).max(1);
        if cols == self.want_cols && rows == self.want_rows {
            return false;
        }
        let mut r = self.as_mut().rust_mut();
        r.want_cols = cols;
        r.want_rows = rows;
        self.as_mut().set_columns(cols as i32);
        self.as_mut().set_lines(rows as i32);
        true
    }

    fn mark_line(self: Pin<&mut Self>, line: i32) {
        if line < 0 || line as usize >= self.rows {
            return;
        }
        let y = self.padding + line * self.ch;
        let w = self.width().ceil() as i32;
        let h = self.ch + 1;
        self.update(&QRect::new(0, y, w, h));
    }

    // Explicit rectangle: a bare update() followed by update(line) leaves Qt with the line alone to repaint
    fn mark_all(mut self: Pin<&mut Self>) {
        self.as_mut().rust_mut().full = true;
        let (w, h) = (self.width().ceil() as i32, self.height().ceil() as i32);
        self.update(&QRect::new(0, 0, w, h));
    }

    // ------------------------------------------------------------ painting

    fn simple_glyph(mut self: Pin<&mut Self>, c: char) -> bool {
        if (c as u32) < 0x7f {
            return true;
        }
        if let Some(&ok) = self.in_font.get(&c) {
            return ok;
        }
        let ok = self.fonts.as_ref().is_some_and(|f| f.metrics.in_font_ucs4(c as u32));
        self.as_mut().rust_mut().in_font.insert(c, ok);
        ok
    }

    /// Line of the selection (counted from the top of the history, so it stays on its text while the view scrolls) of a
    /// row of the view, and back
    fn abs_line(&self, row: i32) -> i32 {
        row + self.history_size - self.scroll_offset
    }

    fn row_of(&self, abs: i32) -> i32 {
        abs - self.history_size + self.scroll_offset
    }

    fn in_selection(&self, col: i32, row: i32) -> bool {
        if !self.has_selection {
            return false;
        }
        selection_has(self.sel_a, self.sel_b, self.sel_block, col, self.abs_line(row))
    }

    /// Effective (fg, bg) of a cell
    fn cell_colors(&self, line: i32, col: usize) -> (u32, u32) {
        let c = &self.cells[line as usize * self.cols + col];
        let mut fg = resolve(c.fg, &self.pal);
        let mut bg = resolve(c.bg, &self.pal);
        if c.flags & flags::DIM != 0 {
            fg = dim(fg);
        }
        if c.flags & flags::INVERSE != 0 {
            std::mem::swap(&mut fg, &mut bg);
        }
        if self.in_selection(col as i32, line) {
            bg = self.pal.selection;
        }
        if let Some(m) =
            self.found_rows.get(line as usize).and_then(|v| v.iter().find(|m| m.from <= col as i32 && col as i32 <= m.to))
        {
            if m.current {
                (fg, bg) = (self.pal.bg, self.pal.cursor);
            } else {
                bg = mix(self.pal.cursor, bg, 0.4);
            }
        }
        if c.flags & flags::HIDDEN != 0 {
            fg = bg;
        }
        (fg, bg)
    }

    fn paint_line(mut self: Pin<&mut Self>, p: &mut Pin<&mut cxx_qt_lib::QPainter>, line: i32) {
        if self.cells.is_empty() || self.fonts.is_none() {
            return;
        }
        // The fonts leave the object while it paints (glyph checks below need it mutable)
        let fonts = self.as_mut().rust_mut().fonts.take().unwrap();
        self.as_mut().paint_line_with(p, line, &fonts);
        self.as_mut().rust_mut().fonts = Some(fonts);
    }

    // the painter, the pen and the cell coordinates keep the short names of the drawing code; one pass over a line
    #[allow(clippy::many_single_char_names, clippy::too_many_lines)]
    fn paint_line_with(mut self: Pin<&mut Self>, p: &mut Pin<&mut cxx_qt_lib::QPainter>, line: i32, fonts: &Fonts) {
        let (pad, cw, ch, ascent, cols) = (self.padding, self.cw, self.ch, self.ascent, self.cols);
        let y = pad + line * ch;
        let width = self.width();
        let base = line as usize * cols;

        // Backgrounds, in spans of one colour; the first and last columns reach into the padding, like foot
        let mut col = 0;
        while col < cols {
            let (_, bg) = self.cell_colors(line, col);
            let mut end = col + 1;
            while end < cols && self.cell_colors(line, end).1 == bg {
                end += 1;
            }
            if bg != self.pal.bg {
                let x0 = if col == 0 { 0.0 } else { f64::from(pad + col as i32 * cw) };
                let x1 = if end == cols { width } else { f64::from(pad + end as i32 * cw) };
                p.as_mut().fill_rect(&QRectF::new(x0, f64::from(y), x1 - x0, f64::from(ch)), &rgb(bg));
            }
            col = end;
        }

        // Text: runs of cells with the same colour and style, made only of glyphs of the main font
        let mut run = String::new();
        let mut run_start = 0usize;
        let mut run_fg = 0u32;
        let mut run_style = 0u16;
        let font_for = |style: u16| -> &QFont {
            &fonts.faces[usize::from(style & flags::BOLD != 0) + 2 * usize::from(style & flags::ITALIC != 0)]
        };
        let flush = |p: &mut Pin<&mut cxx_qt_lib::QPainter>, run: &mut String, start: usize, fg: u32, style: u16| {
            if run.is_empty() {
                return;
            }
            p.as_mut().set_font(font_for(style));
            p.as_mut().set_pen(&QPen::from(&rgb(fg)));
            p.as_mut().draw_text(&QPoint::new(pad + start as i32 * cw, y + ascent), &QString::from(run.as_str()));
            run.clear();
        };
        for col in 0..cols {
            let c = self.cells[base + col];
            if c.flags & flags::SPACERS != 0 {
                flush(p, &mut run, run_start, run_fg, run_style);
                continue;
            }
            let (fg, _) = self.cell_colors(line, col);
            let style = c.flags & (flags::BOLD | flags::ITALIC);
            let wide = c.flags & flags::WIDE_CHAR != 0;
            let simple = !wide && !c.extra && self.as_mut().simple_glyph(c.c);
            if !simple {
                flush(p, &mut run, run_start, run_fg, run_style);
                if c.c == ' ' && !c.extra {
                    continue;
                }
                let mut text = c.c.to_string();
                if let Some(z) = self.extras.get(&(base + col)) {
                    text.push_str(z);
                }
                let text = QString::from(text.as_str());
                let font = font_for(style);
                let advance = fonts.metrics.horizontal_advance(&text, -1);
                let w = f64::from(if wide { 2 * cw } else { cw });
                let x = pad + col as i32 * cw + ((w - advance) / 2.0).round() as i32;
                p.as_mut().set_font(font);
                p.as_mut().set_pen(&QPen::from(&rgb(fg)));
                p.as_mut().draw_text(&QPoint::new(x, y + ascent), &text);
                continue;
            }
            if !run.is_empty() && (fg != run_fg || style != run_style) {
                flush(p, &mut run, run_start, run_fg, run_style);
            }
            if run.is_empty() {
                run_start = col;
                run_fg = fg;
                run_style = style;
            }
            run.push(if c.c == '\0' { ' ' } else { c.c });
        }
        flush(p, &mut run, run_start, run_fg, run_style);

        // Decorations
        for col in 0..cols {
            let c = self.cells[base + col];
            let linked = self.link.iter().any(|&(r, a, b)| r == line && a <= col as i32 && col as i32 <= b);
            if c.flags & (flags::ALL_UNDERLINES | flags::STRIKEOUT) == 0 && !linked {
                continue;
            }
            let fg = rgb(self.cell_colors(line, col).0);
            let x = f64::from(pad + col as i32 * cw);
            if c.flags & flags::ALL_UNDERLINES != 0 || linked {
                p.as_mut().fill_rect(&QRectF::new(x, f64::from(y + ascent + 2), f64::from(cw), 1.0), &fg);
                if c.flags & flags::DOUBLE_UNDERLINE != 0 {
                    p.as_mut().fill_rect(&QRectF::new(x, f64::from(y + ascent + 4), f64::from(cw), 1.0), &fg);
                }
            }
            if c.flags & flags::STRIKEOUT != 0 {
                p.as_mut().fill_rect(&QRectF::new(x, f64::from(y + ch / 2), f64::from(cw), 1.0), &fg);
            }
        }

        self.as_mut().paint_blocks(p, line, fonts);

        // Cursor (hollow while the window is not focused)
        let cur_col = self.cur_col as usize;
        if line == self.cur_line && self.cur_shape != 0 && cur_col < cols && self.scroll_offset == 0 {
            let c = self.cells[base + cur_col];
            let w = if c.flags & flags::WIDE_CHAR != 0 { 2 * cw } else { cw };
            let x = pad + cur_col as i32 * cw;
            let fg = rgb(self.pal.cursor);
            if !self.focused || self.cur_shape == 4 {
                p.as_mut().set_pen(&QPen::from(&fg));
                p.as_mut().draw_rect_f(&QRectF::new(f64::from(x) + 0.5, f64::from(y) + 0.5, f64::from(w - 1), f64::from(ch - 1)));
            } else if self.cur_shape == 1 {
                p.as_mut().fill_rect(&QRectF::new(f64::from(x), f64::from(y), f64::from(w), f64::from(ch)), &fg);
                if c.c != ' ' && c.c != '\0' {
                    p.as_mut().set_font(font_for(c.flags & (flags::BOLD | flags::ITALIC)));
                    p.as_mut().set_pen(&QPen::from(&rgb(self.pal.bg)));
                    p.as_mut().draw_text(&QPoint::new(x, y + ascent), &QString::from(c.c.to_string().as_str()));
                }
            } else if self.cur_shape == 2 {
                p.as_mut().fill_rect(&QRectF::new(f64::from(x), f64::from(y + ch - 2), f64::from(w), 2.0), &fg);
            } else if self.cur_shape == 3 {
                p.as_mut().fill_rect(&QRectF::new(f64::from(x), f64::from(y), 2.0, f64::from(ch)), &fg);
            }
        }

        // Text being composed by the input method, over the cursor
        if line == self.cur_line && !self.preedit.is_empty() {
            let text = QString::from(self.preedit.as_str());
            let w = fonts.metrics.horizontal_advance(&text, -1);
            let x = f64::from(pad + self.cur_col * cw);
            p.as_mut().fill_rect(&QRectF::new(x, f64::from(y), w, f64::from(ch)), &rgb(self.pal.bg));
            p.as_mut().set_font(&fonts.faces[0]);
            p.as_mut().set_pen(&QPen::from(&rgb(self.pal.fg)));
            p.as_mut().draw_text(&QPoint::new(x as i32, y + ascent), &text);
            p.as_mut().fill_rect(&QRectF::new(x, f64::from(y + ascent + 2), w, 1.0), &rgb(self.pal.fg));
        }
    }

    /// Command blocks on a row: a hairline above each block, a bar in the left margin while the command runs (accent)
    /// or after it failed (red), and at the right of its first row how it ended (status when not 0, time from a second)
    fn paint_blocks(self: Pin<&mut Self>, p: &mut Pin<&mut cxx_qt_lib::QPainter>, line: i32, fonts: &Fonts) {
        let (pad, cw, ch, ascent, cols) = (self.padding, self.cw, self.ch, self.ascent, self.cols);
        let y = f64::from(pad + line * ch);
        let width = self.width();
        for b in &self.shown_blocks {
            if line < b.start || line > b.end {
                continue;
            }
            let Some(info) = self.block_info.get(&b.id) else { continue };
            let failed = info.state == 2 && info.exit.is_some_and(|e| e != 0);
            if line == b.start && line > 0 {
                // Dashed, so the gap between two commands reads as a separation without weighing on the text
                let color = rgb(mix(self.pal.fg, self.pal.bg, 0.28));
                let mut x = 0.0;
                while x < width {
                    p.as_mut().fill_rect(&QRectF::new(x, y, 4.0f64.min(width - x), 1.0), &color);
                    x += 8.0;
                }
            }
            if pad >= 6 && (info.state == 1 || failed) {
                let color = if failed { self.pal.ansi[1] } else { self.pal.cursor };
                let top = if line == b.start { y + 3.0 } else { y };
                let bottom = if line == b.end { y + f64::from(ch) - 2.0 } else { y + f64::from(ch) };
                p.as_mut().fill_rect(&QRectF::new(f64::from(pad / 2 - 1), top, 2.0, bottom - top), &rgb(color));
            }
            if line != b.start || info.state != 2 || info.command.is_empty() {
                continue;
            }
            let mut status = Vec::new();
            if failed {
                status.push(format!("✗ {}", info.exit.unwrap_or(0)));
            }
            if let Some(ms) = info.duration.filter(|&ms| ms >= 1000 || failed) {
                status.push(human_duration(ms));
            }
            if status.is_empty() {
                continue;
            }
            let text = status.join(" · ");
            let n = text.chars().count() + 2;
            if n + 4 > cols {
                continue;
            }
            // Only over blank cells: the end of the prompt line, never over text or the cursor
            let base = line as usize * cols;
            let blank = (cols - n..cols).all(|c| {
                let cell = &self.cells[base + c];
                (cell.c == ' ' || cell.c == '\0') && resolve(cell.bg, &self.pal) == self.pal.bg
            });
            let cursor_here = line == self.cur_line && self.cur_col as usize >= cols - n;
            if !blank || cursor_here {
                continue;
            }
            let color = if failed { self.pal.ansi[1] } else { mix(self.pal.fg, self.pal.bg, 0.55) };
            p.as_mut().set_font(&fonts.faces[0]);
            p.as_mut().set_pen(&QPen::from(&rgb(color)));
            let x = pad + (cols - n + 2) as i32 * cw;
            p.as_mut().draw_text(&QPoint::new(x, y as i32 + ascent), &QString::from(text.as_str()));
        }
    }

    // ------------------------------------------------------------ text of the screen

    fn line_text(&self, line: i32, from: i32, to: i32) -> String {
        let mut s = String::new();
        for col in from.max(0)..=to.min(self.cols as i32 - 1) {
            let idx = line as usize * self.cols + col as usize;
            let c = &self.cells[idx];
            if c.flags & flags::SPACERS != 0 {
                continue;
            }
            s.push(if c.c == '\0' { ' ' } else { c.c });
            if let Some(z) = self.extras.get(&idx) {
                s.push_str(z);
            }
        }
        s
    }

    /// Text of the selection when all of it is on screen
    fn visible_selection_text(&self) -> Option<String> {
        if !self.has_selection || self.cells.is_empty() {
            return Some(String::new());
        }
        let (a, b) = ordered(self.sel_a, self.sel_b);
        let (first, last) = (self.row_of(a.line), self.row_of(b.line));
        if first < 0 || last >= self.rows as i32 {
            return None;
        }
        if self.sel_block {
            let (from, to) = (a.col.min(b.col), a.col.max(b.col));
            let lines: Vec<String> =
                (first..=last).map(|l| self.line_text(l, from, to).trim_end_matches(' ').to_string()).collect();
            return Some(lines.join("\n"));
        }
        let mut out = String::new();
        for line in first..=last {
            let from = if line == first { a.col } else { 0 };
            let to = if line == last { b.col } else { self.cols as i32 - 1 };
            let t = self.line_text(line, from, to);
            // A line the program wrapped continues on the next one without a newline
            let wrapped = self.cells[line as usize * self.cols + self.cols - 1].flags & flags::WRAPLINE != 0;
            if wrapped && line != last {
                out.push_str(&t);
            } else {
                out.push_str(t.trim_end_matches(' '));
                if line != last {
                    out.push('\n');
                }
            }
        }
        Some(out)
    }

    /// Copy the selection (`how`): at once when it is all on screen, else the daemon reads it from the history
    fn take_selection(mut self: Pin<&mut Self>, how: TextUse) {
        if !self.has_selection {
            return;
        }
        if let Some(text) = self.visible_selection_text() {
            match how {
                TextUse::Publish => publish_selection(&text),
                TextUse::Clipboard => set_clipboard_text(&text, ClipboardMode::Clipboard),
                TextUse::Edit(_) | TextUse::Scrollback => {}
            }
            return;
        }
        let (a, b) = ordered(self.sel_a, self.sel_b);
        let history = self.history_size;
        let request = {
            let mut r = self.as_mut().rust_mut();
            let request = r.next_request;
            r.next_request = request.wrapping_add(1).max(1);
            r.requests.insert(request, how);
            request
        };
        let mut m = Vec::new();
        proto::put_u32(&mut m, request);
        proto::put_i32(&mut m, a.line - history);
        proto::put_u16(&mut m, a.col as u16);
        proto::put_i32(&mut m, b.line - history);
        proto::put_u16(&mut m, b.col as u16);
        // Block: the daemon cuts the same columns out of each line (an older daemon ignores the byte: the text in between)
        m.push(u8::from(self.sel_block));
        self.send(proto::TEXT_LINES, &m);
    }

    /// Address under a cell: `http(s)://`, `ftp://`, `file://` or `www.` up to the next space or quote, across the rows
    /// the program wrapped, without the punctuation that ends a sentence. Also the cells to underline.
    fn url_at(&self, at: Pos) -> Option<UrlSpans> {
        if self.cells.is_empty() || at.line < 0 || at.line >= self.rows as i32 {
            return None;
        }
        let cols = self.cols;
        let wraps = |row: i32| self.cells[row as usize * cols + cols - 1].flags & flags::WRAPLINE != 0;
        let (mut first, mut last) = (at.line, at.line);
        while first > 0 && wraps(first - 1) {
            first -= 1;
        }
        while last < self.rows as i32 - 1 && wraps(last) {
            last += 1;
        }
        // The characters of the logical line, each with its cell
        let mut chars: Vec<(char, i32, i32)> = Vec::new();
        for row in first..=last {
            for col in 0..cols {
                let c = &self.cells[row as usize * cols + col];
                if c.flags & flags::SPACERS == 0 {
                    chars.push((if c.c == '\0' { ' ' } else { c.c }, row, col as i32));
                }
            }
        }
        // The character at the point (a wide character's second cell belongs to it)
        let i = chars.iter().rposition(|&(_, r, c)| r == at.line && c <= at.col)?;
        url_in(&chars, i)
    }

    fn cell_at(&self, pos: &QPointF) -> Pos {
        let pad = f64::from(self.padding);
        Pos {
            col: (((pos.x() - pad) / f64::from(self.cw)) as i32).clamp(0, (self.cols as i32 - 1).max(0)),
            line: (((pos.y() - pad) / f64::from(self.ch)) as i32).clamp(0, (self.rows as i32 - 1).max(0)),
        }
    }

    /// Mouse reporting for programs that asked for it (vim, htop…); Shift keeps the mouse for selection
    fn report_mouse(mut self: Pin<&mut Self>, mods: u32, pos: &QPointF, button: i32, press: bool, motion: bool) -> bool {
        let m = self.mode;
        if m & mode::MOUSE_MODE == 0 || mods & key::SHIFT != 0 {
            return false;
        }
        // herdr's panes: the left button selects text here (focus and dividers are the window's own)
        if self.select_first && button == 0 {
            return false;
        }
        if motion && m & (mode::MOUSE_DRAG | mode::MOUSE_MOTION) == 0 {
            return true;
        }
        if motion && button == 3 && m & mode::MOUSE_MOTION == 0 {
            return true;
        }
        let c = self.cell_at(pos);
        if motion && c == self.last_mouse {
            return true;
        }
        self.as_mut().rust_mut().last_mouse = c;
        let mut b = button + if motion { 32 } else { 0 };
        if mods & key::ALT != 0 {
            b += 8;
        }
        if mods & key::CONTROL != 0 {
            b += 16;
        }
        let out = sgr_or_x10(m, b, c.col, c.line, press);
        self.send(proto::INPUT, &out);
        true
    }
}

/// Where a left press starts the selection (`at`: the cell pressed), and whether it already selects: Shift + click with
/// a selection on screen stretches it from where it began to the click (a drag goes on from there), any other press
/// starts afresh
fn press_selection(had: bool, shift: bool, from: Pos, at: Pos) -> (Pos, bool) {
    if had && shift { (from, true) } else { (at, false) }
}

/// Whether a cell (column, line of the history) is in the selection from `a` to `b`: the text in between, or with `block`
/// the same columns of each line (Ctrl + drag)
fn selection_has(a: Pos, b: Pos, block: bool, col: i32, line: i32) -> bool {
    let (a, b) = ordered(a, b);
    if line < a.line || line > b.line {
        return false;
    }
    if block {
        return (a.col.min(b.col)..=a.col.max(b.col)).contains(&col);
    }
    !(line == a.line && col < a.col || line == b.line && col > b.col)
}

fn ordered(a: Pos, b: Pos) -> (Pos, Pos) {
    if b.line < a.line || (b.line == a.line && b.col < a.col) { (b, a) } else { (a, b) }
}

fn button_code(b: MouseButton) -> i32 {
    match b {
        MouseButton::LeftButton => 0,
        MouseButton::MiddleButton => 1,
        MouseButton::RightButton => 2,
        _ => 3,
    }
}

fn mods_of(m: KeyboardModifiers) -> u32 {
    m.to_int()
}

/// Bytes a key sends to the program
fn key_bytes(k: i32, mods: u32, text: &str, app_cursor: bool, shift_enter_csi_u: bool) -> Vec<u8> {
    let (shift, alt, ctrl) = (mods & key::SHIFT != 0, mods & key::ALT != 0, mods & key::CONTROL != 0);
    let m = 1 + i32::from(shift) + 2 * i32::from(alt) + 4 * i32::from(ctrl);
    let csi = |fin: &str, ss3: bool| -> Vec<u8> {
        if m > 1 {
            format!("\x1b[1;{m}{fin}").into_bytes()
        } else if ss3 && app_cursor {
            format!("\x1bO{fin}").into_bytes()
        } else {
            format!("\x1b[{fin}").into_bytes()
        }
    };
    let tilde =
        |n: i32| -> Vec<u8> { if m > 1 { format!("\x1b[{n};{m}~").into_bytes() } else { format!("\x1b[{n}~").into_bytes() } };
    let out: Vec<u8> = match k {
        key::RETURN | key::ENTER if shift_enter_csi_u && shift && !ctrl && !alt => b"\x1b[13;2u".to_vec(),
        key::RETURN | key::ENTER => {
            if alt {
                b"\x1b\r".to_vec()
            } else {
                b"\r".to_vec()
            }
        }
        key::BACKSPACE => {
            if ctrl {
                b"\x08".to_vec()
            } else if alt {
                b"\x1b\x7f".to_vec()
            } else {
                b"\x7f".to_vec()
            }
        }
        key::TAB => b"\t".to_vec(),
        key::BACKTAB => b"\x1b[Z".to_vec(),
        key::ESCAPE => b"\x1b".to_vec(),
        key::UP => csi("A", true),
        key::DOWN => csi("B", true),
        key::RIGHT => csi("C", true),
        key::LEFT => csi("D", true),
        key::HOME => csi("H", true),
        key::END => csi("F", true),
        key::INSERT => tilde(2),
        key::DELETE => tilde(3),
        key::PAGE_UP => tilde(5),
        key::PAGE_DOWN => tilde(6),
        k if (key::F1..key::F1 + 4).contains(&k) => {
            let fin = ["P", "Q", "R", "S"][(k - key::F1) as usize];
            if m > 1 { csi(fin, false) } else { format!("\x1bO{fin}").into_bytes() }
        }
        k if (key::F1 + 4..=key::F12).contains(&k) => tilde([15, 17, 18, 19, 20, 21, 23, 24][(k - key::F1 - 4) as usize]),
        _ => Vec::new(),
    };
    if !out.is_empty() {
        return out;
    }
    if ctrl {
        let c: Option<u8> = match k {
            0x41..=0x5a => Some((k - 0x41 + 1) as u8),
            0x20 | 0x40 | 0x32 => Some(0),
            0x5b | 0x33 => Some(0x1b),
            0x5c | 0x34 => Some(0x1c),
            0x5d | 0x35 => Some(0x1d),
            0x5e | 0x36 => Some(0x1e),
            0x5f | 0x2f | 0x37 => Some(0x1f),
            _ => None,
        };
        if let Some(c) = c {
            return if alt { vec![0x1b, c] } else { vec![c] };
        }
    }
    let mut out = text.as_bytes().to_vec();
    if alt && !out.is_empty() {
        out.insert(0, 0x1b);
    }
    out
}

/// The lines of a text trimmed and joined with one space: what a program that wraps its own lines made of a sentence
fn one_line(text: &str) -> String {
    text.lines().map(str::trim).filter(|l| !l.is_empty()).collect::<Vec<_>>().join(" ")
}

fn bracketed(text: &str, mode: u32) -> Vec<u8> {
    let text = text.replace("\r\n", "\r").replace('\n', "\r");
    if mode & mode::BRACKETED_PASTE != 0 {
        format!("\x1b[200~{}\x1b[201~", text.replace("\x1b[201~", "")).into_bytes()
    } else {
        text.into_bytes()
    }
}

// ---------------------------------------------------------------- Qt entry points

impl qobject::TerminalView {
    unsafe fn paint(mut self: Pin<&mut Self>, painter: *mut cxx_qt_lib::QPainter) {
        let t0 = Instant::now();
        // SAFETY: Qt hands a live painter for the duration of the call
        let mut p = unsafe { Pin::new_unchecked(&mut *painter) };
        let (w, h) = (self.width(), self.height());
        let mut clip = p.clip_bounding_rect().unwrap_or_else(|| QRectF::new(0.0, 0.0, w, h));
        // A new image (tab shown again, resize) starts uninitialised: all of it is painted
        if self.full || clip.width() <= 0.0 {
            p.as_mut().set_clipping(false);
            clip = QRectF::new(0.0, 0.0, w, h);
        }
        self.as_mut().rust_mut().full = false;
        let bg = rgb(self.pal.bg);
        p.as_mut().fill_rect(&clip, &bg);
        let (pad, ch) = (f64::from(self.padding), f64::from(self.ch));
        let first = (((clip.y() - pad) / ch).floor() as i32).max(0);
        let last = (((clip.y() + clip.height() - pad) / ch).floor() as i32).min(self.rows as i32 - 1);
        for line in first..=last {
            self.as_mut().paint_line(&mut p, line);
        }
        if self.need_ack {
            self.as_mut().rust_mut().need_ack = false;
            self.send(proto::ACK, &[]);
        }
        if self.trace {
            let mut s = format!("paint lines {first}-{last} in {:.2} ms", t0.elapsed().as_secs_f64() * 1e3);
            if let Some(k) = self.as_mut().rust_mut().key_at.take() {
                let _ = write!(s, ", key→paint {:.2} ms", k.elapsed().as_secs_f64() * 1e3);
            }
            eprintln!("{s}");
        }
    }

    fn component_complete(mut self: Pin<&mut Self>) {
        self.as_mut().component_complete_super();
        self.as_mut().rust_mut().complete = true;
        if self.width() > 0.0 && self.height() > 0.0 {
            self.connect_daemon();
        }
    }

    fn geometry_change(mut self: Pin<&mut Self>, new_geometry: &QRectF, old_geometry: &QRectF) {
        self.as_mut().geometry_change_super(new_geometry, old_geometry);
        // exact on purpose: Qt hands the same values back when the size did not change
        #[allow(clippy::float_cmp)]
        let same = new_geometry.width() == old_geometry.width() && new_geometry.height() == old_geometry.height();
        if same || new_geometry.width() <= 0.0 || new_geometry.height() <= 0.0 {
            return;
        }
        self.as_mut().mark_all();
        if self.as_mut().compute_grid() {
            self.as_mut().send_size();
        }
        if self.complete {
            self.connect_daemon();
        }
    }

    unsafe fn key_press_event(mut self: Pin<&mut Self>, event: *mut qobject::QKeyEvent) {
        // SAFETY: Qt hands a live event for the duration of the call
        let mut e = unsafe { Pin::new_unchecked(&mut *event) };
        if self.trace && self.key_at.is_none() {
            self.as_mut().rust_mut().key_at = Some(Instant::now());
        }
        let k = e.key();
        let mods = mods_of(e.modifiers());
        let shift_only = mods & (key::SHIFT | key::CONTROL | key::ALT) == key::SHIFT;
        // Scrolling the history stays in the window
        if shift_only && self.mode & mode::ALT_SCREEN == 0 && (k == key::PAGE_UP || k == key::PAGE_DOWN) {
            self.scroll_page(if k == key::PAGE_UP { -1 } else { 1 });
            return;
        }
        if mods & key::SHIFT != 0 && k == key::INSERT {
            self.paste();
            return;
        }
        let out = key_bytes(k, mods, &e.text().to_string(), self.mode & mode::APP_CURSOR != 0, self.shift_enter_csi_u);
        if out.is_empty() {
            e.as_mut().ignore();
            return;
        }
        self.as_mut().send_input(&out);
        let text = String::from_utf8_lossy(&out).into_owned();
        self.typed(&QString::from(&text), false);
        e.accept();
    }

    unsafe fn input_method_event(mut self: Pin<&mut Self>, event: *mut qobject::QInputMethodEvent) {
        // SAFETY: as above
        let mut e = unsafe { Pin::new_unchecked(&mut *event) };
        let commit = e.commit_string().to_string();
        let preedit = e.preedit_string().to_string();
        if !commit.is_empty() {
            self.as_mut().send_input(commit.as_bytes());
            self.as_mut().typed(&QString::from(&commit), false);
        }
        if self.preedit != preedit {
            self.as_mut().rust_mut().preedit = preedit;
            let line = self.cur_line;
            self.as_mut().mark_line(line);
        }
        e.as_mut().accept();
    }

    fn input_method_query(&self, query: InputMethodQuery) -> QVariant {
        match query {
            InputMethodQuery::ImEnabled => QVariant::from(&true),
            InputMethodQuery::ImCursorRectangle => QVariant::from(&QRectF::new(
                f64::from(self.padding + self.cur_col * self.cw),
                f64::from(self.padding + self.cur_line.max(0) * self.ch),
                f64::from(self.cw),
                f64::from(self.ch),
            )),
            // Qt::ImhNoPredictiveText | Qt::ImhNoAutoUppercase
            InputMethodQuery::ImHints => QVariant::from(&(0x40i32 | 0x2)),
            _ => self.input_method_query_super(query),
        }
    }

    unsafe fn focus_in_event(mut self: Pin<&mut Self>, _event: *mut qobject::QFocusEvent) {
        self.as_mut().rust_mut().focused = true;
        if self.mode & mode::FOCUS_IN_OUT != 0 {
            self.send(proto::INPUT, b"\x1b[I");
        }
        let line = self.cur_line;
        self.mark_line(line);
    }

    unsafe fn focus_out_event(mut self: Pin<&mut Self>, _event: *mut qobject::QFocusEvent) {
        self.as_mut().rust_mut().focused = false;
        if self.mode & mode::FOCUS_IN_OUT != 0 {
            self.send(proto::INPUT, b"\x1b[O");
        }
        let line = self.cur_line;
        self.mark_line(line);
    }

    unsafe fn mouse_press_event(mut self: Pin<&mut Self>, event: *mut qobject::QMouseEvent) {
        // SAFETY: as above
        let e = unsafe { &*event };
        self.as_mut().force_active_focus();
        let (pos, mods, button) = (e.position(), mods_of(e.modifiers()), e.button());
        // Ctrl+click on an address opens it (on release: a Ctrl + drag from it selects a block)
        let ctrl = button == MouseButton::LeftButton && mods & key::CONTROL != 0;
        let url = if ctrl { self.url_at(self.cell_at(&pos)).map(|(url, _)| url) } else { None };
        // A program that reads the mouse gets the drag: the address opens at once, as before
        if url.is_some() && self.mode & mode::MOUSE_MODE != 0 {
            open_url(url.as_deref().unwrap_or_default());
            return;
        }
        self.as_mut().rust_mut().press_url = url;
        if button == MouseButton::RightButton && self.menu_first {
            let need = self.pass_mods as u32;
            if need == 0 || mods & need != need {
                self.as_mut().rust_mut().menu_press = true;
                self.as_mut().context_requested(pos.x(), pos.y());
                return;
            }
        }
        if self.as_mut().report_mouse(mods, &pos, button_code(button), true, false) {
            return;
        }
        if button == MouseButton::RightButton {
            self.as_mut().context_requested(pos.x(), pos.y());
        } else if button == MouseButton::LeftButton {
            let c = self.cell_at(&pos);
            let c = Pos { col: c.col, line: self.abs_line(c.line) };
            let had = self.has_selection;
            let extend = mods & key::SHIFT != 0;
            let (from, extended) = press_selection(had, extend, self.sel_a, c);
            {
                let mut r = self.as_mut().rust_mut();
                r.sel_a = from;
                r.sel_b = c;
                r.selecting = true;
                r.has_selection = extended;
                if !extended {
                    r.sel_block = ctrl;
                }
            }
            if had || extended {
                self.mark_all();
            }
        } else if button == MouseButton::MiddleButton {
            let text = clipboard_text(ClipboardMode::Selection);
            if !text.is_empty() {
                let b = bracketed(&text, self.mode);
                self.as_mut().send_input(&b);
                self.typed(&QString::from(&text), true);
            }
        }
    }

    unsafe fn mouse_move_event(mut self: Pin<&mut Self>, event: *mut qobject::QMouseEvent) {
        // SAFETY: as above
        let e = unsafe { &*event };
        let buttons = e.buttons();
        let button = if buttons.test_flag(MouseButton::LeftButton) {
            0
        } else if buttons.test_flag(MouseButton::MiddleButton) {
            1
        } else if buttons.test_flag(MouseButton::RightButton) {
            2
        } else {
            3
        };
        let pos = e.position();
        if self.as_mut().report_mouse(mods_of(e.modifiers()), &pos, button, true, true) {
            return;
        }
        if !self.selecting {
            return;
        }
        // Dragging past the top or bottom edge scrolls the history, faster the further out
        let (h, ch, pad) = (self.height(), f64::from(self.ch.max(1)), f64::from(self.padding));
        let past = if pos.y() < pad {
            pad - pos.y()
        } else if pos.y() > h - pad {
            h - pad - pos.y()
        } else {
            0.0
        };
        if past != 0.0 {
            let mut b = vec![0u8];
            proto::put_u32(&mut b, (past.signum() as i32 * (1 + (past.abs() / ch) as i32).min(8)) as u32);
            self.send(proto::SCROLL, &b);
        }
        let c = self.cell_at(&pos);
        let c = Pos { col: c.col, line: self.abs_line(c.line) };
        if c == self.sel_b && past == 0.0 {
            return;
        }
        {
            let mut r = self.as_mut().rust_mut();
            r.sel_b = c;
            r.has_selection = true;
            r.press_url = None;
        }
        self.mark_all();
    }

    unsafe fn mouse_release_event(mut self: Pin<&mut Self>, event: *mut qobject::QMouseEvent) {
        // SAFETY: as above
        let e = unsafe { &*event };
        if e.button() == MouseButton::RightButton && self.menu_press {
            self.as_mut().rust_mut().menu_press = false;
            return;
        }
        if self.as_mut().report_mouse(mods_of(e.modifiers()), &e.position(), button_code(e.button()), false, false) {
            return;
        }
        if let Some(url) = self.as_mut().rust_mut().press_url.take() {
            self.as_mut().rust_mut().selecting = false;
            open_url(&url);
            return;
        }
        if self.selecting && self.has_selection {
            self.as_mut().take_selection(TextUse::Publish);
        }
        self.as_mut().rust_mut().selecting = false;
    }

    // e, x, y and the selection ends of a click
    #[allow(clippy::many_single_char_names)]
    unsafe fn mouse_double_click_event(mut self: Pin<&mut Self>, event: *mut qobject::QMouseEvent) {
        // SAFETY: as above
        let e = unsafe { &*event };
        if self.as_mut().report_mouse(mods_of(e.modifiers()), &e.position(), button_code(e.button()), true, false) {
            return;
        }
        if e.button() != MouseButton::LeftButton || self.cells.is_empty() {
            return;
        }
        // Word under the pointer: letters, digits and the characters of paths and URLs
        let c = self.cell_at(&e.position());
        let base = c.line as usize * self.cols;
        let is_word = |col: i32| {
            let ch = self.cells[base + col as usize].c;
            ch > ' ' && !"\"'`()[]{}<>|;,│".contains(ch)
        };
        if !is_word(c.col) {
            return;
        }
        let (mut a, mut b) = (c.col, c.col);
        while a > 0 && is_word(a - 1) {
            a -= 1;
        }
        while b < self.cols as i32 - 1 && is_word(b + 1) {
            b += 1;
        }
        {
            let mut r = self.as_mut().rust_mut();
            let line = c.line + r.history_size - r.scroll_offset;
            r.sel_a = Pos { col: a, line };
            r.sel_b = Pos { col: b, line };
            r.has_selection = true;
            r.sel_block = false;
            r.selecting = false;
        }
        self.as_mut().take_selection(TextUse::Publish);
        self.mark_all();
    }

    unsafe fn wheel_event(self: Pin<&mut Self>, event: *mut qobject::QWheelEvent) {
        // SAFETY: as above
        let e = unsafe { &*event };
        let mut steps = e.angle_delta().y() / 40; // 3 lines per notch
        if steps == 0 {
            steps = e.pixel_delta().y() / self.ch.max(1);
        }
        if steps == 0 {
            return;
        }
        let m = self.mode;
        if m & mode::MOUSE_MODE != 0 && mods_of(e.modifiers()) & key::SHIFT == 0 {
            let c = self.cell_at(&e.position());
            let b = if steps > 0 { 64 } else { 65 };
            for _ in 0..steps.abs() {
                self.send(proto::INPUT, &sgr_or_x10(m, b, c.col, c.line, true));
            }
            return;
        }
        if m & mode::ALT_SCREEN != 0 && m & mode::ALTERNATE_SCROLL != 0 {
            let app = m & mode::APP_CURSOR != 0;
            let k: &[u8] = match (steps > 0, app) {
                (true, true) => b"\x1bOA",
                (false, true) => b"\x1bOB",
                (true, false) => b"\x1b[A",
                (false, false) => b"\x1b[B",
            };
            for _ in 0..steps.abs() {
                self.send(proto::INPUT, k);
            }
            return;
        }
        let mut b = vec![0u8];
        proto::put_u32(&mut b, steps as u32);
        self.send(proto::SCROLL, &b);
    }

    // ------------------------------------------------------------ invokables

    fn copy(self: Pin<&mut Self>) {
        self.take_selection(TextUse::Clipboard);
    }

    fn paste(mut self: Pin<&mut Self>) {
        let text = clipboard_text(ClipboardMode::Clipboard);
        if !text.is_empty() {
            let b = bracketed(&text, self.mode);
            self.as_mut().send_input(&b);
            self.typed(&QString::from(&text), true);
        }
    }

    fn paste_one_line(mut self: Pin<&mut Self>) {
        let text = one_line(&clipboard_text(ClipboardMode::Clipboard));
        if !text.is_empty() {
            let b = bracketed(&text, self.mode);
            self.as_mut().send_input(&b);
            self.typed(&QString::from(&text), true);
        }
    }

    fn send_typed(self: Pin<&mut Self>, text: &QString) {
        self.send_input(text.to_string().as_bytes());
    }

    fn send_pasted(self: Pin<&mut Self>, text: &QString) {
        let b = bracketed(&text.to_string(), self.mode);
        self.send_input(&b);
    }

    fn scroll_page(self: Pin<&mut Self>, direction: i32) {
        let kind = match direction {
            ..=-2 => 3u8,
            -1 => 1,
            1 => 2,
            _ => 4,
        };
        let mut b = vec![kind];
        proto::put_u32(&mut b, 0);
        self.send(proto::SCROLL, &b);
    }

    fn close_session(self: Pin<&mut Self>) {
        self.send(proto::CLOSE, &[]);
    }

    fn block_at(&self, y: f64) -> QString {
        let (pad, ch) = (f64::from(self.padding), f64::from(self.ch));
        let row = ((y - pad) / ch).floor() as i32;
        let Some(b) = self.shown_blocks.iter().find(|b| row >= b.start && row <= b.end) else { return QString::default() };
        let Some(info) = self.block_info.get(&b.id) else { return QString::default() };
        if info.state == 0 || info.command.is_empty() {
            return QString::default();
        }
        let px = |r: i32| pad + f64::from(r) * ch;
        let output = if b.output == i32::MIN || b.output > b.end { -1.0 } else { px(b.output) };
        let state = ["prompt", "running", "done"][info.state.min(2) as usize];
        let exit = info.exit.map_or("null".to_string(), |e| e.to_string());
        let duration = info.duration.map_or("null".to_string(), |d| d.to_string());
        QString::from(&format!(
            "{{\"id\":{},\"top\":{},\"bottom\":{},\"outputTop\":{},\"state\":\"{state}\",\"exit\":{exit},\"duration\":{duration},\"command\":{},\"cwd\":{}}}",
            b.id,
            px(b.start),
            px(b.end + 1),
            output,
            json_string(&info.command),
            json_string(&info.cwd)
        ))
    }

    fn context_json(&self) -> QString {
        let mut ids: Vec<&u32> =
            self.block_info.iter().filter(|(_, b)| b.state != 0 && !b.command.is_empty()).map(|(id, _)| id).collect();
        ids.sort_unstable();
        let blocks: Vec<String> = ids[ids.len().saturating_sub(20)..]
            .iter()
            .map(|id| {
                let b = &self.block_info[id];
                format!(
                    "{{\"id\":{id},\"command\":{},\"cwd\":{},\"state\":\"{}\",\"exit\":{},\"duration_ms\":{}}}",
                    json_string(&b.command),
                    json_string(&b.cwd),
                    if b.state == 1 { "running" } else { "done" },
                    b.exit.map_or("null".into(), |e| e.to_string()),
                    b.duration.map_or("null".into(), |d| d.to_string())
                )
            })
            .collect();
        QString::from(&format!(
            "{{\"session\":{},\"location\":{},\"title\":{},\"full_screen_program\":{},\"blocks\":[{}]}}",
            self.session_id,
            json_string(&self.cwd.to_string()),
            json_string(&self.title.to_string()),
            self.mode & mode::ALT_SCREEN != 0,
            blocks.join(",")
        ))
    }

    fn last_block(&self) -> i32 {
        self.block_info.iter().filter(|(_, b)| b.state != 0 && !b.command.is_empty()).map(|(id, _)| *id as i32).max().unwrap_or(0)
    }

    fn copy_block(mut self: Pin<&mut Self>, id: i32, part: i32) {
        if id <= 0 {
            return;
        }
        let request = {
            let mut r = self.as_mut().rust_mut();
            let request = r.next_request;
            r.next_request = request.wrapping_add(1).max(1);
            r.requests.insert(request, TextUse::Clipboard);
            request
        };
        let mut b = Vec::new();
        proto::put_u32(&mut b, request);
        proto::put_u32(&mut b, id as u32);
        b.push(part.clamp(0, 1) as u8);
        self.send(proto::TEXT_OF, &b);
    }

    fn copy_command(self: Pin<&mut Self>, id: i32) {
        if let Some(info) = self.block_info.get(&(id as u32))
            && !info.command.is_empty()
        {
            set_clipboard_text(&info.command, ClipboardMode::Clipboard);
        }
    }

    fn edit_block(mut self: Pin<&mut Self>, id: i32) {
        if id <= 0 {
            return;
        }
        let request = {
            let mut r = self.as_mut().rust_mut();
            let request = r.next_request;
            r.next_request = request.wrapping_add(1).max(1);
            r.requests.insert(request, TextUse::Edit(id as u32));
            request
        };
        let mut b = Vec::new();
        proto::put_u32(&mut b, request);
        proto::put_u32(&mut b, id as u32);
        b.push(0);
        self.send(proto::TEXT_OF, &b);
    }

    fn edit_scrollback(mut self: Pin<&mut Self>) {
        let request = {
            let mut r = self.as_mut().rust_mut();
            let request = r.next_request;
            r.next_request = request.wrapping_add(1).max(1);
            r.requests.insert(request, TextUse::Scrollback);
            request
        };
        // From the oldest line of the history to the end of the screen (the daemon clamps to what it has)
        let mut m = Vec::new();
        proto::put_u32(&mut m, request);
        proto::put_i32(&mut m, i32::MIN / 2);
        proto::put_u16(&mut m, 0);
        proto::put_i32(&mut m, i32::MAX / 2);
        proto::put_u16(&mut m, u16::MAX);
        self.send(proto::TEXT_LINES, &m);
    }

    /// The last non-empty rows of the screen as text (only when the view shows the bottom)
    fn bottom_text(&self, rows: usize) -> Option<String> {
        if self.scroll_offset != 0 || self.cols == 0 {
            return None;
        }
        let mut out: Vec<String> = Vec::new();
        for r in (0..self.rows).rev() {
            let line: String = self.cells.get(r * self.cols..(r + 1) * self.cols)?.iter().map(|c| c.c).collect();
            let line = line.trim_end().to_string();
            if !line.is_empty() {
                out.push(line);
                if out.len() >= rows {
                    break;
                }
            }
        }
        out.reverse();
        Some(out.join("\n"))
    }

    fn agent_tick(mut self: Pin<&mut Self>, watched: bool) {
        if self.agent.is_empty() {
            return;
        }
        let screen = self.bottom_text(20).and_then(|b| super::agents::screen_state(&self.title.to_string(), &b));
        let quiet = self.quiet_at.take();
        let state = {
            let mut r = self.as_mut().rust_mut();
            if let Some(q) = quiet {
                r.tracker.input(q);
            }
            r.tracker.tick(Instant::now(), screen, watched)
        };
        if self.agent_state.to_string() != state.as_str() {
            self.as_mut().set_agent_state(QString::from(state.as_str()));
        }
    }

    fn agent_report(mut self: Pin<&mut Self>, state: &QString, agent: &QString) {
        let Some(s) = super::agents::State::parse(&state.to_string()) else { return };
        let name = agent.to_string();
        if self.agent.is_empty() || (!name.is_empty() && self.agent.to_string() != name) {
            let name = if name.is_empty() { "agent".to_string() } else { name };
            let pid = self.foreground_pid;
            let mut r = self.as_mut().rust_mut();
            r.reported_agent.clone_from(&name);
            r.reported_pid = pid;
            self.as_mut().set_agent(QString::from(&name));
        }
        self.as_mut().rust_mut().tracker.report(s, Instant::now());
    }

    fn journal_json(&self) -> QString {
        let items: Vec<String> = self
            .shown_blocks
            .iter()
            .filter_map(|b| {
                let info = self.block_info.get(&b.id)?;
                // The prompt waiting for a command is no entry
                if info.command.trim().is_empty() {
                    return None;
                }
                let command = info.command.split_whitespace().collect::<Vec<_>>().join(" ");
                Some(format!(
                    "{{\"id\":{},\"start\":{},\"end\":{},\"state\":{},\"exit\":{},\"ms\":{},\"at\":{},\"command\":{}}}",
                    b.id,
                    b.start,
                    b.end,
                    info.state,
                    info.exit.map_or("null".to_string(), |e| e.to_string()),
                    info.duration.map_or("null".to_string(), |d| d.to_string()),
                    info.started.map_or("null".to_string(), |t| t.to_string()),
                    json_string(&command)
                ))
            })
            .collect();
        QString::from(&format!("[{}]", items.join(",")))
    }

    fn resume_line(&self) -> QString {
        // Not typed yet (the shell is starting): the next save keeps it
        if !self.resume.is_empty() {
            return self.resume.clone();
        }
        let claude = self.agent.to_string() == "claude";
        QString::from(&claude.then(|| super::resume::line_of(self.foreground_pid)).flatten().unwrap_or_default())
    }

    fn running_command(&self) -> QString {
        let running = self.block_info.iter().filter(|(_, b)| b.state == 1).max_by_key(|(id, _)| **id);
        let text = running.map(|(_, b)| b.command.split_whitespace().collect::<Vec<_>>().join(" ")).unwrap_or_default();
        QString::from(&text)
    }

    fn can_rerun(&self) -> bool {
        self.mode & mode::ALT_SCREEN == 0
            && self.block_info.keys().max().and_then(|id| self.block_info.get(id)).is_some_and(|b| b.state == 0)
    }

    fn rerun_block(self: Pin<&mut Self>, id: i32) {
        let Some(command) = self.block_info.get(&(id as u32)).map(|b| b.command.clone()) else { return };
        if command.is_empty() || !self.can_rerun() {
            return;
        }
        // End of line, erase it (what was typed), then the command
        let mut bytes = b"\x05\x15".to_vec();
        bytes.extend(command.replace('\n', " ").bytes());
        bytes.push(b'\r');
        self.send_input(&bytes);
    }

    fn jump_block(self: Pin<&mut Self>, direction: i32) {
        let mut b = vec![if direction < 0 { 5u8 } else { 6 }];
        proto::put_u32(&mut b, 0);
        self.send(proto::SCROLL, &b);
    }

    fn drop_paths(mut self: Pin<&mut Self>, urls: &QString) {
        let text = paths_to_text(&urls.to_string());
        if !text.is_empty() {
            let b = bracketed(&text, self.mode);
            self.as_mut().send_input(&b);
        }
    }

    fn link_at(mut self: Pin<&mut Self>, x: f64, y: f64, ctrl: bool) -> bool {
        let found = if ctrl && self.mode & mode::MOUSE_MODE == 0 {
            let c = self.cell_at(&QPointF::new(x, y));
            self.url_at(c)
        } else {
            None
        };
        let (url, spans) = found.unwrap_or_default();
        if spans != self.link {
            let old: Vec<i32> = self.link.iter().map(|s| s.0).collect();
            let new: Vec<i32> = spans.iter().map(|s| s.0).collect();
            {
                let mut r = self.as_mut().rust_mut();
                r.link = spans;
                r.link_url = url;
            }
            for row in old.into_iter().chain(new) {
                self.as_mut().mark_line(row);
            }
        }
        !self.link.is_empty()
    }

    fn scroll_to_offset(self: Pin<&mut Self>, offset: i32) {
        let delta = offset.clamp(0, self.history_size) - self.scroll_offset;
        if delta != 0 {
            let mut b = vec![0u8];
            proto::put_u32(&mut b, delta as u32);
            self.send(proto::SCROLL, &b);
        }
    }

    fn search(self: Pin<&mut Self>, text: &QString) {
        let mut b = Vec::new();
        if text.is_empty() {
            b.push(3u8);
        } else {
            b.push(0u8);
            b.extend_from_slice(text.to_string().as_bytes());
        }
        self.send(proto::SEARCH, &b);
    }

    fn search_step(self: Pin<&mut Self>, direction: i32) {
        self.send(proto::SEARCH, &[if direction < 0 { 2u8 } else { 1 }]);
    }

    fn search_close(self: Pin<&mut Self>) {
        self.send(proto::SEARCH, &[3u8]);
    }

    fn foreground_pid(&self) -> i32 {
        self.foreground_pid as i32
    }

    fn set_shown(mut self: Pin<&mut Self>, shown: bool) {
        if shown {
            // Full-size image back, painted whole, which also acknowledges the frame the daemon waits on
            self.as_mut().set_texture_size(&QSize::default());
            self.mark_all();
        } else {
            self.set_texture_size(&QSize::new(1, 1));
        }
    }
}

#[cfg(test)]
mod tests {
    #[test]
    fn shift_enter_is_distinct_only_when_enabled() {
        use super::{key, key_bytes};
        for k in [key::RETURN, key::ENTER] {
            assert_eq!(key_bytes(k, key::SHIFT, "", false, false), b"\r");
            assert_eq!(key_bytes(k, key::SHIFT, "", false, true), b"\x1b[13;2u");
            assert_eq!(key_bytes(k, 0, "", false, true), b"\r");
            assert_eq!(key_bytes(k, key::ALT | key::SHIFT, "", true, true), b"\x1b\r");
            assert_eq!(key_bytes(k, key::CONTROL | key::SHIFT, "", true, true), b"\r");
        }
    }

    #[test]
    fn one_line_joins_wrapped_text() {
        assert_eq!(super::one_line("cargo build\n  --release\n  --locked\n"), "cargo build --release --locked");
        assert_eq!(super::one_line("a\n\n  b  "), "a b");
        assert_eq!(super::one_line(""), "");
    }
    fn line(text: &str) -> Vec<(char, i32, i32)> {
        text.chars().enumerate().map(|(i, c)| (c, 0, i as i32)).collect()
    }
    fn url(text: &str, at: usize) -> Option<String> {
        super::url_in(&line(text), at).map(|u| u.0)
    }

    #[test]
    fn shift_click_stretches_the_selection_from_where_it_began() {
        use super::{Pos, press_selection};
        let (a, c) = (Pos { col: 4, line: 10 }, Pos { col: 20, line: 12 });
        assert_eq!(press_selection(true, true, a, c), (a, true));
        assert_eq!(press_selection(true, false, a, c), (c, false));
        assert_eq!(press_selection(false, true, a, c), (c, false));
    }

    #[test]
    fn a_block_selection_keeps_its_columns() {
        use super::{Pos, selection_has};
        let (a, b) = (Pos { col: 6, line: 2 }, Pos { col: 3, line: 4 });
        // The text in between: the end of line 2, all of line 3, the start of line 4
        assert!(selection_has(a, b, false, 30, 2) && selection_has(a, b, false, 0, 3) && !selection_has(a, b, false, 5, 4));
        // A block: columns 3 to 6 of lines 2 to 4, whatever the corner the drag started from
        for (c, line, inside) in [(3, 2, true), (6, 4, true), (2, 3, false), (7, 3, false), (4, 5, false), (4, 1, false)] {
            assert_eq!(selection_has(a, b, true, c, line), inside, "column {c} line {line}");
            assert_eq!(selection_has(b, a, true, c, line), inside);
        }
    }

    #[test]
    fn dropped_files_become_quoted_paths() {
        assert_eq!(
            super::paths_to_text("file:///home/a/b.txt\nfile:///home/a/my%20file%27s.png\n"),
            "/home/a/b.txt '/home/a/my file'\\''s.png' "
        );
        assert_eq!(super::paths_to_text("/tmp/x y"), "'/tmp/x y' ");
        assert_eq!(super::paths_to_text("\n"), "");
    }

    #[test]
    fn addresses_in_text() {
        let t = "see https://example.org/a_(b)?x=1, then";
        assert_eq!(url(t, 10).as_deref(), Some("https://example.org/a_(b)?x=1"));
        assert_eq!(url(t, 0), None);
        assert_eq!(url(t, 3), None);
        assert_eq!(url("(http://x.org/p).", 3).as_deref(), Some("http://x.org/p"));
        assert_eq!(url("go to www.example.org.", 8).as_deref(), Some("https://www.example.org"));
        assert_eq!(url("file:///tmp/a b", 3).as_deref(), Some("file:///tmp/a"));
        assert_eq!(url("javascript://x", 3), None);
        assert_eq!(url("https://", 2), None);
        assert_eq!(url("\"http://q.org\"", 4).as_deref(), Some("http://q.org"));
    }

    #[test]
    fn an_address_wrapped_over_two_rows() {
        let mut c = line("http://exam");
        c.extend("ple.org/x".chars().enumerate().map(|(i, ch)| (ch, 1, i as i32)));
        let (u, spans) = super::url_in(&c, 15).unwrap();
        assert_eq!(u, "http://example.org/x");
        assert_eq!(spans, vec![(0, 0, 10), (1, 0, 8)]);
    }

    use super::Pal;

    #[test]
    fn colours_of_the_theme() {
        let mut text = String::from("#dbe7f4 #1c222b #3c4858 #fff");
        for _ in 0..16 {
            text.push_str(" #ff102030");
        }
        let pal = Pal::parse(&text).unwrap();
        assert_eq!((pal.fg, pal.bg, pal.selection, pal.cursor), (0x00db_e7f4, 0x001c_222b, 0x003c_4858, 0x00ff_ffff));
        assert_eq!(pal.ansi[15], 0x0010_2030);
        // Missing or invalid colours keep the palette as it is
        assert!(Pal::parse("#dbe7f4 #1c222b").is_none());
        assert!(Pal::parse(&text.replace("#fff", "white")).is_none());
    }
}
