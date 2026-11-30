use chrono::{DateTime, Duration, SecondsFormat, Utc};
use serde::Deserialize;
use std::collections::HashMap;
use std::path::{Path, PathBuf};

use crate::contracts::{
    Availability, ModelQuota, OriginKind, ProviderId, QuotaSnapshot, QuotaWindow,
};
use crate::quota::normalization::{epoch_ms_to_iso, to_remaining_from_fraction};
use crate::security::masking::{hash_account_key, mask_email};

/// External Windows collector runs every 5 minutes. Readings up to 12 minutes old
/// remain current (two 5-minute cycles plus execution margin); older snapshots or
/// windows past their reset_at timestamp are marked as previous readings (Stale).
pub const ANTIGRAVITY_CLI_TOLERANCE_SECS: i64 = 12 * 60;

#[derive(Debug, Deserialize)]
struct CliQuotasFile {
    version: u32,
    accounts: Vec<CliAccountEntry>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize)]
#[serde(rename_all = "snake_case")]
enum CliAccountState {
    Ok,
    Unavailable,
    AuthRequired,
}

#[derive(Debug, Deserialize)]
struct CliAccountEntry {
    id: String,
    label: String,
    observed_at: Option<String>,
    state: CliAccountState,
    #[serde(default)]
    windows: Option<Vec<CliWindowEntry>>,
}

#[derive(Debug, Deserialize)]
struct CliWindowEntry {
    group: String,
    window: String,
    remaining_fraction: Option<f64>,
    reset_at: Option<String>,
}

#[derive(Debug, Deserialize)]
struct AccountsFile {
    accounts: Option<Vec<AccountEntry>>,
}

#[derive(Debug, Deserialize)]
struct AccountEntry {
    email: Option<String>,
    enabled: Option<bool>,
    #[serde(rename = "cachedQuota")]
    cached_quota: Option<HashMap<String, ModelQuotaRaw>>,
    #[serde(rename = "cachedQuotaUpdatedAt")]
    cached_quota_updated_at: Option<i64>,
}

#[derive(Debug, Deserialize)]
struct ModelQuotaRaw {
    #[serde(rename = "remainingFraction")]
    remaining_fraction: Option<f64>,
    #[serde(rename = "resetTime")]
    reset_time: Option<String>,
    #[serde(rename = "modelCount")]
    #[allow(dead_code)]
    model_count: Option<u32>,
}

pub fn get_default_accounts_path() -> PathBuf {
    if let Ok(config_dir) = std::env::var("OPENCODE_CONFIG_DIR") {
        let p = PathBuf::from(config_dir).join("antigravity-accounts.json");
        if p.exists() {
            return p;
        }
    }

    if let Ok(user_profile) = std::env::var("USERPROFILE") {
        let p = PathBuf::from(user_profile)
            .join(".config")
            .join("opencode")
            .join("antigravity-accounts.json");
        if p.exists() {
            return p;
        }
    }

    if let Ok(home) = std::env::var("HOME") {
        let p = PathBuf::from(home)
            .join(".config")
            .join("opencode")
            .join("antigravity-accounts.json");
        if p.exists() {
            return p;
        }
    }

    // Default target even if not yet created
    let user_profile = std::env::var("USERPROFILE").unwrap_or_else(|_| ".".to_string());
    PathBuf::from(user_profile)
        .join(".config")
        .join("opencode")
        .join("antigravity-accounts.json")
}

