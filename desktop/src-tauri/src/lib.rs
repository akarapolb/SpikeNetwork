//! Spike Connect desktop (Tauri 2). See `docs/adr/0019-tauri-desktop-shell.md`.
//!
//! The commands here are thin wrappers over [`api::Session`]; the webview
//! never sees a key. Only the unlocked session is held in memory, and only
//! while the app is unlocked.

pub mod api;
pub mod media;
pub mod updates;

use api::apps::AppsDto;
use api::local_api::{ConnectDto, LocalApi};
use api::{
    ActionTypeDto, AgentsDto, BlockedDto, CallEventDto, DirectDto, GrantRequest, GroupDetailDto,
    GroupSendDto, IceServerDto, InstalledDto, LinkedDto, MessageDto, MessageRequestDto, Overview,
    Session, SyncDto,
};
use spike_core::vault::KdfParams;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, Weak};
use std::time::Duration;
use tauri::{Emitter, Manager, State};

pub struct AppState {
    dir: PathBuf,
    session: Mutex<Option<Arc<Session>>>,
    /// The task that waits on the relay and wakes a sync. Aborted on lock, so nothing keeps the keys alive.
    listener: Mutex<Option<tauri::async_runtime::JoinHandle<()>>>,
    /// A backup file opened on the create screen, waiting for the person to confirm the restore.
    backup: Mutex<Option<api::backup::Opened>>,
    /// The local API for other programs (ADR 0030) while it runs, and the task that tells the
    /// window when a program asks to connect.
    local_api: Mutex<Option<(LocalApi, tauri::async_runtime::JoinHandle<()>)>>,
    /// Why the local API could not start (the port is taken), for Settings.
    local_api_error: Mutex<Option<String>>,
}

#[derive(serde::Serialize)]
pub struct Status {
    exists: bool,
    unlocked: bool,
}

fn err(e: anyhow::Error) -> String {
    format!("{e:#}")
}

fn session(state: &State<'_, AppState>) -> Result<Arc<Session>, String> {
    state
        .session
        .lock()
        .map_err(|_| "internal error".to_string())?
        .clone()
        .ok_or_else(|| "locked".to_string())
}

fn set(state: &State<'_, AppState>, s: Option<Session>) {
    *state.session.lock().expect("session lock") = s.map(Arc::new);
}

#[tauri::command]
fn app_status(state: State<'_, AppState>) -> Status {
    Status {
        exists: api::exists(&state.dir),
        unlocked: state.session.lock().map(|s| s.is_some()).unwrap_or(false),
    }
}

#[tauri::command]
async fn create_identity(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    passphrase: String,
) -> Result<(), String> {
    let dir = state.dir.clone();
    // Argon2 takes a moment: keep it off the UI thread.
    let s = tokio::task::spawn_blocking(move || {
        Session::create(&dir, passphrase, KdfParams::default())
    })
    .await
    .map_err(|e| e.to_string())?
    .map_err(err)?;
    set(&state, Some(s));
    start_listener(&app, &state);
    start_local_api(&app, &state).await;
    Ok(())
}

#[tauri::command]
async fn unlock(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    passphrase: String,
) -> Result<(), String> {
    let dir = state.dir.clone();
    let s = tokio::task::spawn_blocking(move || Session::unlock(&dir, passphrase))
        .await
        .map_err(|e| e.to_string())?
        .map_err(err)?;
    set(&state, Some(s));
    start_listener(&app, &state);
    start_local_api(&app, &state).await;
    Ok(())
}

#[tauri::command]
fn lock(app: tauri::AppHandle, state: State<'_, AppState>) {
    stop_listener(&state);
    stop_local_api(&state);
    set(&state, None);
    set_title(&app, 0);
}

fn set_title(app: &tauri::AppHandle, attention: usize) {
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.set_title(&if attention > 0 {
            format!("({attention}) Spike Connect")
        } else {
            "Spike Connect".to_string()
        });
    }
}

/// The window title and taskbar show what needs you: unread messages and waiting requests.
#[tauri::command]
fn set_attention(app: tauri::AppHandle, count: usize) {
    set_title(&app, count);
}

/// A desktop notification banner. The window decides when (not focused, something new) and what it says:
/// at most who a message is from, never its text. `open` is where a click on it leads (the window's own
/// description of a chat, group or screen); it stays in this process and is handed back on a click.
#[tauri::command]
fn notify_banner(
    app: tauri::AppHandle,
    title: String,
    body: String,
    open: Option<String>,
    actions: Option<bool>,
) -> Result<(), String> {
    use tauri_plugin_notification::NotificationExt;
    let mut b = app.notification().builder().title(title).body(body);
    if let Some(open) = open {
        b = b.extra("open", open);
    }
    if actions == Some(true) {
        b = b.action_type_id(BANNER_ACTIONS);
    }
    b.show().map_err(|e| e.to_string())
}

/// The buttons on a banner about one message (message previews): quick reactions and Reply.
const BANNER_ACTIONS: &str = "message";

fn banner_action_types() -> Vec<tauri_plugin_notification::ActionType> {
    use tauri_plugin_notification::{Action, ActionType};
    let mut actions: Vec<Action> = ["👍", "❤️", "😂"]
        .iter()
        .map(|e| Action::builder(format!("react:{e}"), *e).build())
        .collect();
    actions.push(Action::builder("reply", "Reply").build());
    vec![ActionType::builder(BANNER_ACTIONS).actions(actions).build()]
}

/// A click on one of our banners: bring the window forward and tell it what the banner was about. A reaction
/// button is handed to the window without bringing it forward. (Windows reports a click only while the banner is
/// on screen, not from the Action Center.)
fn banner_clicked(app: &tauri::AppHandle, performed: &tauri_plugin_notification::ActionPerformed) {
    let action = performed.action_id();
    let open = performed
        .notification()
        .and_then(|n| n.extra().get("open"))
        .and_then(|v| v.as_str());
    if action.starts_with("react:") {
        if let Some(open) = open {
            let _ = app.emit(
                "banner-action",
                serde_json::json!({ "open": open, "action": action }),
            );
        }
        return;
    }
    if action != "tap" && action != "reply" {
        return;
    }
    if let Some(w) = app.get_webview_window("main") {
        let _ = w.unminimize();
        let _ = w.show();
        let _ = w.set_focus();
    }
    if let Some(open) = open {
        if action == "reply" {
            let _ = app.emit(
                "banner-action",
                serde_json::json!({ "open": open, "action": action }),
            );
        } else {
            let _ = app.emit("banner-open", open);
        }
    }
}

fn stop_listener(state: &State<'_, AppState>) {
    if let Some(h) = state.listener.lock().expect("listener lock").take() {
        h.abort();
    }
}

