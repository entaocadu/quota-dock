pub mod contracts;
pub mod providers;
pub mod quota {
    pub mod normalization;
}
pub mod security {
    pub mod masking;
}
pub mod storage;
pub mod tray;

use crate::contracts::*;
use crate::providers::live::*;
use crate::storage::*;
use rusqlite::Connection;
use std::sync::atomic::{AtomicU32, Ordering};
use std::time::{Duration, Instant};
use tauri::{Emitter, Manager};
use tauri_plugin_autostart::ManagerExt;

#[derive(Default)]
struct QuotaService {
    cache: tokio::sync::Mutex<Option<(Instant, Option<std::time::SystemTime>, Vec<QuotaSnapshot>)>>,
    gate: tokio::sync::Mutex<()>,
    last_refresh: tokio::sync::Mutex<Option<Instant>>,
    poll_mins: AtomicU32,
}

#[cfg(windows)]
const CREATE_NO_WINDOW: u32 = 0x08000000;
const TASK_NAME: &str = r"\QuotaDock-Antigravity-CLI-Quotas";
const SNAPSHOT_WAIT_TIMEOUT: Duration = Duration::from_secs(105);
const SNAPSHOT_POLL_INTERVAL: Duration = Duration::from_millis(500);

fn cli_snapshot_mtime() -> Option<std::time::SystemTime> {
    std::fs::metadata(providers::antigravity::get_antigravity_cli_quotas_path())
        .ok()
        .and_then(|m| m.modified().ok())
}
fn db() -> Result<Connection, String> {
    let conn = Connection::open(get_app_db_path()).map_err(|_| "Falha ao abrir banco local")?;
    init_db(&conn).map_err(|_| "Falha ao preparar banco local")?;
    Ok(conn)
}

async fn trigger_antigravity_task() -> Result<(), String> {
    #[cfg(windows)]
    {
        tokio::task::spawn_blocking(|| {
            use std::os::windows::process::CommandExt;
            let output = std::process::Command::new("schtasks.exe")
                .args(["/run", "/tn", TASK_NAME])
                .creation_flags(CREATE_NO_WINDOW)
                .output()
                .map_err(|e| format!("Falha ao executar schtasks.exe: {}", e))?;

            if !output.status.success() {
                let stderr = String::from_utf8_lossy(&output.stderr);
                let stdout = String::from_utf8_lossy(&output.stdout);
                let err = if !stderr.trim().is_empty() {
                    stderr.trim()
                } else {
                    stdout.trim()
                };
                return Err(format!("schtasks.exe falhou: {}", err));
            }
            Ok(())
        })
        .await
        .map_err(|e| format!("Falha na execução assíncrona do schtasks: {}", e))?
    }
    #[cfg(not(windows))]
    {
        Err("Task agendado disponível apenas no Windows".into())
    }
}

async fn wait_for_new_cli_snapshot(
    initial_mtime: Option<std::time::SystemTime>,
    timeout: Duration,
) -> Result<Vec<QuotaSnapshot>, String> {
    let start = Instant::now();
    let cli_path = providers::antigravity::get_antigravity_cli_quotas_path();
    loop {
        tokio::time::sleep(SNAPSHOT_POLL_INTERVAL).await;
        let current_mtime = cli_snapshot_mtime();
        let changed = match (initial_mtime, current_mtime) {
            (None, Some(_)) => true,
            (Some(init), Some(curr)) => curr > init,
            _ => false,
        };
        if changed {
            tokio::time::sleep(Duration::from_millis(60)).await;
            match providers::antigravity::read_antigravity_cli_quotas(
                Some(&cli_path),
                chrono::Utc::now(),
            ) {
                Ok(Some(snaps)) => return Ok(snaps),
                Ok(None) => {}
                Err(err) => {
                    tokio::time::sleep(Duration::from_millis(150)).await;
                    if let Ok(Some(snaps)) = providers::antigravity::read_antigravity_cli_quotas(
                        Some(&cli_path),
                        chrono::Utc::now(),
                    ) {
                        return Ok(snaps);
                    }
                    return Err(err);
                }
            }
        }
        if start.elapsed() >= timeout {
            return Err(
                "Tempo limite esgotado ao aguardar novo snapshot Antigravity (~105s)".into(),
            );
        }
    }
}