pub fn parse_antigravity_accounts(
    json_str: &str,
    current_time_ms: i64,
) -> Result<Vec<QuotaSnapshot>, String> {
    let parsed: AccountsFile = match serde_json::from_str(json_str) {
        Ok(f) => f,
        Err(e) => return Err(format!("Falha no parser JSON do cache Google: {}", e)),
    };

    let accounts = parsed.accounts.unwrap_or_default();
    if accounts.is_empty() {
        return Ok(vec![QuotaSnapshot {
            schema_version: 1,
            provider_id: ProviderId::GoogleAntigravity,
            origin: OriginKind::AntigravityPluginCache,
            account_key: "google_no_accounts".to_string(),
            account_label: "Google (Sem contas conectadas)".to_string(),
            status: Availability::NotConfigured,
            observed_at: None,
            attempted_at: Some(epoch_ms_to_iso(current_time_ms).unwrap_or_default()),
            expires_at: None,
            source_version: Some("pieliesdie/opencode-antigravity-auth".to_string()),
            note: Some("Nenhuma conta encontrada em antigravity-accounts.json".to_string()),
            windows: vec![],
            models: vec![],
            warnings: vec!["Nenhuma conta Google configurada no plugin Antigravity".to_string()],
            raw_error_code: None,
        }]);
    }

    let mut snapshots = Vec::new();

    for (index, acc) in accounts.into_iter().enumerate() {
        let email_raw = acc
            .email
            .clone()
            .unwrap_or_else(|| format!("google-account-{}", index));
        let label = acc
            .email
            .as_deref()
            .map(mask_email)
            .unwrap_or_else(|| format!("Conta Google {}", index + 1));
        let key = hash_account_key(&email_raw);

        let mut warnings = Vec::new();
        let mut models = Vec::new();

        let updated_at_ms = acc.cached_quota_updated_at.unwrap_or(0);
        let observed_at = if updated_at_ms > 0 {
            epoch_ms_to_iso(updated_at_ms)
        } else {
            None
        };

        // Determine staleness
        let mut status = if updated_at_ms <= 0 {
            warnings.push("Não há snapshot local registrado pelo plugin.".to_string());
            Availability::NoData
        } else {
            let age_ms = (current_time_ms - updated_at_ms).max(0);
            let age_mins = age_ms / (60 * 1000);
            if age_mins > 1440 {
                // > 24 hours
                warnings.push(format!(
                    "Snapshot local expirado ({} horas atrás). Não reflete limites atuais.",
                    age_mins / 60
                ));
                Availability::Stale
            } else if age_mins > 15 {
                warnings.push(format!(
                    "Snapshot local de {} minutos atrás. Pode variar por uso recente.",
                    age_mins
                ));
                Availability::Stale
            } else {
                Availability::Ok
            }
        };

        if let Some(quota_map) = acc.cached_quota {
            let model_keys = ["gemini-flash", "gemini-pro", "claude"];
            for m_key in &model_keys {
                if let Some(q) = quota_map.get(*m_key) {
                    let display_name = match *m_key {
                        "gemini-flash" => "Gemini Flash",
                        "gemini-pro" => "Gemini Pro",
                        "claude" => "Claude (Antigravity)",
                        _ => *m_key,
                    };
                    let group_label = match *m_key {
                        "gemini-flash" => "Gemini Flash",
                        "gemini-pro" => "Gemini Pro",
                        "claude" => "Claude",
                        _ => "Outros",
                    };

                    models.push(ModelQuota {
                        model_id: format!("antigravity-{}", m_key),
                        display_name: display_name.to_string(),
                        remaining_percent: to_remaining_from_fraction(q.remaining_fraction),
                        reset_at: q.reset_time.clone(),
                        group_label: Some(group_label.to_string()),
                        source_exact: false,
                    });
                }
            }
        }

        if models.is_empty() && status != Availability::NoData {
            warnings.push("Nenhum modelo com quota encontrado no snapshot.".to_string());
        }

        if !models.iter().any(|m| m.remaining_percent.is_some()) {
            status = Availability::NoData;
        }
        if acc.enabled == Some(false) {
            status = Availability::Disabled;
        }

        snapshots.push(QuotaSnapshot {
            schema_version: 1,
            provider_id: ProviderId::GoogleAntigravity,
            origin: OriginKind::AntigravityPluginCache,
            account_key: key,
            account_label: label,
            status,
            observed_at,
            attempted_at: Some(epoch_ms_to_iso(current_time_ms).unwrap_or_default()),
            expires_at: if updated_at_ms > 0 {
                epoch_ms_to_iso(updated_at_ms + 15 * 60 * 1000)
            } else {
                None
            },
            source_version: Some("pieliesdie/opencode-antigravity-auth".to_string()),
            note: if acc.enabled == Some(false) {
                Some("Conta desativada no OpenCode".to_string())
            } else {
                None
            },
            windows: vec![],
            models,
            warnings,
            raw_error_code: None,
        });
    }

    Ok(snapshots)
}

