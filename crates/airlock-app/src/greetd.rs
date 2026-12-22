// Reimplements Quickshell's `Quickshell.Services.Greetd` / `GreetdState` QML API
// (see /usr/lib/qt6/qml/Quickshell/Services/Greetd/quickshell-service-greetd.qmltypes)
// against the real greetd IPC protocol, now that Quickshell itself is gone.
// `Center.qml` / `LocklikePanel.qml` already bypass this entirely in test mode
// (`!Greetd.available`), so only the real-socket path needs implementing here.

#[cxx_qt::bridge]
pub mod ffi {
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
        #[qproperty(bool, available, READ, CONSTANT)]
        #[qproperty(bool, has_fingerprint, READ, CONSTANT, cxx_name = "hasFingerprint")]
        #[qproperty(bool, has_face_auth, READ, CONSTANT, cxx_name = "hasFaceAuth")]
        #[qproperty(bool, has_biometrics, READ, CONSTANT, cxx_name = "hasBiometrics")]
        #[qproperty(i32, state, READ, NOTIFY)]
        #[qproperty(QString, user, READ, NOTIFY)]
        type Greetd = super::GreetdRust;

        #[qsignal]
        #[cxx_name = "authMessage"]
        fn auth_message(self: Pin<&mut Greetd>, message: QString, error: bool, response_required: bool, echo_response: bool);
        #[qsignal]
        #[cxx_name = "authFailure"]
        fn auth_failure(self: Pin<&mut Greetd>, message: QString);
        #[qsignal]
        #[cxx_name = "readyToLaunch"]
        fn ready_to_launch(self: Pin<&mut Greetd>);
        #[qsignal]
        fn launched(self: Pin<&mut Greetd>);
        #[qsignal]
        fn error(self: Pin<&mut Greetd>, error: QString);

        #[qinvokable]
        #[cxx_name = "createSession"]
        fn create_session(self: Pin<&mut Greetd>, user: QString);
        #[qinvokable]
        #[cxx_name = "cancelSession"]
        fn cancel_session(self: Pin<&mut Greetd>);
        #[qinvokable]
        fn respond(self: Pin<&mut Greetd>, response: QString);
        #[qinvokable]
        fn launch(self: Pin<&mut Greetd>, command: QStringList);
    }

    impl cxx_qt::Constructor<()> for Greetd {}
    impl cxx_qt::Threading for Greetd {}

    extern "RustQt" {
        #[qobject]
        #[qml_element]
        #[qml_singleton]
        // cxx_name is PascalCase to match Qt enum-value convention: QML
        // compares against `GreetdState.Authenticating` etc, not the
        // lowercase property name camelCase would otherwise produce.
        #[qproperty(i32, inactive, READ, CONSTANT, cxx_name = "Inactive")]
        #[qproperty(i32, authenticating, READ, CONSTANT, cxx_name = "Authenticating")]
        #[qproperty(i32, ready_to_launch, READ, CONSTANT, cxx_name = "ReadyToLaunch")]
        #[qproperty(i32, launching, READ, CONSTANT, cxx_name = "Launching")]
        #[qproperty(i32, launched, READ, CONSTANT, cxx_name = "Launched")]
        type GreetdState = super::GreetdStateRust;
    }
}

use cxx_qt::{CxxQtType, Threading};
use cxx_qt_lib::{QString, QStringList};
use std::collections::{HashSet, VecDeque};
use std::fs;
use std::io::{Read, Write};
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::pin::Pin;
use std::sync::{Arc, Mutex};

pub const STATE_INACTIVE: i32 = 0;
pub const STATE_AUTHENTICATING: i32 = 1;
pub const STATE_READY_TO_LAUNCH: i32 = 2;
pub const STATE_LAUNCHING: i32 = 3;
pub const STATE_LAUNCHED: i32 = 4;

/// A request sent to greetd. greetd answers each request with exactly one
/// response, in order, so the reader pairs every response with the oldest
/// request still waiting to tell what it answers: a `success` means "ready
/// to launch" after authentication, "launched" after `start_session`, and
/// nothing at all after `cancel_session`.
#[derive(Clone, Copy, PartialEq)]
enum Request {
    CreateSession,
    Respond,
    StartSession,
    CancelSession,
}

type Pending = Arc<Mutex<VecDeque<Request>>>;

pub struct GreetdRust {
    available: bool,
    has_fingerprint: bool,
    has_face_auth: bool,
    has_biometrics: bool,
    state: i32,
    user: QString,
    write_half: Option<UnixStream>,
    pending: Pending,
}

impl Default for GreetdRust {
    fn default() -> Self {
        Self {
            available: false,
            has_fingerprint: false,
            has_face_auth: false,
            has_biometrics: false,
            state: STATE_INACTIVE,
            user: QString::default(),
            write_half: None,
            pending: Pending::default(),
        }
    }
}

