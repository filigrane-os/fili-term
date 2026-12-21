//! The window process is one per user: it listens on `$XDG_RUNTIME_DIR/fili-term/ui.sock`, so a second `fili-term`
//! opens its window here instead of starting another Qt process. Main.qml creates the windows on `openRequested`.

use std::io::{BufRead, BufReader};
use std::os::unix::net::UnixListener;
use std::pin::Pin;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::{QString, QStringList};

use crate::proto::unescape_field;

/// A window with its own app-id (`--app-id`): this process does not listen for other requests
pub static STANDALONE: AtomicBool = AtomicBool::new(false);

/// Request of the command line that started this process, opened once Main.qml is ready
pub static FIRST_REQUEST: Mutex<Option<String>> = Mutex::new(None);

#[cxx_qt::bridge]
pub mod qobject {
    unsafe extern "C++" {
        include!("cxx-qt-lib/qstring.h");
        type QString = cxx_qt_lib::QString;
        include!("cxx-qt-lib/qstringlist.h");
        type QStringList = cxx_qt_lib::QStringList;
    }

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qml_singleton]
        type Instance = super::InstanceRust;

        /// Open a window on a session (attach > 0) or on a new one (cwd, command)
        #[qsignal]
        #[cxx_name = "openRequested"]
        fn open_requested(
            self: Pin<&mut Instance>,
            attach: i32,
            cwd: QString,
            hold: bool,
            tab: bool,
            title: QString,
            command: QStringList,
            mode: QString,
            plain: bool,
        );

        /// Called by Main.qml once loaded: opens the first window and starts listening
        #[qinvokable]
        fn start(self: Pin<&mut Instance>);

        /// A window with its own app-id: this process neither saves nor restores the layout of the windows
        #[qinvokable]
        fn standalone(self: &Instance) -> bool;

        #[qinvokable]
        #[cxx_name = "newWindow"]
        fn new_window(self: Pin<&mut Instance>, cwd: &QString);
    }

    impl cxx_qt::Threading for Instance {}
}

#[derive(Default)]
pub struct InstanceRust {
    started: bool,
}

// QML invokables: cxx-qt exposes them as methods of the object, used or not
#[expect(clippy::unused_self)]
impl qobject::Instance {
    /// "open\t<attach id>\t<cwd>\t<flags>\t<title>\t<argv…>" (fields escaped, `proto::escape_field`), flags: hold, tab, plain, mode=KIND
    fn handle(self: Pin<&mut Self>, request: &str) {
        let mut parts = request.split('\t');
        if parts.next() != Some("open") {
            return;
        }
        let attach = parts.next().and_then(|v| v.parse().ok()).unwrap_or(0);
        let cwd = QString::from(&unescape_field(parts.next().unwrap_or("")));
        let flags = parts.next().unwrap_or("");
        let (hold, tab) = (flags.split(',').any(|f| f == "hold"), flags.split(',').any(|f| f == "tab"));
        // Integrated mode of the tab (`fili-term mode herdr`)
        let mode = QString::from(flags.split(',').find_map(|f| f.strip_prefix("mode=")).unwrap_or(""));
        let title = QString::from(&unescape_field(parts.next().unwrap_or("")));
        let mut command = QStringList::default();
        for a in parts {
            command.append(QString::from(&unescape_field(a)));
        }
        // A bare `fili-term` (no argument): the windows of the last run come back when none is open
        let plain = flags.split(',').any(|f| f == "plain");
        self.open_requested(attach, cwd, hold, tab, title, command, mode, plain);
    }

    fn start(mut self: Pin<&mut Self>) {
        if self.started {
            return;
        }
        self.as_mut().rust_mut().started = true;
        let path = crate::proto::runtime_dir().join("ui.sock");
        if !STANDALONE.load(Ordering::Relaxed) {
            let _ = std::fs::remove_file(&path);
        }
        match if STANDALONE.load(Ordering::Relaxed) {
            Err(std::io::Error::other("standalone"))
        } else {
            UnixListener::bind(&path)
        } {
            Ok(listener) => {
                let thread = self.qt_thread();
                std::thread::spawn(move || {
                    for stream in listener.incoming().flatten() {
                        for line in BufReader::new(stream).lines().map_while(Result::ok) {
                            if thread.queue(move |instance| instance.handle(&line)).is_err() {
                                return;
                            }
                        }
                    }
                });
            }
            Err(_) if STANDALONE.load(Ordering::Relaxed) => {}
            Err(e) => eprintln!("fili-term: {}: {e}", path.display()),
        }
        let first = FIRST_REQUEST.lock().unwrap().take();
        if let Some(request) = first {
            self.handle(&request);
        }
    }

    fn standalone(&self) -> bool {
        STANDALONE.load(Ordering::Relaxed)
    }

    fn new_window(self: Pin<&mut Self>, cwd: &QString) {
        let cwd = if cwd.is_empty() { std::env::var("HOME").unwrap_or_default() } else { cwd.to_string() };
        self.open_requested(
            0,
            QString::from(&cwd),
            false,
            false,
            QString::default(),
            QStringList::default(),
            QString::default(),
            false,
        );
    }
}