fn start_listener(app: &tauri::AppHandle, state: &State<'_, AppState>) {
    stop_listener(state);
    let Some(session) = state.session.lock().expect("session lock").clone() else {
        return;
    };
    let weak = Arc::downgrade(&session);
    let handle = tauri::async_runtime::spawn({
        let app = app.clone();
        async move {
            tokio::select! {
                _ = listen(app.clone(), weak.clone()) => {}
                _ = watch_direct(app, weak) => {}
            }
        }
    });
    *state.listener.lock().expect("listener lock") = Some(handle);
}

/// Instant delivery. Holds one relay connection and waits for the relay to push something. It never
/// acknowledges: it only wakes a normal sync (which does the decrypting and acknowledging), so the
/// ratchet state is never touched from two places. Holds no strong reference while waiting.
/// Debug builds log what the listener does (never content); release builds are silent.
macro_rules! dbg_log {
    ($($t:tt)*) => { #[cfg(debug_assertions)] eprintln!("[listener] {}", format!($($t)*)); };
}

/// Direct connections (ADR 0027): start listening if the person turned them on, and tell the
/// screen when something arrived that way. Holds no strong reference while it waits.
async fn watch_direct(app: tauri::AppHandle, weak: Weak<Session>) {
    let Some(s) = weak.upgrade() else { return };
    if let Err(e) = s.direct_resume().await {
        let _ = app.emit("direct-error", format!("{e:#}"));
    }
    let signal = s.direct_signal();
    drop(s);
    loop {
        signal.notified().await;
        let Some(s) = weak.upgrade() else { return };
        if let Some(r) = s.direct_wait(0).await {
            if let Some(w) = app.get_webview_window("main") {
                if !w.is_focused().unwrap_or(true) {
                    let _ = w.request_user_attention(Some(tauri::UserAttentionType::Informational));
                }
            }
            set_title(&app, s.attention().unwrap_or(0));
            let _ = app.emit("synced", r);
        }
    }
}

async fn listen(app: tauri::AppHandle, weak: Weak<Session>) {
    use serde_json::json;
    dbg_log!("started");
    let mut retry = Duration::from_millis(200);
    let mut online = None;
    loop {
        let Some(s) = weak.upgrade() else { return };
        if s.paused() {
            drop(s);
            tokio::time::sleep(Duration::from_millis(500)).await;
            continue;
        }
        dbg_log!("connecting");
        let connected = s.listener_connect().await;
        drop(s);
        let mut relay = match connected {
            Ok(r) => r,
            Err(e) => {
                dbg_log!("connect failed: {e:#}");
                if online != Some(false) {
                    online = Some(false);
                    let _ = app.emit(
                        "relay-status",
                        json!({ "online": false, "error": format!("{e:#}") }),
                    );
                }
                tokio::time::sleep(retry).await;
                retry = (retry * 2).min(Duration::from_secs(30));
                continue;
            }
        };
        dbg_log!("connected, waiting");
        // Back after being offline: sync at once, which also sends what waits in the outbox (ADR 0040).
        let came_back = online == Some(false);
        if online != Some(true) {
            online = Some(true);
            let _ = app.emit("relay-status", json!({ "online": true }));
        }
        if let Some(s) = weak.upgrade() {
            s.listener_subscribe(&mut relay).await;
        }
        let changed = weak.upgrade().map(|s| s.subscription_signal());
        // Wait on this connection. The idle window is only a heartbeat: nothing arrived, keep waiting.
        let connected_at = std::time::Instant::now();
        let mut resubscribe = false;
        // Back after being offline: no wait, straight to the sync below.
        let woke = came_back
            || loop {
                if weak.strong_count() == 0 {
                    return;
                }
                let signal = async {
                    match &changed {
                        Some(c) => c.notified().await,
                        None => std::future::pending().await,
                    }
                };
                tokio::select! {
                    r = relay.next_incoming(Some(Duration::from_secs(50))) => match r {
                        // The fast path (ADR 0030): a one-to-one delivery is stored and acknowledged right
                        // here, on this connection, which stays open. Anything that goes wrong (another
                        // operation took the connection, the delivery was odd) falls back to a full sync,
                        // which is offered the same delivery again.
                        Ok(Some(spike_cli::client::Incoming::Delivery(d))) => {
                            let Some(s) = weak.upgrade() else { return };
                            if s.paused() {
                                break true;
                            }
                            match s.listener_receive(&mut relay, &d).await {
                                Ok(r) => {
                                    let attention = s.attention().unwrap_or(0);
                                    drop(s);
                                    if r.received + r.changed + r.message_requests + r.groups + r.agent_requests > 0 || !r.notes.is_empty() {
                                        if let Some(w) = app.get_webview_window("main") {
                                            if !w.is_focused().unwrap_or(true) {
                                                let _ = w.request_user_attention(Some(
                                                    tauri::UserAttentionType::Informational,
                                                ));
                                            }
                                        }
                                        set_title(&app, attention);
                                        let _ = app.emit("synced", r);
                                    }
                                    continue;
                                }
                                Err(e) => {
                                    dbg_log!("fast path failed ({e:#}); syncing");
                                    break true;
                                }
                            }
                        }
                        Ok(Some(_)) => break true,
                        Ok(None) => continue,
                        // Displaced by an operation that connected, or the connection dropped.
                        Err(e) => {
                            dbg_log!("wait ended: {e:#}");
                            break false;
                        }
                    },
                    // We joined, left or moved a large group: reconnect to listen to the right mailboxes.
                    _ = signal => {
                        dbg_log!("large groups changed; listening again");
                        resubscribe = true;
                        break false;
                    }
                }
            };
        drop(relay);
        if resubscribe {
            retry = Duration::from_millis(200);
            continue;
        }
        if !woke {
            // Displaced by one of our own operations (they all connect, and the relay keeps one
            // connection per device): that is normal, not a failing relay, so come straight back.
            // Only a connection that does not even last a few seconds counts as trouble and backs off.
            if connected_at.elapsed() > Duration::from_secs(3) {
                retry = Duration::from_millis(200);
            }
            tokio::time::sleep(retry).await;
            retry = (retry * 2).min(Duration::from_secs(30));
            continue;
        }
        retry = Duration::from_millis(200);
        dbg_log!("woken by the relay; syncing");
        let Some(s) = weak.upgrade() else { return };
        if came_back {
            // Whatever waited for the relay goes now, not when its backoff ends (ADR 0040).
            match s.retry_outbox().await {
                Ok(0) => {}
                Ok(n) => {
                    let _ = n;
                    dbg_log!("sent {n} waiting copies");
                }
                Err(e) => {
                    let _ = &e;
                    dbg_log!("outbox retry failed: {e:#}");
                }
            }
        }
        if s.paused() {
            continue;
        }
        // Tell the screen as soon as each item is stored, not after the sync's idle wait.
        let mut flashed = false;
        let result = s
            .sync_with(Duration::from_millis(700), |r, attention| {
                if !flashed {
                    flashed = true;
                    if let Some(w) = app.get_webview_window("main") {
                        if !w.is_focused().unwrap_or(true) {
                            let _ = w.request_user_attention(Some(
                                tauri::UserAttentionType::Informational,
                            ));
                        }
                    }
                }
                set_title(&app, attention);
                let _ = app.emit("synced", r.clone());
            })
            .await;
        if let Ok(r) = result {
            let attention = s.attention().unwrap_or(0);
            drop(s);
            set_title(&app, attention);
            let _ = app.emit("synced", r);
        }
        // The sync's own connection replaced ours: pause briefly so two connections do not trade places in a loop.
        tokio::time::sleep(Duration::from_millis(300)).await;
    }
}

// App channels (ADR 0030): Settings lists the apps set up here; the local API lets a program on this
// computer ask to use them, and the window asks the person.

/// The port the local API listens on. SPIKE_LOCAL_API_PORT moves it (a second instance, tests).
fn local_api_port() -> u16 {
    std::env::var("SPIKE_LOCAL_API_PORT")
        .ok()
        .and_then(|p| p.parse().ok())
        .unwrap_or(api::local_api::DEFAULT_PORT)
}

#[derive(serde::Serialize)]
pub struct AppsView {
    #[serde(flatten)]
    apps: AppsDto,
    /// Where the local API listens while it runs.
    port: Option<u16>,
    /// Why it could not start.
    error: Option<String>,
    /// Programs waiting for the person to allow them.
    waiting: Vec<ConnectDto>,
}

fn apps_view(state: &State<'_, AppState>) -> Result<AppsView, String> {
    let apps = session(state)?.apps().map_err(err)?;
    let running = state.local_api.lock().expect("api lock");
    Ok(AppsView {
        apps,
        port: running.as_ref().map(|(a, _)| a.port()),
        error: state.local_api_error.lock().expect("api lock").clone(),
        waiting: running
            .as_ref()
            .map(|(a, _)| a.waiting())
            .unwrap_or_default(),
    })
}

/// Start the local API if the person turned it on and it is not running.
async fn start_local_api(app: &tauri::AppHandle, state: &State<'_, AppState>) {
    let Ok(s) = session(state) else { return };
    if !s.app_api().unwrap_or(false) || state.local_api.lock().expect("api lock").is_some() {
        return;
    }
    let handle = app.clone();
    let started = LocalApi::start(local_api_port(), move || {
        handle.state::<AppState>().session.lock().ok()?.clone()
    })
    .await;
    match started {
        Ok(local) => {
            *state.local_api_error.lock().expect("api lock") = None;
            let watcher = tauri::async_runtime::spawn({
                let (app, local) = (app.clone(), local.clone());
                async move {
                    loop {
                        local.asked().await;
                        if let Some(w) = app.get_webview_window("main") {
                            let _ =
                                w.request_user_attention(Some(tauri::UserAttentionType::Critical));
                        }
                        let _ = app.emit("app-connect", local.waiting());
                    }
                }
            });
            *state.local_api.lock().expect("api lock") = Some((local, watcher));
        }
        Err(e) => *state.local_api_error.lock().expect("api lock") = Some(format!("{e:#}")),
    }
}

fn stop_local_api(state: &State<'_, AppState>) {
    if let Some((local, watcher)) = state.local_api.lock().expect("api lock").take() {
        local.stop();
        watcher.abort();
    }
}

#[tauri::command]
fn apps(state: State<'_, AppState>) -> Result<AppsView, String> {
    apps_view(&state)
}

#[tauri::command]
async fn app_api_set(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    on: bool,
) -> Result<AppsView, String> {
    session(&state)?.app_set_api(on).map_err(err)?;
    if on {
        start_local_api(&app, &state).await;
    } else {
        stop_local_api(&state);
        *state.local_api_error.lock().expect("api lock") = None;
    }
    apps_view(&state)
}

#[tauri::command]
fn app_remove(state: State<'_, AppState>, id: String) -> Result<AppsView, String> {
    session(&state)?.app_remove(&id).map_err(err)?;
    apps_view(&state)
}

/// The person's answer to a program asking to connect.
#[tauri::command]
fn app_decide(state: State<'_, AppState>, id: String, allow: bool) -> Result<AppsView, String> {
    {
        let running = state.local_api.lock().expect("api lock");
        let (local, _) = running
            .as_ref()
            .ok_or_else(|| "the local API is not running".to_string())?;
        local.decide(&id, allow).map_err(err)?;
    }
    apps_view(&state)
}

// Calls (ADR 0028): the window makes the WebRTC offer/answer and hands the text up.
#[tauri::command]
async fn call_start(
    state: State<'_, AppState>,
    name: String,
    video: bool,
    sdp: String,
) -> Result<String, String> {
    session(&state)?
        .call_start(&name, video, &sdp)
        .await
        .map_err(err)
}

#[tauri::command]
async fn call_ice_servers(state: State<'_, AppState>) -> Result<Vec<IceServerDto>, String> {
    Ok(session(&state)?.call_ice_servers().await)
}

#[tauri::command]
async fn call_restart(state: State<'_, AppState>, sdp: String) -> Result<(), String> {
    session(&state)?.call_restart(&sdp).await.map_err(err)
}

#[tauri::command]
async fn call_restart_answer(state: State<'_, AppState>, sdp: String) -> Result<(), String> {
    session(&state)?
        .call_restart_answer(&sdp)
        .await
        .map_err(err)
}

#[tauri::command]
async fn call_restart_ask(state: State<'_, AppState>) -> Result<(), String> {
    session(&state)?.call_restart_ask().await.map_err(err)
}

#[tauri::command]
async fn call_accept(state: State<'_, AppState>, sdp: String) -> Result<(), String> {
    session(&state)?.call_accept(&sdp).await.map_err(err)
}

#[tauri::command]
async fn call_decline(state: State<'_, AppState>, all: bool) -> Result<(), String> {
    session(&state)?.call_decline(all).await.map_err(err)
}

#[tauri::command]
async fn call_hangup(state: State<'_, AppState>) -> Result<(), String> {
    session(&state)?.call_hangup().await.map_err(err)
}

#[tauri::command]
async fn call_fail(state: State<'_, AppState>) -> Result<(), String> {
    session(&state)?.call_fail().await.map_err(err)
}

#[tauri::command]
async fn call_ice(state: State<'_, AppState>, candidates: Vec<String>) -> Result<(), String> {
    session(&state)?
        .call_local_ice(candidates)
        .await
        .map_err(err)
}

/// Wait up to `ms` for something the call screen must act on (ring, connect, candidates, end).
#[tauri::command]
async fn call_wait(state: State<'_, AppState>, ms: u64) -> Result<Vec<CallEventDto>, String> {
    Ok(session(&state)?.call_wait(ms.min(60_000)).await)
}

#[tauri::command]
fn direct_status(state: State<'_, AppState>) -> Result<DirectDto, String> {
    session(&state)?.direct_status().map_err(err)
}

#[tauri::command]
async fn direct_enable(state: State<'_, AppState>) -> Result<DirectDto, String> {
    session(&state)?.direct_enable().await.map_err(err)
}

#[tauri::command]
fn direct_disable(state: State<'_, AppState>) -> Result<DirectDto, String> {
    session(&state)?.direct_disable().map_err(err)
}

#[tauri::command]
fn direct_set_address(
    state: State<'_, AppState>,
    name: String,
    address: String,
) -> Result<(), String> {
    session(&state)?
        .direct_set_address(&name, &address)
        .map_err(err)
}

#[tauri::command]
fn overview(state: State<'_, AppState>) -> Result<Overview, String> {
    session(&state)?.overview().map_err(err)
}

#[tauri::command]
fn conversation(state: State<'_, AppState>, name: String) -> Result<Vec<MessageDto>, String> {
    session(&state)?.conversation(&name, 200).map_err(err)
}

#[tauri::command]
async fn send(
    state: State<'_, AppState>,
    name: String,
    text: String,
    reply_to: Option<String>,
) -> Result<spike_app::SentDto, String> {
    session(&state)?
        .send_reply(&name, &text, reply_to.as_deref())
        .await
        .map_err(err)
}

/// React to a message with one emoji, or take your reaction back (`emoji` empty).
#[tauri::command]
async fn react(state: State<'_, AppState>, id: String, emoji: String) -> Result<(), String> {
    session(&state)?.react(&id, &emoji).await.map_err(err)
}

#[tauri::command]
async fn sync(state: State<'_, AppState>) -> Result<SyncDto, String> {
    session(&state)?
        .sync(Duration::from_millis(700))
        .await
        .map_err(err)
}

#[tauri::command]
async fn mark_read(state: State<'_, AppState>, name: String) -> Result<(), String> {
    session(&state)?.mark_read(&name).await.map_err(err)
}

// What others see (ADR 0037). The desktop has no screen for these yet; the engine is shared.
#[tauri::command]
fn presence_share(state: State<'_, AppState>) -> Result<spike_cli::presence::Share, String> {
    session(&state)?.presence_share().map_err(err)
}

#[tauri::command]
fn set_presence_share(
    state: State<'_, AppState>,
    receipts: bool,
    online: bool,
    typing: bool,
) -> Result<(), String> {
    session(&state)?
        .set_presence_share(spike_cli::presence::Share {
            receipts,
            online,
            typing,
        })
        .map_err(err)
}

#[tauri::command]
fn peer_status(
    state: State<'_, AppState>,
    name: String,
) -> Result<spike_cli::presence::Shown, String> {
    session(&state)?.peer_status(&name).map_err(err)
}

#[tauri::command]
async fn send_presence(
    state: State<'_, AppState>,
    name: String,
    what: String,
) -> Result<bool, String> {
    session(&state)?
        .send_presence(&name, &what)
        .await
        .map_err(err)
}

/// A one-time invite link, valid 7 days (ADR 0039).
#[tauri::command]
async fn create_invite(state: State<'_, AppState>) -> Result<String, String> {
    session(&state)?.create_invite().await.map_err(err)
}

/// Open someone's invite link: they become a contact, not verified.
#[tauri::command]
async fn redeem_invite(
    state: State<'_, AppState>,
    link: String,
    name: Option<String>,
) -> Result<spike_app::InviteDto, String> {
    let name = name.filter(|n| !n.trim().is_empty());
    session(&state)?
        .redeem_invite(&link, name.as_deref())
        .await
        .map_err(err)
}

#[tauri::command]
fn add_contact(state: State<'_, AppState>, name: String, card: String) -> Result<String, String> {
    session(&state)?.add_contact(&name, &card).map_err(err)
}

#[tauri::command]
fn replace_contact_key(
    state: State<'_, AppState>,
    name: String,
    card: String,
) -> Result<String, String> {
    session(&state)?
        .replace_contact_key(&name, &card)
        .map_err(err)
}

/// The call screen turns this on while a call is up, so the page is granted the microphone only then.
#[tauri::command]
fn set_media_access(on: bool) {
    media::set_active(on);
}

/// Give a contact a new name (defect: contact details could not be edited after adding).
#[tauri::command]
fn rename_contact(state: State<'_, AppState>, old: String, name: String) -> Result<(), String> {
    session(&state)?.rename_contact(&old, &name).map_err(err)
}

/// Re-seal this computer's keys under a new passphrase. The session stays unlocked.
#[tauri::command]
fn change_passphrase(state: State<'_, AppState>, old: String, new: String) -> Result<(), String> {
    session(&state)?.change_passphrase(old, new).map_err(err)
}

/// The name offered to people you write to first (ADR 0038); empty clears it.
#[tauri::command]
fn set_profile_name(state: State<'_, AppState>, name: String) -> Result<(), String> {
    session(&state)?.set_profile_name(&name).map_err(err)
}

#[tauri::command]
fn mark_verified(
    state: State<'_, AppState>,
    name: String,
    fingerprint: String,
) -> Result<(), String> {
    session(&state)?
        .mark_verified(&name, &fingerprint)
        .map_err(err)
}

#[tauri::command]
fn agents(state: State<'_, AppState>) -> Result<AgentsDto, String> {
    session(&state)?.agents().map_err(err)
}

#[tauri::command]
async fn decide(state: State<'_, AppState>, id: String, approve: bool) -> Result<String, String> {
    session(&state)?.decide(&id, approve).await.map_err(err)
}

#[tauri::command]
fn set_relay(state: State<'_, AppState>, url: String) -> Result<(), String> {
    session(&state)?.set_relay(&url).map_err(err)
}

// ------------------------------------------------------------------ organisations (ADR 0035)

#[tauri::command]
fn org_inspect(
    state: State<'_, AppState>,
    token: String,
) -> Result<spike_app::org::OrgTokenDto, String> {
    session(&state)?.org_inspect(&token).map_err(err)
}

#[tauri::command]
async fn org_join(
    state: State<'_, AppState>,
    token: String,
) -> Result<spike_app::org::OrgDto, String> {
    session(&state)?.org_join(&token).await.map_err(err)
}

#[tauri::command]
fn org_status(state: State<'_, AppState>) -> Result<Option<spike_app::org::OrgDto>, String> {
    session(&state)?.org_status().map_err(err)
}

#[tauri::command]
async fn org_leave(state: State<'_, AppState>, next: Option<String>) -> Result<(), String> {
    session(&state)?.org_leave(next).await.map_err(err)
}

#[tauri::command]
fn org_admin(state: State<'_, AppState>) -> Result<Option<spike_app::org::AdminDto>, String> {
    session(&state)?.org_admin().map_err(err)
}

#[tauri::command]
fn org_admin_create(
    state: State<'_, AppState>,
    tenant: String,
    name: String,
    relay: String,
) -> Result<spike_app::org::AdminDto, String> {
    session(&state)?
        .org_admin_create(&tenant, &name, &relay)
        .map_err(err)
}

#[tauri::command]
async fn org_console(state: State<'_, AppState>) -> Result<spike_app::org::ConsoleDto, String> {
    session(&state)?.org_console().await.map_err(err)
}

#[tauri::command]
fn org_issue_token(
    state: State<'_, AppState>,
    label: String,
    hours: u64,
) -> Result<spike_app::org::NewTokenDto, String> {
    session(&state)?.org_issue_token(&label, hours).map_err(err)
}

#[tauri::command]
async fn org_withdraw_token(state: State<'_, AppState>, token_id: String) -> Result<(), String> {
    session(&state)?
        .org_withdraw_token(&token_id)
        .await
        .map_err(err)
}

#[tauri::command]
async fn org_revoke(state: State<'_, AppState>, device: String) -> Result<(), String> {
    session(&state)?.org_revoke(&device).await.map_err(err)
}

#[tauri::command]
async fn org_publish_rules(
    state: State<'_, AppState>,
    rules: spike_app::org::RulesDto,
) -> Result<u64, String> {
    session(&state)?.org_publish_rules(rules).await.map_err(err)
}

#[tauri::command]
fn set_relay_ca(state: State<'_, AppState>, pem: Option<String>) -> Result<usize, String> {
    session(&state)?.set_relay_ca(pem).map_err(err)
}

#[tauri::command]
fn set_allow_insecure(state: State<'_, AppState>, allow: bool) -> Result<(), String> {
    session(&state)?.set_allow_insecure(allow).map_err(err)
}

#[tauri::command]
async fn test_relay(state: State<'_, AppState>) -> Result<String, String> {
    session(&state)?.test_relay().await.map_err(err)
}

#[tauri::command]
async fn edit_message(state: State<'_, AppState>, id: String, text: String) -> Result<(), String> {
    session(&state)?.edit(&id, &text).await.map_err(err)
}

#[tauri::command]
async fn delete_message(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.delete(&id).await.map_err(err)
}

#[tauri::command]
async fn remove_device(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.remove_device(&id).await.map_err(err)
}

#[tauri::command]
fn message_requests(state: State<'_, AppState>) -> Result<Vec<MessageRequestDto>, String> {
    session(&state)?.message_requests().map_err(err)
}

#[tauri::command]
fn accept_request(state: State<'_, AppState>, id: String, name: String) -> Result<usize, String> {
    session(&state)?.accept_request(&id, &name).map_err(err)
}

#[tauri::command]
fn decline_request(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.decline_request(&id).map_err(err)
}

#[tauri::command]
fn block_request(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.block_request(&id).map_err(err)
}

#[tauri::command]
fn blocked(state: State<'_, AppState>) -> Result<Vec<BlockedDto>, String> {
    session(&state)?.blocked().map_err(err)
}

#[tauri::command]
fn unblock(state: State<'_, AppState>, owner: String) -> Result<(), String> {
    session(&state)?.unblock(&owner).map_err(err)
}

#[tauri::command]
fn group(state: State<'_, AppState>, id: String) -> Result<GroupDetailDto, String> {
    session(&state)?.group(&id).map_err(err)
}

#[tauri::command]
fn group_conversation(state: State<'_, AppState>, id: String) -> Result<Vec<MessageDto>, String> {
    session(&state)?.group_conversation(&id, 200).map_err(err)
}

#[tauri::command]
async fn group_create(
    state: State<'_, AppState>,
    name: String,
    members: Vec<String>,
    any_can_add: bool,
    history_week: bool,
) -> Result<GroupSendDto, String> {
    session(&state)?
        .group_create_with(&name, &members, any_can_add, history_week)
        .await
        .map_err(err)
}

#[tauri::command]
async fn group_create_large(
    state: State<'_, AppState>,
    name: String,
    members: Vec<String>,
) -> Result<GroupSendDto, String> {
    session(&state)?
        .group_create_large(&name, &members)
        .await
        .map_err(err)
}

#[tauri::command]
async fn group_set_history(
    state: State<'_, AppState>,
    id: String,
    week: bool,
) -> Result<GroupSendDto, String> {
    session(&state)?
        .group_set_history(&id, week)
        .await
        .map_err(err)
}

/// A file for a group: its bytes are the raw request body; the group, file name and caption are headers.
#[tauri::command]
async fn group_send_file(
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> Result<GroupSendDto, String> {
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else {
        return Err("expected the file's bytes".into());
    };
    let (id, file, caption) = (
        header(&request, "x-group"),
        header(&request, "x-filename"),
        header(&request, "x-caption"),
    );
    session(&state)?
        .group_send_file(&id, &file, bytes, &caption)
        .await
        .map_err(err)
}

#[tauri::command]
async fn group_send(
    state: State<'_, AppState>,
    id: String,
    text: String,
    reply_to: Option<String>,
) -> Result<GroupSendDto, String> {
    session(&state)?
        .group_send_reply(&id, &text, reply_to.as_deref())
        .await
        .map_err(err)
}

#[tauri::command]
async fn group_add(
    state: State<'_, AppState>,
    id: String,
    names: Vec<String>,
) -> Result<GroupSendDto, String> {
    session(&state)?.group_add(&id, &names).await.map_err(err)
}

#[tauri::command]
async fn group_remove(
    state: State<'_, AppState>,
    id: String,
    owner: String,
) -> Result<GroupSendDto, String> {
    session(&state)?
        .group_remove(&id, &owner)
        .await
        .map_err(err)
}

#[tauri::command]
async fn group_make_admin(
    state: State<'_, AppState>,
    id: String,
    owner: String,
) -> Result<GroupSendDto, String> {
    session(&state)?
        .group_make_admin(&id, &owner)
        .await
        .map_err(err)
}

#[tauri::command]
async fn group_rename(
    state: State<'_, AppState>,
    id: String,
    name: String,
) -> Result<GroupSendDto, String> {
    session(&state)?.group_rename(&id, &name).await.map_err(err)
}

#[tauri::command]
async fn group_set_add_by(
    state: State<'_, AppState>,
    id: String,
    any: bool,
) -> Result<GroupSendDto, String> {
    session(&state)?
        .group_set_add_by(&id, any)
        .await
        .map_err(err)
}

#[tauri::command]
async fn group_leave(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.group_leave(&id).await.map_err(err)
}

#[tauri::command]
async fn group_accept(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.group_accept(&id).await.map_err(err)
}

#[tauri::command]
async fn group_decline(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.group_decline(&id).await.map_err(err)
}

#[tauri::command]
async fn group_block(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.group_block(&id).await.map_err(err)
}

#[tauri::command]
async fn group_mark_read(state: State<'_, AppState>, id: String) -> Result<(), String> {
    session(&state)?.group_mark_read(&id).await.map_err(err)
}

#[tauri::command]
fn add_member_as_contact(
    state: State<'_, AppState>,
    owner: String,
    name: String,
) -> Result<String, String> {
    session(&state)?
        .add_member_as_contact(&owner, &name)
        .map_err(err)
}

#[tauri::command]
fn action_types() -> Vec<ActionTypeDto> {
    api::action_types()
}

#[tauri::command]
fn grant(state: State<'_, AppState>, request: GrantRequest) -> Result<(), String> {
    session(&state)?.grant(request).map_err(err)
}

#[tauri::command]
fn revoke(state: State<'_, AppState>, name: String) -> Result<bool, String> {
    session(&state)?.revoke(&name).map_err(err)
}

/// Decode `%XX` escapes (the UI percent-encodes header values so any name or
/// caption survives). Malformed escapes are kept as they are; never panics.
pub fn percent_decode(raw: &str) -> String {
    let bytes = raw.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = (bytes[i] == b'%' && i + 2 < bytes.len())
            .then(|| {
                std::str::from_utf8(&bytes[i + 1..i + 3])
                    .ok()
                    .and_then(|h| u8::from_str_radix(h, 16).ok())
            })
            .flatten();
        match hex {
            Some(b) => {
                out.push(b);
                i += 3;
            }
            None => {
                out.push(bytes[i]);
                i += 1;
            }
        }
    }
    String::from_utf8_lossy(&out).into_owned()
}

fn header(request: &tauri::ipc::Request<'_>, key: &str) -> String {
    percent_decode(
        request
            .headers()
            .get(key)
            .and_then(|v| v.to_str().ok())
            .unwrap_or(""),
    )
}

/// The file's bytes are the raw request body; the contact, file name and caption are headers.
#[tauri::command]
async fn send_file(
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> Result<spike_app::SentDto, String> {
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else {
        return Err("expected the file's bytes".into());
    };
    let (name, file, caption) = (
        header(&request, "x-contact"),
        header(&request, "x-filename"),
        header(&request, "x-caption"),
    );
    session(&state)?
        .send_file(&name, &file, bytes, &caption)
        .await
        .map_err(err)
}

/// What went between your own devices ("Send to my devices"), oldest first.
#[tauri::command]
fn own_notes(state: State<'_, AppState>) -> Result<Vec<MessageDto>, String> {
    session(&state)?.own_notes(200).map_err(err)
}

/// A note for your other devices only.
#[tauri::command]
async fn send_note_to_devices(state: State<'_, AppState>, text: String) -> Result<usize, String> {
    session(&state)?
        .send_to_devices(&text, None)
        .await
        .map_err(err)
}

/// A file (the raw body, its name in `x-filename`) for your other devices only.
#[tauri::command]
async fn send_file_to_devices(
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> Result<usize, String> {
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else {
        return Err("expected the file's bytes".into());
    };
    let file = header(&request, "x-filename");
    session(&state)?
        .send_to_devices("", Some((&file, bytes)))
        .await
        .map_err(err)
}

/// Where received files are saved: the Downloads folder (or `SPIKE_DESKTOP_DOWNLOADS`).
fn downloads(app: &tauri::AppHandle) -> Result<PathBuf, String> {
    match std::env::var_os("SPIKE_DESKTOP_DOWNLOADS") {
        Some(d) => Ok(PathBuf::from(d)),
        None => app.path().download_dir().map_err(|e| e.to_string()),
    }
}

/// `name`, `name (2)`, `name (3)`... whichever does not exist yet; never overwrites.
fn write_unique(dir: &std::path::Path, name: &str, bytes: &[u8]) -> Result<PathBuf, String> {
    use std::io::Write;
    std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
    let (stem, ext) = match name.rsplit_once('.') {
        Some((s, e)) if !s.is_empty() => (s.to_string(), format!(".{e}")),
        _ => (name.to_string(), String::new()),
    };
    for n in 1..1000 {
        let candidate = dir.join(if n == 1 {
            name.to_string()
        } else {
            format!("{stem} ({n}){ext}")
        });
        match std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&candidate)
        {
            Ok(mut f) => {
                f.write_all(bytes).map_err(|e| e.to_string())?;
                return Ok(candidate);
            }
            Err(e) if e.kind() == std::io::ErrorKind::AlreadyExists => continue,
            Err(e) => return Err(e.to_string()),
        }
    }
    Err("too many files with that name in the folder".into())
}

/// Fetch (and check) a message's file, then save it to Downloads. Returns the path.
#[tauri::command]
async fn save_attachment(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    id: String,
) -> Result<String, String> {
    let (name, bytes) = session(&state)?.attachment(&id).await.map_err(err)?;
    let dir = downloads(&app)?;
    write_unique(&dir, &name, &bytes).map(|p| p.display().to_string())
}

/// Open a web link from a message in the system browser. Only plain http(s) addresses are accepted, and no shell is
/// involved: the address is passed as a single argument to the system's own URL handler.
#[tauri::command]
fn open_url(url: String) -> Result<(), String> {
    let web = url.starts_with("https://") || url.starts_with("http://");
    if !web || url.len() > 2048 || url.chars().any(|c| c.is_control() || c.is_whitespace()) {
        return Err("Only web links (http or https) can be opened.".into());
    }
    #[cfg(windows)]
    let spawned = {
        use std::os::windows::process::CommandExt;
        std::process::Command::new("rundll32")
            .args(["url.dll,FileProtocolHandler", &url])
            .creation_flags(0x0800_0000)
            .spawn()
    };
    #[cfg(target_os = "macos")]
    let spawned = std::process::Command::new("open").arg(&url).spawn();
    #[cfg(all(unix, not(target_os = "macos")))]
    let spawned = std::process::Command::new("xdg-open").arg(&url).spawn();
    spawned
        .map(|_| ())
        .map_err(|e| format!("Could not open the browser: {e}"))
}

/// Fetch (and check) a message's file and hand the bytes to the window, for the image viewer. Nothing is saved.
#[tauri::command]
async fn attachment_bytes(
    state: State<'_, AppState>,
    id: String,
) -> Result<tauri::ipc::Response, String> {
    let (_name, bytes) = session(&state)?.attachment(&id).await.map_err(err)?;
    Ok(tauri::ipc::Response::new(bytes))
}

// ---- backup and recovery (ADR 0029)

#[tauri::command]
fn backup_new_key() -> String {
    api::backup::generate_key()
}

#[tauri::command]
fn backup_status(state: State<'_, AppState>) -> Result<api::backup::BackupStatusDto, String> {
    session(&state)?.backup_status().map_err(err)
}

/// Seal a backup with its own passphrase and save it to Downloads. Returns the path.
#[tauri::command]
async fn backup_export(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    passphrase: String,
    history: bool,
) -> Result<String, String> {
    let s = session(&state)?;
    // Argon2 at the backup's cost takes a moment: keep it off the UI thread.
    let bytes = tokio::task::spawn_blocking(move || s.backup_export(&passphrase, history))
        .await
        .map_err(|e| e.to_string())?
        .map_err(err)?;
    write_unique(
        &downloads(&app)?,
        "spike-identity-backup.spikebackup",
        &bytes,
    )
    .map(|p| p.display().to_string())
}

/// The file's bytes are the raw request body; its passphrase is a header.
#[tauri::command]
async fn backup_open(
    state: State<'_, AppState>,
    request: tauri::ipc::Request<'_>,
) -> Result<api::backup::BackupSummaryDto, String> {
    if api::exists(&state.dir) {
        return Err("this device already has an identity".into());
    }
    let tauri::ipc::InvokeBody::Raw(bytes) = request.body() else {
        return Err("expected the file's bytes".into());
    };
    let (bytes, passphrase) = (bytes.clone(), header(&request, "x-passphrase"));
    let (opened, summary) =
        tokio::task::spawn_blocking(move || api::backup::backup_open(&bytes, &passphrase))
            .await
            .map_err(|e| e.to_string())?
            .map_err(err)?;
    *state
        .backup
        .lock()
        .map_err(|_| "internal error".to_string())? = Some(opened);
    Ok(summary)
}

#[tauri::command]
async fn backup_restore(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    passphrase: String,
    relay: Option<String>,
) -> Result<(), String> {
    let opened = state
        .backup
        .lock()
        .map_err(|_| "internal error".to_string())?
        .take()
        .ok_or("open the backup file first")?;
    let s =
        api::backup::backup_restore(opened, &state.dir, passphrase, KdfParams::default(), relay)
            .await
            .map_err(err)?;
    set(&state, Some(s));
    start_listener(&app, &state);
    Ok(())
}

#[tauri::command]
fn backup_cancel(state: State<'_, AppState>) {
    if let Ok(mut b) = state.backup.lock() {
        *b = None;
    }
}

#[tauri::command]
async fn update_check(app: tauri::AppHandle) -> Result<updates::UpdateInfo, String> {
    updates::check(&app).await
}

#[tauri::command]
async fn update_install(app: tauri::AppHandle) -> Result<(), String> {
    updates::install(&app).await
}

#[derive(serde::Serialize)]
struct UpdateStatusDto {
    /// Automatic checks are on.
    auto: bool,
    /// A newer version is downloaded and verified, waiting for a restart.
    ready: Option<updates::Ready>,
}

/// What the screens need to show about updates. Needs no unlocked identity.
#[tauri::command]
fn update_status(state: State<'_, AppState>) -> UpdateStatusDto {
    UpdateStatusDto {
        auto: updates::auto_enabled(&state.dir),
        ready: updates::ready(),
    }
}

#[tauri::command]
fn update_set_auto(state: State<'_, AppState>, on: bool) -> Result<(), String> {
    updates::set_auto(&state.dir, on)
}

#[tauri::command]
fn qr_svg(text: String) -> Result<String, String> {
    api::qr_svg(&text).map_err(err)
}

#[tauri::command]
fn link_offer(state: State<'_, AppState>) -> Result<String, String> {
    session(&state)?.link_offer().map_err(err)
}

#[tauri::command]
async fn link_wait(state: State<'_, AppState>) -> Result<String, String> {
    session(&state)?
        .link_wait(Duration::from_secs(90))
        .await
        .map_err(err)
}

#[tauri::command]
async fn link_receive(state: State<'_, AppState>) -> Result<InstalledDto, String> {
    session(&state)?
        .link_receive(Duration::from_secs(120))
        .await
        .map_err(err)
}

#[tauri::command]
fn link_cancel(state: State<'_, AppState>) -> Result<(), String> {
    session(&state)?.link_cancel();
    Ok(())
}

#[tauri::command]
async fn link_begin(state: State<'_, AppState>, code: String) -> Result<String, String> {
    session(&state)?.link_begin(&code).await.map_err(err)
}

#[tauri::command]
async fn link_finish(
    state: State<'_, AppState>,
    history: String,
    days: u64,
) -> Result<LinkedDto, String> {
    session(&state)?
        .link_finish(&history, days)
        .await
        .map_err(err)
}

/// Windows only: a previous copy (or a webview it left behind) can hold the app's data folder, and then the
/// window cannot be created and a double-click appears to do nothing. Find such processes and offer to close them.
#[cfg(windows)]
mod single {
    use std::os::windows::process::CommandExt;
    use std::process::Command;

    const NO_WINDOW: u32 = 0x0800_0000;

    #[link(name = "user32")]
    extern "system" {
        fn MessageBoxW(h: isize, text: *const u16, caption: *const u16, kind: u32) -> i32;
    }

    fn wide(s: &str) -> Vec<u16> {
        s.encode_utf16().chain(std::iter::once(0)).collect()
    }

    /// Returns the button pressed: 6 = Yes, 7 = No, 1 = OK.
    pub fn message(text: &str, kind: u32) -> i32 {
        let (t, c) = (wide(text), wide("Spike Connect"));
        unsafe { MessageBoxW(0, t.as_ptr(), c.as_ptr(), kind | 0x0001_0000) }
    }

    /// Other Spike Connect processes, and webview processes using this app's data folder: (pid, name).
    fn others() -> Vec<(u32, String)> {
        let me = std::process::id();
        let script = "Get-CimInstance Win32_Process | Where-Object {             ($_.Name -eq 'spike-desktop.exe') -or             ($_.Name -eq 'msedgewebview2.exe' -and $_.CommandLine -match 'network.spike.connect') } |             ForEach-Object { \"$($_.ProcessId),$($_.Name)\" }";
        let Ok(out) = Command::new("powershell")
            .args(["-NoProfile", "-NonInteractive", "-Command", script])
            .creation_flags(NO_WINDOW)
            .output()
        else {
            return Vec::new();
        };
        String::from_utf8_lossy(&out.stdout)
            .lines()
            .filter_map(|l| {
                let (pid, name) = l.trim().split_once(',')?;
                Some((pid.parse::<u32>().ok()?, name.to_string()))
            })
            .filter(|(pid, _)| *pid != me)
            .collect()
    }

    /// Returns false if the user chose to quit instead of closing the others.
    pub fn clear_previous() -> bool {
        // A deliberate second identity (SPIKE_DESKTOP_HOME) is allowed to run next to the first.
        if std::env::var_os("SPIKE_DESKTOP_HOME").is_some() {
            return true;
        }
        let found = others();
        if found.is_empty() {
            return true;
        }
        let apps = found
            .iter()
            .filter(|(_, n)| n == "spike-desktop.exe")
            .count();
        let text = format!(
            "Spike Connect is already running, or did not close completely ({} app and {} helper process(es) found).

             Close them and start fresh?",
            apps,
            found.len() - apps
        );
        if message(&text, 0x24) != 6 {
            return false; // Yes/No + question icon; anything but Yes quits
        }
        for (pid, _) in &found {
            let _ = Command::new("taskkill")
                .args(["/F", "/PID", &pid.to_string()])
                .creation_flags(NO_WINDOW)
                .output();
        }
        std::thread::sleep(std::time::Duration::from_millis(1500));
        true
    }
}

pub fn run() {
    media::configure_webview();
    #[cfg(windows)]
    {
        // The window is created inside Tauri, which panics when it cannot; show why instead of vanishing.
        std::panic::set_hook(Box::new(|info| {
            single::message(&format!("Spike Connect could not start.\n\n{info}"), 0x10);
        }));
        if !single::clear_previous() {
            return;
        }
    }
    let builder = tauri::Builder::default().plugin(tauri_plugin_notification::init());
    #[cfg(feature = "updater")]
    let builder = builder.plugin(tauri_plugin_updater::Builder::new().build());
    builder
        .setup(|app| {
            // SPIKE_DESKTOP_HOME lets you run a second instance (another identity) on one machine.
            let dir = match std::env::var_os("SPIKE_DESKTOP_HOME") {
                Some(d) => PathBuf::from(d),
                None => app.path().app_data_dir()?,
            };
            app.manage(AppState {
                dir,
                session: Mutex::new(None),
                listener: Mutex::new(None),
                backup: Mutex::new(None),
                local_api: Mutex::new(None),
                local_api_error: Mutex::new(None),
            });
            if let Some(w) = app.get_webview_window("main") {
                media::install(&w);
            }
            #[cfg(target_os = "macos")]
            {
                use tauri::menu::{MenuBuilder, PredefinedMenuItem, SubmenuBuilder};
                let app_menu = SubmenuBuilder::new(app, "Spike Connect")
                    .item(&PredefinedMenuItem::about(
                        app,
                        Some("About Spike Connect"),
                        None,
                    )?)
                    .separator()
                    .item(&PredefinedMenuItem::hide(app, None)?)
                    .item(&PredefinedMenuItem::hide_others(app, None)?)
                    .item(&PredefinedMenuItem::show_all(app, None)?)
                    .separator()
                    .item(&PredefinedMenuItem::quit(app, None)?)
                    .build()?;
                let edit_menu = SubmenuBuilder::new(app, "Edit")
                    .item(&PredefinedMenuItem::undo(app, None)?)
                    .item(&PredefinedMenuItem::redo(app, None)?)
                    .separator()
                    .item(&PredefinedMenuItem::cut(app, None)?)
                    .item(&PredefinedMenuItem::copy(app, None)?)
                    .item(&PredefinedMenuItem::paste(app, None)?)
                    .item(&PredefinedMenuItem::select_all(app, None)?)
                    .build()?;
                let window_menu = SubmenuBuilder::new(app, "Window")
                    .item(&PredefinedMenuItem::minimize(app, None)?)
                    .item(&PredefinedMenuItem::maximize(app, None)?)
                    .separator()
                    .item(&PredefinedMenuItem::close_window(app, None)?)
                    .build()?;
                let menu = MenuBuilder::new(app)
                    .item(&app_menu)
                    .item(&edit_menu)
                    .item(&window_menu)
                    .build()?;
                app.set_menu(menu)?;
            }
            updates::start(app.handle().clone());
            {
                use tauri_plugin_notification::NotificationExt;
                let handle = app.handle().clone();
                app.notification()
                    .on_action(move |p| banner_clicked(&handle, p))?;
                app.notification()
                    .register_action_types(banner_action_types())?;
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            org_inspect,
            org_join,
            org_status,
            org_leave,
            org_admin,
            org_admin_create,
            org_console,
            org_issue_token,
            org_withdraw_token,
            org_revoke,
            org_publish_rules,
            app_status,
            apps,
            app_api_set,
            app_remove,
            app_decide,
            notify_banner,
            react,
            call_start,
            call_ice_servers,
            call_restart,
            call_restart_answer,
            call_restart_ask,
            call_accept,
            call_decline,
            call_hangup,
            call_fail,
            call_ice,
            call_wait,
            direct_status,
            direct_enable,
            direct_disable,
            direct_set_address,
            create_identity,
            backup_new_key,
            backup_status,
            backup_export,
            backup_open,
            backup_restore,
            backup_cancel,
            unlock,
            lock,
            overview,
            conversation,
            send,
            sync,
            mark_read,
            add_contact,
            create_invite,
            redeem_invite,
            replace_contact_key,
            rename_contact,
            change_passphrase,
            set_profile_name,
            set_media_access,
            mark_verified,
            agents,
            decide,
            set_relay,
            action_types,
            message_requests,
            accept_request,
            decline_request,
            block_request,
            blocked,
            unblock,
            set_relay_ca,
            set_allow_insecure,
            test_relay,
            edit_message,
            delete_message,
            remove_device,
            set_attention,
            grant,
            revoke,
            send_file,
            save_attachment,
            own_notes,
            presence_share,
            set_presence_share,
            peer_status,
            send_presence,
            send_note_to_devices,
            send_file_to_devices,
            attachment_bytes,
            open_url,
            link_offer,
            qr_svg,
            update_check,
            update_install,
            update_status,
            update_set_auto,
            link_wait,
            link_receive,
            link_cancel,
            link_begin,
            link_finish,
            group,
            group_conversation,
            group_create,
            group_create_large,
            group_set_history,
            group_send_file,
            group_send,
            group_add,
            group_remove,
            group_make_admin,
            group_rename,
            group_set_add_by,
            group_leave,
            group_accept,
            group_decline,
            group_block,
            group_mark_read,
            add_member_as_contact,
        ])
        .run(tauri::generate_context!())
        .expect("error while running Spike Connect");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn percent_decoding_handles_unicode_and_garbage() {
        assert_eq!(percent_decode("report.pdf"), "report.pdf");
        assert_eq!(percent_decode("a%20b%2Fc"), "a b/c");
        assert_eq!(
            percent_decode("%E0%B8%AA%E0%B8%A7%E0%B8%B1%E0%B8%AA%E0%B8%94%E0%B8%B5"),
            "สวัสดี"
        );
        // Truncated, non-hex and multi-byte after the percent sign are kept, not panicked on.
        assert_eq!(percent_decode("100%"), "100%");
        assert_eq!(percent_decode("%zz"), "%zz");
        assert_eq!(percent_decode("%é"), "%é");
        assert_eq!(percent_decode("%4"), "%4");
    }

    #[test]
    fn saved_files_never_overwrite_each_other() {
        let dir = std::env::temp_dir().join(format!("spike-desktop-dl-{}", std::process::id()));
        std::fs::remove_dir_all(&dir).ok();
        let a = write_unique(&dir, "report.pdf", b"one").unwrap();
        let b = write_unique(&dir, "report.pdf", b"two").unwrap();
        let c = write_unique(&dir, "noext", b"three").unwrap();
        let d = write_unique(&dir, "noext", b"four").unwrap();
        let names: Vec<String> = [a, b, c, d]
            .iter()
            .map(|p| p.file_name().unwrap().to_string_lossy().into_owned())
            .collect();
        assert_eq!(
            names,
            ["report.pdf", "report (2).pdf", "noext", "noext (2)"]
        );
        assert_eq!(std::fs::read(dir.join("report.pdf")).unwrap(), b"one");
        std::fs::remove_dir_all(&dir).ok();
    }
}
