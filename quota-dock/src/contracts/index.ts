export type ProviderId =
  "openai-codex" | "google-antigravity" | "opencode-local";

export type OriginKind =
  | "opencode_openai_usage"
  | "codex_local_usage"
  | "openai_quota_login"
  | "codex_app_server"
  | "codex_web_manual"
  | "openai_undocumented_opt_in"
  | "antigravity_plugin_cache"
  | "antigravity_private_opt_in"
  | "antigravity_cli_snapshot"
  | "opencode_stats";

export type Availability =
  | "ok"
  | "partial"
  | "stale"
  | "disabled"
  | "not_configured"
  | "not_installed"
  | "unauthorized_scope"
  | "forbidden"
  | "rate_limited"
  | "offline"
  | "network_error"
  | "source_changed"
  | "no_data"
  | "unknown_error";

export interface QuotaSnapshot {
  schemaVersion: number;
  providerId: ProviderId;
  origin: OriginKind;
  accountKey: string;
  accountLabel: string;
  status: Availability;
  observedAt: string | null;
  attemptedAt: string | null;
  expiresAt: string | null;
  sourceVersion?: string | null;
  note?: string | null;
  windows: QuotaWindow[];
  models: ModelQuota[];
  warnings: string[];
  rawErrorCode?: string | null;
}

export interface QuotaWindow {
  id: string;
  label: string;
  usedPercent: number | null;
  remainingPercent: number | null;
  windowSeconds: number | null;
  resetAt: string | null;
  allowed: boolean | null;
  scope: string | null;
}

export interface ModelQuota {
  modelId: string;
  displayName: string;
  remainingPercent: number | null;
  resetAt: string | null;
  groupLabel: string | null;
  sourceExact: boolean;
}

export interface LocalTokens {
  schemaVersion: number;
  origin: string;
  rangeStart: string;
  rangeEnd: string;
  input: number | null;
  output: number | null;
  reasoning: number | null;
  cacheRead: number | null;
  cacheWrite: number | null;
  total: number | null;
  models: Array<{ modelId: string; tokens: number | null }>;
  completeness: string;
}

export interface ProviderDiag {
  providerId: ProviderId;
  status: Availability;
  origin: OriginKind;
  lastSuccess: string | null;
  lastAttempt: string | null;
  errorCode: string | null;
}

export interface SanitizedDiagnostics {
  timestamp: string;
  appVersion: string;
  os: string;
  providers: ProviderDiag[];
  opencodeDbDetected: boolean;
  antigravityAccountsDetected: boolean;
  codexCliDetected: boolean;
}

export type ThemeId = "carbon-dark" | "iris" | "ember" | "light";

export const DEFAULT_THEME_ID: ThemeId = "carbon-dark";

export interface ThemeOption {
  id: ThemeId;
  name: string;
  description: string;
  swatches: readonly [string, string, string];
}

export const THEME_OPTIONS: readonly ThemeOption[] = [
  {
    id: "carbon-dark",
    name: "Carbono Azul",
    description: "Grafite neutro e azul clássico",
    swatches: ["#111317", "#0a84ff", "#68b1ff"],
  },
  {
    id: "iris",
    name: "Íris",
    description: "Violeta profundo e lavanda",
    swatches: ["#13101e", "#8b6eff", "#c7b6ff"],
  },
  {
    id: "ember",
    name: "Brasa",
    description: "Carvão quente e cobre",
    swatches: ["#161210", "#d97343", "#f0aa84"],
  },
  {
    id: "light",
    name: "Porcelana",
    description: "Marfim claro e framboesa",
    swatches: ["#f8f4ee", "#b83363", "#9b2350"],
  },
] as const;

export function normalizeThemeId(value: string | null | undefined): ThemeId {
  if (
    value === "carbon-dark" ||
    value === "iris" ||
    value === "ember" ||
    value === "light"
  ) {
    return value;
  }
  return DEFAULT_THEME_ID;
}

export interface PublicSettings {
  startWithWindows: boolean;
  theme: string;
  googleLiveOptIn: boolean;
  pollIntervalMins: number;
  notificationsEnabled: boolean;
  notifyThreshold25: boolean;
  notifyThreshold10: boolean;
  notifyThreshold0: boolean;
  pinned: boolean;
  showInTaskbar: boolean;
}

export interface SafeSettingsPatch {
  startWithWindows?: boolean;
  theme?: ThemeId | string;
  googleLiveOptIn?: boolean;
  pollIntervalMins?: number;
  notificationsEnabled?: boolean;
  notifyThreshold25?: boolean;
  notifyThreshold10?: boolean;
  notifyThreshold0?: boolean;
  pinned?: boolean;
  showInTaskbar?: boolean;
}