async fn refresh_antigravity_manual() -> Result<Vec<QuotaSnapshot>, String> {
    let initial_mtime = cli_snapshot_mtime();
    let task_result = trigger_antigravity_task().await;
    match task_result {
        Ok(()) => wait_for_new_cli_snapshot(initial_mtime, SNAPSHOT_WAIT_TIMEOUT).await,
        Err(task_err) => {
            // Evita regressão para instalações sem coletor local: mantém integração anterior
            let fallback = query_google_live().await;
            match fallback {
                Ok(snaps) if !snaps.is_empty() => Ok(snaps),
                Ok(_) | Err(_) => fallback.map_err(|e| {
                    format!(
                        "Falha no coletor ({}) e na integração anterior: {}",
                        task_err, e
                    )
                }),
            }
        }
    }
}

fn retain_previous_readings(
    current: Vec<QuotaSnapshot>,
    previous: &[QuotaSnapshot],
) -> Vec<QuotaSnapshot> {
    let mut result = Vec::new();
    for s in current {
        let failed = matches!(
            s.status,
            Availability::NetworkError
                | Availability::UnknownError
                | Availability::SourceChanged
                | Availability::Stale
        );
        let matches = previous.iter().filter(|old| {
            old.provider_id == s.provider_id
                && (s.origin != OriginKind::AntigravityCliSnapshot || old.origin == s.origin)
                && (old.account_key == s.account_key || s.account_key == "source-error")
                && (!old.windows.is_empty() || !old.models.is_empty())
        });
        let mut preserved = false;
        if failed {
            for old in matches {
                let old_time = old
                    .observed_at
                    .as_deref()
                    .and_then(|s| chrono::DateTime::parse_from_rfc3339(s).ok());
                let new_time = s
                    .observed_at
                    .as_deref()
                    .and_then(|s| chrono::DateTime::parse_from_rfc3339(s).ok());
                if old_time > new_time || (s.models.is_empty() && s.windows.is_empty()) {
                    let mut cached = old.clone();
                    cached.status = Availability::Stale;
                    cached.attempted_at = s.attempted_at.clone();
                    cached.raw_error_code = s.raw_error_code.clone().or(old.raw_error_code.clone());
                    cached.warnings = s.warnings.clone();
                    if let Some(note) = &s.note {
                        if !cached.warnings.contains(note) && cached.note.as_ref() != Some(note) {
                            cached.warnings.push(note.clone());
                        }
                    }
                    result.push(cached);
                    preserved = true;
                }
            }
        }
        if !preserved {
            result.push(s);
        }
    }
    result
}

#[tauri::command]
async fn get_overview(app: tauri::AppHandle) -> Result<Vec<QuotaSnapshot>, String> {
    let state = app.state::<QuotaService>();
    let current_mtime = cli_snapshot_mtime();

    {
        let cache_guard = state.cache.lock().await;
        if let Some((_, cached_mtime, data)) = &*cache_guard {
            if *cached_mtime == current_mtime {
                return Ok(data.clone());
            }
        }
    }

    let mut snapshots = Vec::new();

    // 1. Antigravity local source
    let cli_path = providers::antigravity::get_antigravity_cli_quotas_path();
    if cli_path.exists() {
        if let Ok(Some(cli_snaps)) = providers::antigravity::read_antigravity_cli_quotas(
            Some(&cli_path),
            chrono::Utc::now(),
        ) {
            snapshots.extend(cli_snaps);
        }
    } else if let Ok(plugin_snaps) = providers::antigravity::read_local_antigravity_cache(None) {
        snapshots.extend(plugin_snaps);
    }

    // 2. Outros provedores do banco local persistido
    if let Ok(conn) = db() {
        if let Ok(persisted) = storage::get_latest_cached_snapshots(&conn) {
            for s in persisted {
                if s.provider_id != ProviderId::GoogleAntigravity {
                    snapshots.push(s);
                }
            }
        }
    } else {
        let cache_guard = state.cache.lock().await;
        if let Some((_, _, old_data)) = &*cache_guard {
            for s in old_data {
                if s.provider_id != ProviderId::GoogleAntigravity {
                    snapshots.push(s.clone());
                }
            }
        }
    }

    *state.cache.lock().await = Some((Instant::now(), current_mtime, snapshots.clone()));
    Ok(snapshots)
}