pub fn read_local_antigravity_cache(
    custom_path: Option<&Path>,
) -> Result<Vec<QuotaSnapshot>, String> {
    let path = match custom_path {
        Some(p) => p.to_path_buf(),
        None => get_default_accounts_path(),
    };

    if !path.exists() {
        return Ok(vec![QuotaSnapshot {
            schema_version: 1,
            provider_id: ProviderId::GoogleAntigravity,
            origin: OriginKind::AntigravityPluginCache,
            account_key: "google_file_missing".to_string(),
            account_label: "Google Antigravity".to_string(),
            status: Availability::NotConfigured,
            observed_at: None,
            attempted_at: Some(chrono::Utc::now().to_rfc3339()),
            expires_at: None,
            source_version: Some("pieliesdie/opencode-antigravity-auth".to_string()),
            note: Some(format!(
                "Arquivo antigravity-accounts.json não encontrado no caminho padrão: {:?}",
                path
            )),
            windows: vec![],
            models: vec![],
            warnings: vec!["Arquivo de contas do plugin não encontrado.".to_string()],
            raw_error_code: Some("FILE_NOT_FOUND".to_string()),
        }]);
    }

    // Safety: Cap file size to 10MB
    let metadata = std::fs::metadata(&path)
        .map_err(|e| format!("Erro ao obter metadados do arquivo: {}", e))?;
    if metadata.len() > 10 * 1024 * 1024 {
        return Err("Arquivo antigravity-accounts.json excede o limite seguro de 10MB".to_string());
    }

    let content = std::fs::read_to_string(&path)
        .map_err(|e| format!("Erro de leitura somente-leitura do arquivo: {}", e))?;

    let now_ms = chrono::Utc::now().timestamp_millis();
    parse_antigravity_accounts(&content, now_ms)
}

/// Fixed atomic snapshot path produced by the external Windows collector (`%APPDATA%\QuotaDock\antigravity-cli-quotas.json`).
/// QuotaDock only reads this file and never invokes the CLI or reads token files for it.
pub fn get_antigravity_cli_quotas_path() -> PathBuf {
    crate::storage::get_app_db_path().with_file_name("antigravity-cli-quotas.json")
}

fn parse_window_seconds(window: &str) -> Option<i64> {
    let lower = window.trim().to_lowercase();
    match lower.as_str() {
        "weekly" | "semanal" | "week" | "1w" => return Some(7 * 86_400),
        "daily" | "diaria" | "diária" => return Some(86_400),
        _ => {}
    }
    if let Some(n) = lower
        .strip_suffix('h')
        .and_then(|v| v.parse::<i64>().ok())
        .filter(|v| *v > 0)
    {
        return n.checked_mul(3_600);
    }
    if let Some(n) = lower
        .strip_suffix('d')
        .and_then(|v| v.parse::<i64>().ok())
        .filter(|v| *v > 0)
    {
        return n.checked_mul(86_400);
    }
    if let Some(n) = lower
        .strip_suffix('m')
        .and_then(|v| v.parse::<i64>().ok())
        .filter(|v| *v > 0)
    {
        return n.checked_mul(60);
    }
    if let Some(n) = lower
        .strip_suffix('s')
        .and_then(|v| v.parse::<i64>().ok())
        .filter(|v| *v > 0)
    {
        return Some(n);
    }
    None
}