/// Scans `/etc/pam.d/<service>` (recursively following `include`/`substack`
/// directives) for active `auth` lines referencing `pam_fprintd` or face auth
/// modules (`pam_howdy`, `pam_visage`).
fn detect_pam_biometrics(service: &str) -> (bool, bool) {
    let mut visited = HashSet::new();
    let mut has_fprint = false;
    let mut has_face = false;
    scan_pam_file(service, &mut visited, &mut has_fprint, &mut has_face);
    (has_fprint, has_face)
}

fn scan_pam_file(
    service: &str,
    visited: &mut HashSet<String>,
    has_fprint: &mut bool,
    has_face: &mut bool,
) {
    if !visited.insert(service.to_string()) {
        return;
    }
    let path = Path::new("/etc/pam.d").join(service);
    let Ok(contents) = fs::read_to_string(&path) else {
        return;
    };
    for raw_line in contents.lines() {
        let line = raw_line.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        let mut parts = line.split_whitespace();
        let Some(pam_type) = parts.next() else {
            continue;
        };
        // Strip optional leading '-' (ignore missing module)
        if pam_type.trim_start_matches('-') != "auth" {
            continue;
        }
        let Some(control) = parts.next() else {
            continue;
        };
        // Handle bracketed control syntax: [success=1 default=ignore]
        let module = if control.starts_with('[') {
            let mut m = control;
            while !m.ends_with(']') {
                match parts.next() {
                    Some(next) => m = next,
                    None => break,
                }
            }
            match parts.next() {
                Some(next) => next,
                None => continue,
            }
        } else {
            match parts.next() {
                Some(next) => next,
                None => continue,
            }
        };

        if control == "include" || control == "substack" {
            scan_pam_file(module, visited, has_fprint, has_face);
            continue;
        }

        let module_name = Path::new(module)
            .file_name()
            .and_then(|s| s.to_str())
            .unwrap_or(module);

        if module_name.contains("pam_fprintd") {
            *has_fprint = true;
        } else if module_name.contains("pam_howdy") || module_name.contains("pam_visage") {
            *has_face = true;
        }
    }
}

pub struct GreetdStateRust {
    inactive: i32,
    authenticating: i32,
    ready_to_launch: i32,
    launching: i32,
    launched: i32,
}

impl Default for GreetdStateRust {
    fn default() -> Self {
        Self {
            inactive: STATE_INACTIVE,
            authenticating: STATE_AUTHENTICATING,
            ready_to_launch: STATE_READY_TO_LAUNCH,
            launching: STATE_LAUNCHING,
            launched: STATE_LAUNCHED,
        }
    }
}

fn write_frame(stream: &mut UnixStream, value: &serde_json::Value) -> std::io::Result<()> {
    let payload = serde_json::to_vec(value)?;
    let len = payload.len() as u32;
    stream.write_all(&len.to_ne_bytes())?;
    stream.write_all(&payload)?;
    stream.flush()
}

fn read_frame(stream: &mut UnixStream) -> std::io::Result<serde_json::Value> {
    let mut len_buf = [0u8; 4];
    stream.read_exact(&mut len_buf)?;
    let len = u32::from_ne_bytes(len_buf) as usize;
    let mut payload = vec![0u8; len];
    stream.read_exact(&mut payload)?;
    serde_json::from_slice(&payload).map_err(|e| std::io::Error::new(std::io::ErrorKind::InvalidData, e))
}

