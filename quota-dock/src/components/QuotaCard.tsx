import React from "react";
import { ChevronDown } from "lucide-react";
import type { QuotaSnapshot, Availability, QuotaWindow } from "../contracts";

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

interface DisplayRow {
  id: string;
  label: string;
  value: number | null;
  reset: string | null;
}

const isValidPercent = (n: number | null): n is number =>
  n !== null && Number.isFinite(n) && n >= 0 && n <= 100;

const formatPercent = (n: number | null): string =>
  isValidPercent(n)
    ? n.toLocaleString("pt-BR", { maximumFractionDigits: 1 }) + "%"
    : "Sem leitura";

const formatReset = (iso: string | null, nowMs = Date.now()): string | null => {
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

const normalizeFamily = (raw: string): string => {
  const trimmed = raw.trim();
  if (/^claude\s*\/\s*gpt$/i.test(trimmed)) return "Claude e GPT";
  return trimmed;
};

const normalizePeriod = (raw: string, windowSeconds: number | null): string => {
  const trimmed = raw.trim().toLowerCase();
  if (trimmed === "5h" || trimmed === "5 h" || trimmed === "janela de 5h") {
    return "5 h";
  }
  if (
    trimmed === "7d" ||
    trimmed === "weekly" ||
    trimmed === "semana" ||
    trimmed === "janela de 7d"
  ) {
    return "Semana";
  }
  if (windowSeconds === 18000) return "5 h";
  if (windowSeconds === 604800) return "Semana";
  return raw.trim();
};

export const formatWindowLabel = (w: QuotaWindow): string => {
  const parts = w.label.split("·").map((p) => p.trim());
  if (parts.length === 2) {
    const family = normalizeFamily(parts[0]);
    const period = normalizePeriod(parts[1], w.windowSeconds);
    return `${family} · ${period}`;
  }
  if (w.scope && w.scope !== "codex") {
    const family = normalizeFamily(w.scope);
    const period = normalizePeriod(w.label, w.windowSeconds);
    return period && period !== family ? `${family} · ${period}` : family;
  }
  return normalizePeriod(w.label, w.windowSeconds);
};

const buildRows = (s: QuotaSnapshot): { rows: DisplayRow[]; usesModelSummary: boolean } => {
  const google = s.providerId === "google-antigravity";
  const usesWindows = s.windows.length > 0;
  const usesModelSummary = google && !usesWindows && s.models.length > 0;

  if (usesWindows) {
    return {
      usesModelSummary: false,
      rows: s.windows.map((w) => ({
        id: w.id,
        label: formatWindowLabel(w),
        value: w.remainingPercent,
        reset: w.resetAt,
      })),
    };
  }

  if (usesModelSummary) {
    const groups = new Map<string, typeof s.models>();
    for (const m of s.models) {
      const key = m.groupLabel || m.displayName;
      groups.set(key, [...(groups.get(key) || []), m]);
    }
    return {
      usesModelSummary: true,
      rows: [...groups].map(([label, models]) => {
        const m = models
          .filter((x) => isValidPercent(x.remainingPercent))
          .sort((a, b) => a.remainingPercent! - b.remainingPercent!)[0];
        return {
          id: label,
          label,
          value: m?.remainingPercent ?? null,
          reset: m?.resetAt ?? null,
        };
      }),
    };
  }

  return { rows: [], usesModelSummary: false };
};

export const isSnapshotStale = (s: QuotaSnapshot, nowMs = Date.now()): boolean => {
  const { rows } = buildRows(s);
  const hasSavedReading = rows.some((r) => isValidPercent(r.value));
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

  return (
    s.status === "stale" ||
    hasFailureWithSavedRows ||
    hasExpiredReset ||
    (!!s.expiresAt && new Date(s.expiresAt).getTime() <= nowMs)
  );
};

const severityClass = (value: number | null, old: boolean): string => {
  if (!isValidPercent(value)) return "missing";
  if (old) return "stale";
  if (value <= 10) return "critical";
  if (value <= 25) return "low";
  return "";
};

export const QuotaCard: React.FC<{
  snapshot: QuotaSnapshot;
  compactProvider?: boolean;
}> = ({ snapshot: s, compactProvider = false }) => {
  const nowMs = Date.now();
  const google = s.providerId === "google-antigravity";
  const antigravityCli = s.origin === "antigravity_cli_snapshot";
  const providerLabel = antigravityCli
    ? "Antigravity"
    : google
      ? "Google"
      : "OpenAI";

  const { rows, usesModelSummary } = buildRows(s);
  const old = isSnapshotStale(s, nowMs);

  const showAttentionBadge = old || s.status !== "ok";
  const badgeLabel = old
    ? s.status === "unauthorized_scope"
      ? "Autenticação · Leitura anterior"
      : s.rawErrorCode === "unavailable"
        ? "Leitura anterior · falha"
        : "Leitura anterior"
    : labels[s.status];

  const badgeTone =
    s.status === "rate_limited" ||
    s.status === "forbidden" ||
    s.status === "unknown_error"
      ? " critical"
      : " attention";

  const source = antigravityCli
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

  const resetEntries = rows
    .map((r) => ({ id: r.id, label: r.label, text: formatReset(r.reset, nowMs) }))
    .filter((r): r is { id: string; label: string; text: string } => r.text !== null);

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
          <span className="account-name">{s.accountLabel}</span>
          {!compactProvider && (
            <span className="account-provider-tag">{providerLabel}</span>
          )}
        </span>
        {showAttentionBadge && (
          <span className={"badge" + badgeTone}>{badgeLabel}</span>
        )}
      </div>

      {rows.length > 0 && (
        <div className={"quota-grid" + (rows.length === 1 ? " single" : "")}>
          {rows.map((r) => {
            const tone = severityClass(r.value, old);
            return (
              <div className="quota-item" key={r.id}>
                <div className="quota-item-header">
                  <span className="quota-label" title={r.label}>
                    {r.label}
                  </span>
                  <span className={"quota-value" + (tone ? " " + tone : "")}>
                    {formatPercent(r.value)}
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
                  {isValidPercent(r.value) && (
                    <div
                      className={
                        "quota-progress-fill" + (tone ? " " + tone : "")
                      }
                      style={{ width: r.value + "%" }}
                    />
                  )}
                </div>
              </div>
            );
          })}
        </div>
      )}

      {rows.length === 0 && (
        <p className="source-note">
          {s.note ||
            `Sem dados disponíveis para ${s.accountLabel}. Verifique ou reconecte o perfil.`}
        </p>
      )}

      {hasDetailsBody ? (
        <details className="source-details">
          <summary>
            <span>{sourceSummary}</span>
            <ChevronDown
              size={12}
              className="details-summary-chevron"
              aria-hidden="true"
            />
          </summary>
          <div className="details-body">
            {resetEntries.length > 0 && (
              <div className="reset-list">
                {resetEntries.map((entry) => (
                  <div className="reset-row" key={entry.id}>
                    <span className="reset-row-label">{entry.label}</span>
                    <span className="reset-time">{entry.text}</span>
                  </div>
                ))}
              </div>
            )}
            {rows.length > 0 && (
              <p className="details-note">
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
            {rows.length > 0 && s.note && <p className="details-note">{s.note}</p>}
            {detailWarnings.map((w, i) => (
              <p className="details-note" key={i}>
                {w}
              </p>
            ))}
            {exactModels.map((m) => (
              <div className="model-detail" key={m.modelId}>
                <span>{m.displayName}</span>
                <span>{formatPercent(m.remainingPercent)}</span>
              </div>
            ))}
          </div>
        </details>
      ) : (
        <div className="source-origin">{sourceSummary}</div>
      )}
    </section>
  );
};