#[tauri::command]
async fn request_refresh(app: tauri::AppHandle) -> Result<Vec<QuotaSnapshot>, String> {
    let state = app.state::<QuotaService>();
    let _guard = state.gate.lock().await;

    // Proteção contra cliques concorrentes / disparos múltiplos rápidos
    if let Some(last) = *state.last_refresh.lock().await {
        if last.elapsed() < Duration::from_secs(3) {
            if let Some((_, _, data)) = &*state.cache.lock().await {
                return Ok(data.clone());
            }
        }
    }

    let current_mtime = cli_snapshot_mtime();
    let cli_configured = current_mtime.is_some()
        || providers::antigravity::get_antigravity_cli_quotas_path().exists();

    // Dispara atualização sob demanda do Antigravity e OpenAI em paralelo
    let (google_res, openai_res) =
        tokio::join!(refresh_antigravity_manual(), query_openai_live());

    let mut google_error = None;
    let mut snapshots = match google_res {
        Ok(snaps) => snaps,
        Err(e) => {
            google_error = Some(e.clone());
            vec![failure(
                ProviderId::GoogleAntigravity,
                if cli_configured {
                    OriginKind::AntigravityCliSnapshot
                } else {
                    OriginKind::AntigravityPrivateOptIn
                },
                if e.contains("Formato") || e.contains("Versão") || e.contains("inválido") {
                    Availability::SourceChanged
                } else {
                    Availability::UnknownError
                },
                &e,
            )]
        }
    };

    let mut openai_error = None;
    let openai_snaps = match openai_res {
        Ok(snaps) => snaps,
        Err(e) => {
            openai_error = Some(e.clone());
            vec![failure(
                ProviderId::OpenaiCodex,
                OriginKind::CodexLocalUsage,
                if e.contains("Formato") || e.contains("corresponde") {
                    Availability::SourceChanged
                } else if e.contains("não encontrado") {
                    Availability::NotConfigured
                } else if e.contains("login inválido") || e.contains("Conecte") {
                    Availability::UnauthorizedScope
                } else {
                    Availability::NetworkError
                },
                &e,
            )]
        }
    };
    snapshots.extend(openai_snaps);

    if let Some((_, _, previous)) = &*state.cache.lock().await {
        snapshots = retain_previous_readings(snapshots, previous);
    }

    if let Ok(conn) = db() {
        for s in &snapshots {
            let _ = save_snapshot(&conn, s);
        }
        let _ = conn.execute(
            "DELETE FROM snapshots WHERE id NOT IN (SELECT id FROM snapshots ORDER BY id DESC LIMIT 2000)",
            [],
        );
    }

    let updated_mtime = cli_snapshot_mtime();
    *state.cache.lock().await = Some((Instant::now(), updated_mtime, snapshots.clone()));
    *state.last_refresh.lock().await = Some(Instant::now());
    let _ = app.emit("quotas-updated", &snapshots);

    // Se a coleta sob demanda do Antigravity falhou, reporta o erro preservando os dados anteriores
    if let Some(err) = google_error {
        return Err(err);
    }
    if let Some(err) = openai_error {
        if snapshots
            .iter()
            .all(|s| s.provider_id != ProviderId::OpenaiCodex || s.status != Availability::Ok)
            && !snapshots
                .iter()
                .any(|s| s.provider_id == ProviderId::OpenaiCodex && !s.windows.is_empty())
        {
            return Err(err);
        }
    }

    Ok(snapshots)
}
#[tauri::command]
fn get_settings() -> Result<PublicSettings, String> {
    load_settings(&db()?).map_err(|_| "Falha ao ler ajustes".into())
}
#[tauri::command]
fn update_settings(
    app: tauri::AppHandle,
    patch: SafeSettingsPatch,
) -> Result<PublicSettings, String> {
    if patch
        .poll_interval_mins
        .is_some_and(|v| ![1, 2, 5, 10].contains(&v))
    {
        return Err("Intervalo inválido".into());
    }
    if patch
        .theme
        .as_deref()
        .is_some_and(|t| !is_valid_theme_id(t))
    {
        return Err("Tema inválido".into());
    }
    let conn = db()?;
    let mut s = load_settings(&conn).map_err(|_| "Falha ao ler ajustes")?;
    if let Some(start) = patch.start_with_windows {
        if start {
            app.autolaunch().enable()
        } else {
            app.autolaunch().disable()
        }
        .map_err(|_| "Falha ao registrar inicialização no Windows")?;
        s.start_with_windows = start;
    }
    if let Some(interval) = patch.poll_interval_mins {
        if ![1, 2, 5, 10].contains(&interval) {
            return Err("Intervalo inválido".into());
        }
        s.poll_interval_mins = interval;
    }
    if let Some(theme) = patch.theme {
        s.theme = theme;
    }
    let previous = s.clone();
    if let Some(pinned) = patch.pinned {
        s.pinned = pinned;
    }
    if let Some(taskbar) = patch.show_in_taskbar {
        s.show_in_taskbar = taskbar;
    }
    if let Some(window) = app.get_webview_window("main") {
        tray::apply_preferences(&window, s.pinned, s.show_in_taskbar)
            .map_err(|_| "Falha ao ajustar comportamento da janela")?;
    }
    if save_settings(&conn, &s).is_err() {
        if let Some(window) = app.get_webview_window("main") {
            let _ = tray::apply_preferences(&window, previous.pinned, previous.show_in_taskbar);
        }
        return Err("Falha ao salvar ajustes".into());
    }
    app.state::<QuotaService>()
        .poll_mins
        .store(s.poll_interval_mins, Ordering::Relaxed);
    Ok(s)
}
#[tauri::command]
fn hide_window(window: tauri::WebviewWindow) {
    tray::hide_flyout(&window, false);
}
#[tauri::command]
fn get_window_state(app: tauri::AppHandle) -> tray::WindowState {
    tray::window_state(&app)
}
#[tauri::command]
fn show_flyout_ready(window: tauri::WebviewWindow, token: u32) -> Result<bool, String> {
    tray::show_ready(&window, token).map_err(|_| "Falha ao abrir janela".into())
}
#[tauri::command]
fn finish_hide(window: tauri::WebviewWindow, token: u32) -> Result<bool, String> {
    tray::finish_hide(&window, token).map_err(|_| "Falha ao recolher janela".into())
}
#[tauri::command]
fn start_dragging(window: tauri::WebviewWindow) -> Result<(), String> {
    tray::start_dragging(&window)
}
#[tauri::command]
async fn connect_openai(app: tauri::AppHandle, account_key: Option<String>) -> Result<(), String> {
    providers::native_auth::begin_login(app, account_key).await
}
#[tauri::command]
fn openai_connections() -> Vec<providers::native_auth::ConnectedAccount> {
    providers::native_auth::connected_accounts()
}
#[tauri::command]
fn resize_flyout(window: tauri::WebviewWindow, height: f64) -> Result<(), String> {
    tray::resize_flyout(&window, height).map_err(|_| "Falha ao ajustar janela".into())
}
#[tauri::command]
fn get_history(limit: Option<usize>) -> Result<Vec<QuotaSnapshot>, String> {
    storage::get_history(&db()?, limit.unwrap_or(50).min(2000))
        .map_err(|_| "Falha ao ler histórico".into())
}
#[tauri::command]
fn clear_history() -> Result<(), String> {
    storage::clear_history(&db()?).map_err(|_| "Falha ao limpar histórico".into())
}
#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .plugin(tauri_plugin_single_instance::init(|app, args, _| {
            if args.iter().any(|a| a == "--show") {
                let _ = tray::show_flyout(app, None);
            }
        }))
        .plugin(tauri_plugin_autostart::init(
            tauri_plugin_autostart::MacosLauncher::LaunchAgent,
            Some(vec!["--background"]),
        ))
        .manage(QuotaService::default())
        .manage(tray::FlyoutState::default())
        .setup(|app| {
            tray::setup_tray(app.handle())?;
            let conn = db().map_err(std::io::Error::other)?;
            let migrated: bool = conn.query_row(
                "SELECT EXISTS(SELECT 1 FROM settings WHERE key='compact_tray_v2')",
                [],
                |r| r.get(0),
            )?;
            let mut settings = load_settings(&conn)?;
            if !migrated {
                settings.start_with_windows = true;
                settings.poll_interval_mins = 1;
                settings.pinned = false;
                settings.google_live_opt_in = true;
                save_settings(&conn, &settings)?;
                conn.execute(
                    "INSERT INTO settings(key,value) VALUES('compact_tray_v2','1')",
                    [],
                )?;
            }
            if settings.start_with_windows {
                app.autolaunch().enable()?;
            } else {
                app.autolaunch().disable()?;
            }
            app.state::<QuotaService>()
                .poll_mins
                .store(settings.poll_interval_mins, Ordering::Relaxed);
            if let Some(window) = app.get_webview_window("main") {
                tray::apply_preferences(&window, settings.pinned, settings.show_in_taskbar)?;
                let win = window.clone();
                window.on_window_event(move |event| match event {
                    tauri::WindowEvent::CloseRequested { api, .. } => {
                        api.prevent_close();
                        tray::hide_flyout(&win, false);
                    }
                    tauri::WindowEvent::Focused(false) => tray::hide_on_blur(&win),
                    tauri::WindowEvent::Focused(true) => tray::restore_from_taskbar(&win),
                    _ => {}
                });
            }
            if std::env::args().any(|a| a == "--show") {
                let _ = tray::show_flyout(app.handle(), None);
            } else if let Some(window) = app.get_webview_window("main") {
                tray::start_minimized(&window)?;
            }
            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            get_overview,
            request_refresh,
            get_settings,
            update_settings,
            hide_window,
            get_window_state,
            show_flyout_ready,
            finish_hide,
            start_dragging,
            get_history,
            clear_history,
            connect_openai,
            openai_connections,
            resize_flyout
        ])
        .run(tauri::generate_context!())
        .expect("Falha ao iniciar QuotaDock");
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn retains_previous_cli_profiles_on_transient_source_failure_without_repeating_notes() {
        let previous = providers::antigravity::parse_antigravity_cli_quotas(
            r#"{
                "version": 1,
                "accounts": [
                    {
                        "id": "antigravity_atg_1",
                        "label": "ATG 1",
                        "observed_at": "2026-11-30T12:30:00Z",
                        "state": "ok",
                        "windows": [
                            { "group": "Gemini", "window": "5h", "remaining_fraction": 0.81, "reset_at": "2026-11-30T15:00:00Z" }
                        ]
                    },
                    {
                        "id": "antigravity_atg_2",
                        "label": "ATG 2",
                        "observed_at": "2026-11-30T12:30:00Z",
                        "state": "ok",
                        "windows": [
                            { "group": "Claude/GPT", "window": "5h", "remaining_fraction": 0.52, "reset_at": "2026-11-30T15:00:00Z" }
                        ]
                    }
                ]
            }"#,
            chrono::DateTime::parse_from_rfc3339("2026-11-30T12:31:00Z")
                .unwrap()
                .with_timezone(&chrono::Utc),
        )
        .unwrap();

        let err = failure(
            ProviderId::GoogleAntigravity,
            OriginKind::AntigravityCliSnapshot,
            Availability::SourceChanged,
            "Formato do snapshot Antigravity inválido",
        );

        let retained = retain_previous_readings(vec![err.clone()], &previous);
        assert_eq!(retained.len(), 2);
        assert_eq!(retained[0].account_label, "ATG 1");
        assert_eq!(retained[0].status, Availability::Stale);
        assert_eq!(retained[1].account_label, "ATG 2");
        assert_eq!(retained[1].status, Availability::Stale);
        assert_eq!(retained[0].warnings.len(), 1);

        // Second consecutive identical failure does not duplicate the warning.
        let retained_again = retain_previous_readings(vec![err], &retained);
        assert_eq!(retained_again[0].warnings.len(), 1);
    }

    #[tokio::test]
    async fn wait_for_new_cli_snapshot_times_out_when_no_update_occurs() {
        let initial_mtime = cli_snapshot_mtime();
        let result = wait_for_new_cli_snapshot(initial_mtime, Duration::from_millis(50)).await;
        assert!(result.is_err());
        assert!(result.unwrap_err().contains("Tempo limite esgotado"));
    }
}