fn spawn_reader(mut read_half: UnixStream, pending: Pending, qt_thread: cxx_qt::CxxQtThread<ffi::Greetd>) {
    std::thread::spawn(move || loop {
        let msg = match read_frame(&mut read_half) {
            Ok(m) => m,
            Err(_) => break,
        };
        let msg_type = msg.get("type").and_then(|v| v.as_str()).unwrap_or("").to_string();
        let request = pending.lock().ok().and_then(|mut p| p.pop_front());

        // Whatever greetd says to a cancel (success, or an error when there
        // was nothing to cancel) changes nothing for the UI.
        if request == Some(Request::CancelSession) {
            continue;
        }

        let queued = match msg_type.as_str() {
            "success" if request == Some(Request::StartSession) => qt_thread.queue(|mut state: Pin<&mut ffi::Greetd>| {
                state.as_mut().rust_mut().state = STATE_LAUNCHED;
                state.as_mut().state_changed();
                state.as_mut().launched();
            }),
            "success" => qt_thread.queue(|mut state: Pin<&mut ffi::Greetd>| {
                state.as_mut().rust_mut().state = STATE_READY_TO_LAUNCH;
                state.as_mut().state_changed();
                state.as_mut().ready_to_launch();
            }),
            "auth_message" => {
                let message = msg.get("auth_message").and_then(|v| v.as_str()).unwrap_or("").to_string();
                let kind = msg.get("auth_message_type").and_then(|v| v.as_str()).unwrap_or("").to_string();
                qt_thread.queue(move |mut state: Pin<&mut ffi::Greetd>| {
                    let (is_error, response_required, echo_response) = match kind.as_str() {
                        "visible" => (false, true, true),
                        "secret" => (false, true, false),
                        "error" => (true, false, false),
                        _ => (false, false, false),
                    };
                    state.as_mut().auth_message(QString::from(message.as_str()), is_error, response_required, echo_response);
                    if !response_required && state.as_ref().rust().state == STATE_AUTHENTICATING {
                        // greetd blocks until every auth_message (including info/error)
                        // is answered with post_auth_message_response.
                        let payload = serde_json::json!({ "type": "post_auth_message_response" });
                        state.as_mut().send(Request::Respond, payload);
                    }
                })
            }
            "error" => {
                let description = msg.get("description").and_then(|v| v.as_str()).unwrap_or("Authentication failed").to_string();
                qt_thread.queue(move |mut state: Pin<&mut ffi::Greetd>| {
                    // greetd keeps a session that failed authentication open
                    // until it's cancelled, and refuses to create another
                    // meanwhile ("a session is already being configured"), so
                    // cancel it now, as greetd's own agreety does. Otherwise
                    // every later attempt fails without reaching PAM (#16).
                    state.as_mut().cancel_session();
                    state.as_mut().auth_failure(QString::from(description.as_str()));
                })
            }
            _ => Ok(()),
        };

        if queued.is_err() {
            break;
        }
    });
}

impl cxx_qt::Initialize for ffi::Greetd {
    fn initialize(mut self: Pin<&mut Self>) {
        let (has_fprint, has_face) = detect_pam_biometrics("greetd");
        {
            let mut rust = self.as_mut().rust_mut();
            rust.has_fingerprint = has_fprint;
            rust.has_face_auth = has_face;
            rust.has_biometrics = has_fprint || has_face;
        }

        let Ok(sock_path) = std::env::var("GREETD_SOCK") else {
            return;
        };
        if sock_path.is_empty() {
            return;
        }
        let Ok(stream) = UnixStream::connect(&sock_path) else {
            return;
        };
        let Ok(read_half) = stream.try_clone() else {
            return;
        };

        let qt_thread = self.qt_thread();
        let pending = self.pending.clone();
        {
            let mut rust = self.rust_mut();
            rust.available = true;
            rust.write_half = Some(stream);
        }

        spawn_reader(read_half, pending, qt_thread);
    }
}

impl ffi::Greetd {
    /// Sends `payload`, first queueing `request` so the reader knows what the
    /// response it gets back answers.
    fn send(mut self: Pin<&mut Self>, request: Request, payload: serde_json::Value) {
        let pending = self.pending.clone();
        let Ok(mut pending) = pending.lock() else { return };
        let mut rust = self.as_mut().rust_mut();
        let Some(stream) = rust.write_half.as_mut() else { return };
        pending.push_back(request);
        if write_frame(stream, &payload).is_err() {
            pending.pop_back();
        }
    }

    pub fn create_session(mut self: Pin<&mut Self>, user: QString) {
        self.as_mut().rust_mut().user = user.clone();
        self.as_mut().rust_mut().state = STATE_AUTHENTICATING;
        self.as_mut().user_changed();
        self.as_mut().state_changed();

        let payload = serde_json::json!({ "type": "create_session", "username": user.to_string() });
        self.as_mut().send(Request::CreateSession, payload);
    }

    pub fn cancel_session(mut self: Pin<&mut Self>) {
        let payload = serde_json::json!({ "type": "cancel_session" });
        self.as_mut().send(Request::CancelSession, payload);
        self.as_mut().rust_mut().state = STATE_INACTIVE;
        self.as_mut().state_changed();
    }

    pub fn respond(self: Pin<&mut Self>, response: QString) {
        let payload = serde_json::json!({ "type": "post_auth_message_response", "response": response.to_string() });
        self.send(Request::Respond, payload);
    }

    pub fn launch(mut self: Pin<&mut Self>, command: QStringList) {
        let cmd: Vec<String> = (0..command.len())
            .map(|i| command.get(i).map(|q| q.to_string()).unwrap_or_default())
            .filter(|s| !s.is_empty())
            .collect();

        self.as_mut().rust_mut().state = STATE_LAUNCHING;
        self.as_mut().state_changed();

        let payload = serde_json::json!({ "type": "start_session", "cmd": cmd, "env": [] });
        self.as_mut().send(Request::StartSession, payload);
    }
}