pub fn parse_antigravity_cli_quotas(
    json_str: &str,
    now: DateTime<Utc>,
) -> Result<Vec<QuotaSnapshot>, String> {
    let cleaned = json_str.trim_start_matches('\u{feff}');
    let parsed: CliQuotasFile = serde_json::from_str(cleaned)
        .map_err(|_| "Formato do snapshot Antigravity inválido".to_string())?;

    if parsed.version != 1 {
        return Err(format!(
            "Versão do snapshot Antigravity incompatível: {}",
            parsed.version
        ));
    }

    let attempted_at = Some(now.to_rfc3339_opts(SecondsFormat::AutoSi, true));

    if parsed.accounts.is_empty() {
        return Ok(vec![QuotaSnapshot {
            schema_version: 1,
            provider_id: ProviderId::GoogleAntigravity,
            origin: OriginKind::AntigravityCliSnapshot,
            account_key: "antigravity_cli_empty".to_string(),
            account_label: "Antigravity".to_string(),
            status: Availability::NotConfigured,
            observed_at: None,
            attempted_at,
            expires_at: None,
            source_version: Some("antigravity-cli-quotas/v1".to_string()),
            note: Some("Nenhum perfil Antigravity listado no snapshot local.".to_string()),
            windows: vec![],
            models: vec![],
            warnings: vec![],
            raw_error_code: None,
        }]);
    }

    let mut snapshots = Vec::with_capacity(parsed.accounts.len());

    for (index, acc) in parsed.accounts.into_iter().enumerate() {
        let raw_id = acc.id.trim();
        let account_key = if raw_id.is_empty() {
            format!("antigravity_profile_{}", index + 1)
        } else if raw_id.contains('@') {
            hash_account_key(raw_id)
        } else {
            raw_id.to_string()
        };

        let raw_label = acc.label.trim();
        let account_label = if raw_label.is_empty() {
            format!("Perfil {}", index + 1)
        } else if raw_label.contains('@') {
            mask_email(raw_label)
        } else {
            raw_label.to_string()
        };

        let mut invalid_observed_at = false;
        let observed_dt = match acc.observed_at.as_deref().map(str::trim) {
            Some(s) if !s.is_empty() => match DateTime::parse_from_rfc3339(s) {
                Ok(dt) => Some(dt.with_timezone(&Utc)),
                Err(_) => {
                    invalid_observed_at = true;
                    None
                }
            },
            _ => None,
        };
        let observed_at =
            observed_dt.map(|dt| dt.to_rfc3339_opts(SecondsFormat::AutoSi, true));

        // Preserve every group and window reported by the collector without model filtering or aggregation.
        let mut windows = Vec::new();
        let mut reset_times = Vec::new();
        for (win_idx, w) in acc.windows.unwrap_or_default().into_iter().enumerate() {
            let group = w.group.trim();
            let win_name = w.window.trim();
            let label = match (group.is_empty(), win_name.is_empty()) {
                (false, false) => format!("{} · {}", group, win_name),
                (false, true) => group.to_string(),
                (true, false) => win_name.to_string(),
                (true, true) => format!("Janela {}", win_idx + 1),
            };
            let remaining_percent = to_remaining_from_fraction(w.remaining_fraction);
            let used_percent = remaining_percent
                .map(|rem| ((100.0 - rem).clamp(0.0, 100.0) * 100.0).round() / 100.0);
            let reset_dt = w
                .reset_at
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .and_then(|s| DateTime::parse_from_rfc3339(s).ok())
                .map(|dt| dt.with_timezone(&Utc))
                .filter(|reset| {
                    // A full allowance can still carry the timestamp of its previous renewal.
                    !(w.remaining_fraction == Some(1.0)
                        && observed_dt.is_some_and(|observed| *reset <= observed))
                });
            if let Some(dt) = reset_dt {
                reset_times.push(dt);
            }
            windows.push(QuotaWindow {
                id: format!("{}:{}:{}", win_idx, group, win_name),
                label,
                used_percent,
                remaining_percent,
                window_seconds: parse_window_seconds(win_name),
                reset_at: reset_dt
                    .map(|dt| dt.to_rfc3339_opts(SecondsFormat::AutoSi, true)),
                allowed: remaining_percent.map(|rem| rem > 0.0),
                scope: if group.is_empty() {
                    None
                } else {
                    Some(group.to_string())
                },
            });
        }

        let has_valid_quota = windows.iter().any(|w| w.remaining_percent.is_some());
        let has_missing_quota = windows.iter().any(|w| w.remaining_percent.is_none());
        let age_secs = observed_dt.map(|obs| now.signed_duration_since(obs).num_seconds());
        let stale_by_age = age_secs.map_or(true, |secs| secs > ANTIGRAVITY_CLI_TOLERANCE_SECS);
        let expired_by_reset = reset_times.iter().any(|reset_dt| *reset_dt <= now);

        let expires_at = observed_dt.map(|obs| {
            let mut ttl = obs + Duration::seconds(ANTIGRAVITY_CLI_TOLERANCE_SECS);
            for reset_dt in &reset_times {
                if *reset_dt < ttl {
                    ttl = *reset_dt;
                }
            }
            ttl.to_rfc3339_opts(SecondsFormat::AutoSi, true)
        });

        let mut warnings = Vec::new();
        let mut note = None;
        let mut raw_error_code = None;

        let status = match acc.state {
            CliAccountState::Ok => {
                if !has_valid_quota {
                    note = Some(format!(
                        "Sem dados de quota para {}. Aguarde a próxima coleta ou verifique o perfil.",
                        account_label
                    ));
                    Availability::NoData
                } else if invalid_observed_at || observed_dt.is_none() {
                    warnings.push(
                        "Horário da última coleta desconhecido; exibindo leitura anterior."
                            .to_string(),
                    );
                    Availability::Stale
                } else if stale_by_age {
                    let mins = (age_secs.unwrap_or(0).max(60)) / 60;
                    warnings.push(format!(
                        "Última coleta há {} min; exibindo leitura anterior.",
                        mins
                    ));
                    Availability::Stale
                } else if expired_by_reset {
                    warnings.push(
                        "Horário de reset atingido; aguardando próxima coleta sem estimar novo saldo."
                            .to_string(),
                    );
                    Availability::Stale
                } else if has_missing_quota {
                    Availability::Partial
                } else {
                    Availability::Ok
                }
            }
            CliAccountState::Unavailable => {
                raw_error_code = Some("unavailable".to_string());
                if has_valid_quota {
                    note = Some(
                        "Coleta recente indisponível; exibindo última leitura deste perfil."
                            .to_string(),
                    );
                    Availability::Stale
                } else {
                    note = Some(format!(
                        "Falha ao coletar quota de {}. Verifique a conexão ou reconecte o perfil.",
                        account_label
                    ));
                    Availability::UnknownError
                }
            }
            CliAccountState::AuthRequired => {
                raw_error_code = Some("auth_required".to_string());
                if has_valid_quota {
                    note = Some(
                        "Reconexão necessária neste perfil; exibindo última leitura."
                            .to_string(),
                    );
                    Availability::UnauthorizedScope
                } else {
                    note = Some(format!(
                        "Reconexão necessária para {} no Antigravity.",
                        account_label
                    ));
                    Availability::UnauthorizedScope
                }
            }
        };

        snapshots.push(QuotaSnapshot {
            schema_version: 1,
            provider_id: ProviderId::GoogleAntigravity,
            origin: OriginKind::AntigravityCliSnapshot,
            account_key,
            account_label,
            status,
            observed_at,
            attempted_at: attempted_at.clone(),
            expires_at,
            source_version: Some("antigravity-cli-quotas/v1".to_string()),
            note,
            windows,
            models: vec![],
            warnings,
            raw_error_code,
        });
    }

    Ok(snapshots)
}

