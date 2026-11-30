import React from "react";
import type { QuotaSnapshot, Availability } from "../contracts";
const labels: Record<Availability, string> = {
  ok: "Ao vivo",
  partial: "Parcial",
  stale: "Leitura anterior",
  disabled: "Desativada",
  not_configured: "Sem conta",
  not_installed: "Não instalado",
  unauthorized_scope: "Autenticação",
  forbidden: "Acesso bloqueado",
  rate_limited: "Limite atingido",
  offline: "Sem conexão",
  network_error: "Falha de conexão",
  source_changed: "Fonte alterada",
  no_data: "Sem leitura",
  unknown_error: "Falha na consulta",
};
const percent = (n: number | null) =>
  n !== null && Number.isFinite(n) && n >= 0 && n <= 100
    ? n.toLocaleString("pt-BR", { maximumFractionDigits: 1 }) + "%"
    : "Sem leitura";
const reset = (iso: string | null, nowMs = Date.now()) => {
  if (!iso) return null;
  const d = new Date(iso);
  if (!Number.isFinite(d.getTime())) return null;
  return (
    "Renova " +
    d.toLocaleString("pt-BR", {
      day: "2-digit",
      month: "2-digit",
      hour: "2-digit",
      minute: "2-digit",
    }) +
    (d.getTime() <= nowMs ? " · expirada" : "")
  );
};
export const QuotaCard: React.FC<{
  snapshot: QuotaSnapshot;
  onOpenHelp?: (key: string) => void;
}> = ({ snapshot: s }) => {
  const nowMs = Date.now();
  const google = s.providerId === "google-antigravity";
  const antigravityCli = s.origin === "antigravity_cli_snapshot";
  const providerLabel = antigravityCli ? "Antigravity" : google ? "Google" : "OpenAI";
  const usesWindows = s.windows.length > 0;
  const usesModelSummary = google && !usesWindows && s.models.length > 0;
  const groups = new Map<string, typeof s.models>();
  if (usesModelSummary) {
    for (const m of s.models) {
      const key = m.groupLabel || m.displayName;
      groups.set(key, [...(groups.get(key) || []), m]);
    }
  }
  const rows = usesWindows
    ? s.windows.map((w) => ({
        id: w.id,
        label: w.label,
        value: w.remainingPercent,
        reset: w.resetAt,
      }))
    : usesModelSummary
      ? [...groups].map(([label, models]) => {
          const m = models
            .filter(
              (x) =>
                x.remainingPercent !== null &&
                Number.isFinite(x.remainingPercent),
            )
            .sort((a, b) => a.remainingPercent! - b.remainingPercent!)[0];
          return {
            id: label,
            label,
            value: m?.remainingPercent ?? null,
            reset: m?.resetAt ?? null,
          };
        })
      : [];
  const hasSavedReading = rows.some(
    (r) => r.value !== null && Number.isFinite(r.value),
  );
  const hasExpiredReset = rows.some((r) => {
    if (!r.reset) return false;
    const t = new Date(r.reset).getTime();
    return Number.isFinite(t) && t <= nowMs;
  });
  const hasFailureWithSavedRows =
    hasSavedReading &&
    s.status !== "ok" &&
    s.status !== "partial" &&
    s.status !== "rate_limited";
  const old =
    s.status === "stale" ||
    hasFailureWithSavedRows ||
    hasExpiredReset ||
    (!!s.expiresAt && new Date(s.expiresAt).getTime() <= nowMs);
  const badgeLabel = old
    ? s.status === "unauthorized_scope"
      ? "Autenticação · Leitura anterior"
      : s.rawErrorCode === "unavailable"
        ? "Leitura anterior · falha"
        : "Leitura anterior"
    : antigravityCli && s.status === "ok"
      ? "Atualizada"
      : labels[s.status];
  const source =
    antigravityCli
      ? "Antigravity"
      : s.origin === "antigravity_plugin_cache"
        ? "Cache do OpenCode"
        : google
          ? "Google · consulta direta"
          : s.origin === "opencode_openai_usage"
            ? "OpenCode · consulta direta"
            : s.origin === "openai_quota_login"
              ? "OpenAI · conexão QuotaDock"
              : "OpenAI · login local do Codex";
  const date = s.observedAt ? new Date(s.observedAt) : null;
  const sourceSummary =
    source +
    (date && Number.isFinite(date.getTime())
      ? " · " +
        date.toLocaleTimeString("pt-BR", {
          hour: "2-digit",
          minute: "2-digit",
        })
      : "");
  const detailWarnings = s.warnings.filter((w) => w && w !== s.note);
  const exactModels = usesModelSummary
    ? s.models.filter((m) => m.sourceExact)
    : [];
  const hasDetailsBody =
    rows.length > 0 || detailWarnings.length > 0 || exactModels.length > 0;
  return (
    <section
      className={"quota-card" + (old ? " stale" : "")}
      aria-label={providerLabel + " " + s.accountLabel}
    >
      <div className="card-header">
        <span className="provider-name">
          {providerLabel}
          <span className="account-label">{s.accountLabel}</span>
        </span>
        <span
          className={"badge" + (old || s.status !== "ok" ? " attention" : "")}
        >
          {badgeLabel}
        </span>
      </div>
      <div className="quota-rows">
        {rows.map((r) => {
          const resetLabel = reset(r.reset, nowMs);
          return (
            <div
              className="quota-item"
              key={r.id}
              title={resetLabel || undefined}
            >
              <div className="quota-item-header">
                <span className="quota-label">{r.label}</span>
                <span className="quota-item-meta">
                  {resetLabel && (
                    <span className="reset-time">{resetLabel}</span>
                  )}
                  <span className="quota-value">{percent(r.value)}</span>
                </span>
              </div>
              <div
                className="quota-progress-track"
                role={r.value === null ? undefined : "progressbar"}
                aria-label={
                  r.label + ": saldo " + (old ? "anterior" : "restante")
                }
                aria-valuenow={r.value ?? undefined}
                aria-valuemin={0}
                aria-valuemax={100}
              >
                {r.value !== null &&
                  Number.isFinite(r.value) &&
                  r.value >= 0 &&
                  r.value <= 100 && (
                    <div
                      className={
                        "quota-progress-fill" +
                        (r.value <= 10 ? " critical" : "")
                      }
                      style={{ width: r.value + "%" }}
                    />
                  )}
              </div>
            </div>
          );
        })}
      </div>
      {rows.length === 0 && (
        <p className="source-note">
          {s.note ||
            `Sem dados disponíveis para ${s.accountLabel}. Verifique ou reconecte o perfil.`}
        </p>
      )}
      {hasDetailsBody ? (
        <details className="source-details">
          <summary>{sourceSummary}</summary>
          {rows.length > 0 && (
            <p>
              Percentuais{" "}
              {old
                ? "da última leitura, que pode ter mudado"
                : "restantes, informados pelo provedor"}
              .
              {usesModelSummary
                ? " Resumo: menor saldo informado por família."
                : ""}
            </p>
          )}
          {rows.length > 0 && s.note && <p>{s.note}</p>}
          {detailWarnings.map((w, i) => (
            <p key={i}>{w}</p>
          ))}
          {exactModels.map((m) => (
            <div className="model-detail" key={m.modelId}>
              <span>{m.displayName}</span>
              <span>{percent(m.remainingPercent)}</span>
            </div>
          ))}
        </details>
      ) : (
        <div className="source-origin">{sourceSummary}</div>
      )}
    </section>
  );
};
