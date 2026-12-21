//! The window process: one Qt Quick application for every fili-term window.
pub mod agents;
// A cxx-qt bridge: its generated glue is unsafe by nature (cxx-qt-build accepts no attribute on the bridge itself, hence on
// the module); the hand-written code of the file has no unsafe block. The generated constructors return a Box.
#[allow(unsafe_code, clippy::unnecessary_box_returns)]
pub mod app;
pub mod i18n;
// A cxx-qt bridge: its generated glue is unsafe by nature (cxx-qt-build accepts no attribute on the bridge itself, hence on
// the module); the hand-written code of the file has no unsafe block. The generated constructors return a Box.
// its signals carry every field of a window request: cxx-qt generates one function per signal with all of them
#[allow(unsafe_code, clippy::unnecessary_box_returns, clippy::too_many_arguments)]
pub mod instance;
pub mod keys;
// A cxx-qt bridge: its generated glue is unsafe by nature (cxx-qt-build accepts no attribute on the bridge itself, hence on
// the module); the hand-written code of the file has no unsafe block. The generated constructors return a Box.
#[allow(unsafe_code, clippy::unnecessary_box_returns)]
pub mod mode;
pub mod resume;
pub mod settings;
// A cxx-qt bridge: its generated glue is unsafe by nature (cxx-qt-build accepts no attribute on the bridge itself, hence on
// the module); the hand-written code of the file has no unsafe block. The generated constructors return a Box.
// the generated glue also takes some Qt values by value
#[allow(unsafe_code, clippy::unnecessary_box_returns, clippy::needless_pass_by_value)]
pub mod terminal;
pub mod theme;
pub mod worktree;

use cxx_qt_lib::{QGuiApplication, QQmlApplicationEngine, QString, QUrl};

/// `app_id`: a window process of its own with that app-id; it does not take the shared socket of the window process
pub fn run(request: &str, app_id: Option<&str>) -> i32 {
    instance::STANDALONE.store(app_id.is_some(), std::sync::atomic::Ordering::Relaxed);
    // Static initializers of the Qt side; named here so the linker keeps them
    cxx_qt::init_crate!(cxx_qt_lib);
    cxx_qt::init_crate!(fili_term);
    cxx_qt::init_qml_module!("Fili.Term");
    // Software rendering like the rest of the shell: no GPU context, smaller memory
    let set_backend = std::env::var_os("QT_QUICK_BACKEND").is_none();
    if set_backend {
        set_env("QT_QUICK_BACKEND", Some("software"));
    }
    *instance::FIRST_REQUEST.lock().unwrap() = Some(request.to_string());
    // The log of the window process (the daemon has its own): before Qt starts, so that its messages are caught from the start
    crate::logs::init("fili-term", "filigrane-os/fili-term", env!("FILI_TERM_VERSION"), crate::proto::incidents_on());
    crate::logs::capture_qt();
    let mut app = QGuiApplication::new();
    // Wayland app-id (niri rules, fili-term.desktop, menu of the fili-bar)
    QGuiApplication::set_desktop_file_name(&QString::from(app_id.unwrap_or("fili-term")));
    let mut engine = QQmlApplicationEngine::new();
    if let Some(engine) = engine.as_mut() {
        engine.load(&QUrl::from("qrc:/qt/qml/Fili/Term/qml/App.qml"));
    }
    // The first window has fixed the backend for the whole process: the variable goes, so the programs started from
    // here (herdr, modes, applications opened from a shell) render as they would anywhere else. A Qt video player
    // started from a shell of the terminal drew nothing under the software backend.
    if set_backend {
        set_env("QT_QUICK_BACKEND", None);
    }
    let code = match app.as_mut() {
        Some(app) => app.exec(),
        None => 1,
    };
    if let Some(f) = app::context_file() {
        let _ = std::fs::remove_file(f);
    }
    code
}

/// Sets (`Some`) or removes (`None`) a variable of the environment around the start of Qt.
#[allow(unsafe_code)]
fn set_env(key: &str, value: Option<&str>) {
    match value {
        // SAFETY: called before Qt starts, while the process has a single thread
        Some(value) => unsafe { std::env::set_var(key, value) },
        // SAFETY: called once the window is created; the Qt threads started so far do not read the environment
        None => unsafe { std::env::remove_var(key) },
    }
}