pub fn read_antigravity_cli_quotas(
    custom_path: Option<&Path>,
    now: DateTime<Utc>,
) -> Result<Option<Vec<QuotaSnapshot>>, String> {
    let path = match custom_path {
        Some(p) => p.to_path_buf(),
        None => get_antigravity_cli_quotas_path(),
    };
    if !path.exists() {
        return Ok(None);
    }
    let metadata = std::fs::metadata(&path)
        .map_err(|_| "Falha ao ler metadados do snapshot Antigravity".to_string())?;
    if metadata.len() > 10 * 1024 * 1024 {
        return Err("Snapshot Antigravity excede o limite seguro de 10 MB".to_string());
    }
    let content = std::fs::read_to_string(&path)
        .map_err(|_| "Falha ao ler snapshot Antigravity local".to_string())?;
    parse_antigravity_cli_quotas(&content, now).map(Some)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cache_does_not_invent_model_versions_or_valid_quota() {
        let json = r#"{"accounts":[{"email":"a@test.com","cachedQuotaUpdatedAt":1791752000000,"cachedQuota":{"gemini-flash":{"remainingFraction":null}}}]}"#;
        let s = parse_antigravity_accounts(json, 1791752000001).unwrap();
        assert_eq!(s[0].status, Availability::NoData);
        assert_eq!(s[0].models[0].display_name, "Gemini Flash");
    }

    #[test]
    fn empty_recent_cache_is_not_confirmed() {
        let json = r#"{"accounts":[{"email":"a@test.com","cachedQuotaUpdatedAt":1791752000000,"cachedQuota":{}}]}"#;
        assert_eq!(
            parse_antigravity_accounts(json, 1791752000001).unwrap()[0].status,
            Availability::NoData
        );
    }

    #[test]
    fn test_parse_valid_cache() {
        let fixture = include_str!("../../../../tests/fixtures/antigravity_valid.json");
        // Simulated current time: 5 minutes after cachedQuotaUpdatedAt (1791752000000 + 300_000)
        let now_ms = 1791752300000;
        let snapshots = parse_antigravity_accounts(fixture, now_ms).expect("Should parse");

        assert_eq!(snapshots.len(), 1);
        let s = &snapshots[0];
        assert_eq!(s.provider_id, ProviderId::GoogleAntigravity);
        assert_eq!(s.origin, OriginKind::AntigravityPluginCache);
        assert_eq!(s.status, Availability::Ok);
        assert_eq!(s.account_label, "d***@example.com");
        assert_eq!(s.models.len(), 3);

        // Flash: 0.42 -> 42.0
        let flash = s
            .models
            .iter()
            .find(|m| m.model_id == "antigravity-gemini-flash")
            .unwrap();
        assert_eq!(flash.remaining_percent, Some(42.0));
        assert_eq!(flash.display_name, "Gemini Flash");
        assert_eq!(flash.reset_at.as_deref(), Some("2026-10-11T23:30:00Z"));

        // Pro: 0.85 -> 85.0
        let pro = s
            .models
            .iter()
            .find(|m| m.model_id == "antigravity-gemini-pro")
            .unwrap();
        assert_eq!(pro.remaining_percent, Some(85.0));

        // Claude: 0.15 -> 15.0
        let claude = s
            .models
            .iter()
            .find(|m| m.model_id == "antigravity-claude")
            .unwrap();
        assert_eq!(claude.remaining_percent, Some(15.0));
    }

    #[test]
    fn test_parse_stale_cache() {
        let fixture = include_str!("../../../../tests/fixtures/antigravity_stale.json");
        // Simulated current time: 60 minutes after cachedQuotaUpdatedAt (1780000000000 + 3_600_000)
        let now_ms = 1780003600000;
        let snapshots = parse_antigravity_accounts(fixture, now_ms).expect("Should parse");

        assert_eq!(snapshots.len(), 1);
        let s = &snapshots[0];
        assert_eq!(s.status, Availability::Stale);
        assert_eq!(s.account_label, "s***@example.com");
        assert!(!s.warnings.is_empty());
        assert!(s.warnings[0].contains("60 minutos"));
    }

    #[test]
    fn test_parse_no_quota() {
        let fixture = include_str!("../../../../tests/fixtures/antigravity_no_quota.json");
        let now_ms = 1790000000000;
        let snapshots = parse_antigravity_accounts(fixture, now_ms).expect("Should parse");

        assert_eq!(snapshots.len(), 1);
        let s = &snapshots[0];
        assert_eq!(s.status, Availability::NoData);
        assert!(s.models.is_empty());
    }

    #[test]
    fn decodes_fixed_cli_contract_with_four_profiles_and_multiple_windows() {
        let now = DateTime::parse_from_rfc3339("2026-11-30T12:34:00Z")
            .unwrap()
            .with_timezone(&Utc);
        let raw = "\u{feff}{\"version\":1,\"accounts\":[\
            {\"id\":\"antigravity_atg_1\",\"label\":\"ATG 1\",\"observed_at\":\"2026-11-30T12:30:00Z\",\"state\":\"ok\",\"windows\":[\
                {\"group\":\"Gemini\",\"window\":\"5h\",\"remaining_fraction\":0.81,\"reset_at\":\"2026-11-30T13:00:00Z\"},\
                {\"group\":\"Gemini\",\"window\":\"7d\",\"remaining_fraction\":0.95,\"reset_at\":\"2026-12-05T12:00:00Z\"},\
                {\"group\":\"Claude/GPT\",\"window\":\"5h\",\"remaining_fraction\":0.0,\"reset_at\":\"2026-11-30T14:00:00Z\"},\
                {\"group\":\"Claude/GPT\",\"window\":\"weekly\",\"remaining_fraction\":0.62,\"reset_at\":\"2026-12-06T00:00:00Z\"}\
            ]},\
            {\"id\":\"antigravity_atg_2\",\"label\":\"ATG 2\",\"observed_at\":\"2026-11-30T12:30:00Z\",\"state\":\"unavailable\",\"windows\":[\
                {\"group\":\"Gemini\",\"window\":\"5h\",\"remaining_fraction\":0.44,\"reset_at\":\"2026-11-30T15:00:00Z\"}\
            ]},\
            {\"id\":\"antigravity_atg_3\",\"label\":\"ATG 3\",\"observed_at\":null,\"state\":\"unavailable\",\"windows\":[]},\
            {\"id\":\"antigravity_atg_4\",\"label\":\"ATG 4\",\"observed_at\":null,\"state\":\"auth_required\",\"windows\":[]}\
        ]}";

        let snapshots = parse_antigravity_cli_quotas(raw, now).expect("valid v1 contract");
        assert_eq!(snapshots.len(), 4);

        let p1 = &snapshots[0];
        assert_eq!(p1.origin, OriginKind::AntigravityCliSnapshot);
        assert_eq!(p1.account_key, "antigravity_atg_1");
        assert_eq!(p1.account_label, "ATG 1");
        assert_eq!(p1.status, Availability::Ok);
        assert_eq!(p1.windows.len(), 4);
        assert_eq!(p1.windows[0].label, "Gemini · 5h");
        assert_eq!(p1.windows[0].remaining_percent, Some(81.0));
        assert_eq!(p1.windows[0].window_seconds, Some(18_000));
        assert_eq!(p1.windows[1].label, "Gemini · 7d");
        assert_eq!(p1.windows[1].remaining_percent, Some(95.0));
        assert_eq!(p1.windows[1].window_seconds, Some(604_800));
        assert_eq!(p1.windows[2].label, "Claude/GPT · 5h");
        assert_eq!(p1.windows[2].remaining_percent, Some(0.0));
        assert_eq!(p1.windows[2].allowed, Some(false));
        assert_eq!(p1.windows[3].label, "Claude/GPT · weekly");
        assert_eq!(p1.windows[3].remaining_percent, Some(62.0));
        assert_eq!(p1.windows[3].window_seconds, Some(604_800));
        // Expires at earliest of (observed_at + 12m = 12:42Z) and earliest reset (13:00Z) -> 12:42Z
        assert_eq!(p1.expires_at.as_deref(), Some("2026-11-30T12:42:00Z"));

        let p2 = &snapshots[1];
        assert_eq!(p2.status, Availability::Stale);
        assert_eq!(p2.raw_error_code.as_deref(), Some("unavailable"));
        assert_eq!(p2.windows.len(), 1);
        assert_eq!(p2.windows[0].remaining_percent, Some(44.0));
        assert!(p2.warnings.is_empty());

        let p3 = &snapshots[2];
        assert_eq!(p3.status, Availability::UnknownError);
        assert_eq!(p3.observed_at, None);
        assert!(p3.windows.is_empty());
        assert!(p3.note.as_deref().unwrap().contains("ATG 3"));
        assert!(p3.warnings.is_empty());

        let p4 = &snapshots[3];
        assert_eq!(p4.status, Availability::UnauthorizedScope);
        assert!(p4.windows.is_empty());
        assert!(p4.note.as_deref().unwrap().contains("ATG 4"));
        assert!(p4.warnings.is_empty());
    }

    #[test]
    fn marks_stale_or_reset_expired_cli_snapshots_without_inventing_values() {
        let raw = r#"{
            "version": 1,
            "accounts": [
                {
                    "id": "antigravity_atg_1",
                    "label": "ATG 1",
                    "observed_at": "2026-11-30T12:00:00Z",
                    "state": "ok",
                    "windows": [
                        { "group": "Gemini", "window": "5h", "remaining_fraction": 0.81, "reset_at": "2026-11-30T16:00:00Z" }
                    ]
                },
                {
                    "id": "antigravity_atg_2",
                    "label": "ATG 2",
                    "observed_at": "2026-11-30T12:58:00Z",
                    "state": "ok",
                    "windows": [
                        { "group": "Claude/GPT", "window": "5h", "remaining_fraction": 0.0, "reset_at": "2026-11-30T13:00:00Z" },
                        { "group": "Claude/GPT", "window": "7d", "remaining_fraction": null, "reset_at": null }
                    ]
                },
                {
                    "id": "antigravity_atg_3",
                    "label": "ATG 3",
                    "observed_at": "2026-11-30T13:01:00Z",
                    "state": "auth_required",
                    "windows": [
                        { "group": "Gemini", "window": "5h", "remaining_fraction": 0.5, "reset_at": "2026-11-30T17:00:00Z" }
                    ]
                },
                {
                    "id": "antigravity_atg_4",
                    "label": "ATG 4",
                    "observed_at": "2026-11-30T13:01:00Z",
                    "state": "ok",
                    "windows": [
                        { "group": "Gemini", "window": "5h", "remaining_fraction": 0.7, "reset_at": "2026-11-30T17:00:00Z" },
                        { "group": "Claude/GPT", "window": "7d", "remaining_fraction": 1.0, "reset_at": "2026-11-30T13:00:00Z" }
                    ]
                }
            ]
        }"#;

        // 13:02Z: ATG 1 is 62 min old (> 12m tolerance); ATG 2 is 4 min old but its 13:00Z reset passed; ATG 3 requires auth with preserved windows.
        let now = DateTime::parse_from_rfc3339("2026-11-30T13:02:00Z")
            .unwrap()
            .with_timezone(&Utc);
        let snapshots = parse_antigravity_cli_quotas(raw, now).unwrap();

        assert_eq!(snapshots[0].status, Availability::Stale);
        assert_eq!(snapshots[0].windows[0].remaining_percent, Some(81.0));

        assert_eq!(snapshots[1].status, Availability::Stale);
        assert_eq!(snapshots[1].windows[0].remaining_percent, Some(0.0));
        assert_eq!(snapshots[1].windows[1].remaining_percent, None);
        assert_eq!(
            snapshots[1].expires_at.as_deref(),
            Some("2026-11-30T13:00:00Z")
        );

        assert_eq!(snapshots[2].status, Availability::UnauthorizedScope);
        assert_eq!(snapshots[2].raw_error_code.as_deref(), Some("auth_required"));
        assert_eq!(snapshots[2].windows[0].remaining_percent, Some(50.0));
        assert!(snapshots[2].warnings.is_empty());

        assert_eq!(snapshots[3].status, Availability::Ok);
        assert_eq!(snapshots[3].windows[1].remaining_percent, Some(100.0));
        assert_eq!(snapshots[3].windows[1].reset_at, None);

        assert!(parse_antigravity_cli_quotas(r#"{"version":2,"accounts":[]}"#, now).is_err());
    }
}
