import { describe, it, expect } from "vitest";
import { renderToStaticMarkup } from "react-dom/server";
import { QuotaCard, formatWindowLabel } from "../components/QuotaCard";
import { Header } from "../components/Header";
import { SettingsView } from "../components/SettingsView";
import type { PublicSettings, QuotaSnapshot } from "../contracts";

const snapshot: QuotaSnapshot = {
  schemaVersion: 1,
  providerId: "google-antigravity",
  origin: "antigravity_plugin_cache",
  accountKey: "test",
  accountLabel: "a***@example.com",
  status: "stale",
  observedAt: "2026-10-01T00:00:00Z",
  attemptedAt: null,
  expiresAt: null,
  windows: [],
  models: [
    {
      modelId: "gemini-flash",
      displayName: "Gemini Flash",
      remainingPercent: 0.4,
      resetAt: null,
      groupLabel: null,
      sourceExact: true,
    },
  ],
  warnings: [],
};

describe("QuotaCard truthful presentation", () => {
  it("identifies old values as a previous reading, not current remaining quota", () => {
    const html = renderToStaticMarkup(<QuotaCard snapshot={snapshot} />);
    expect(html).toContain("Leitura anterior");
    expect(html).toContain("0,4%");
    expect(html).not.toContain("0% restante");
  });

  it("does not invent an HTTP 401 for a generic authorization error", () => {
    const html = renderToStaticMarkup(
      <QuotaCard
        snapshot={{ ...snapshot, status: "unauthorized_scope", models: [] }}
      />,
    );
    expect(html).not.toContain("401");
    expect(html).toContain("Autenticação");
  });

  it("does not render a filled bar for missing values", () => {
    const html = renderToStaticMarkup(
      <QuotaCard
        snapshot={{
          ...snapshot,
          status: "ok",
          models: [{ ...snapshot.models[0], remainingPercent: null }],
        }}
      />,
    );
    expect(html).not.toContain("quota-progress-fill");
    expect(html).toContain("Sem leitura");
  });

  it("renders all 4 Antigravity CLI windows in a 2-column grid with readable labels and details", () => {
    const cliSnapshot: QuotaSnapshot = {
      schemaVersion: 1,
      providerId: "google-antigravity",
      origin: "antigravity_cli_snapshot",
      accountKey: "antigravity_atg_3",
      accountLabel: "ATG 3",
      status: "ok",
      observedAt: "2099-11-30T12:30:00Z",
      attemptedAt: "2099-11-30T12:31:00Z",
      expiresAt: "2099-11-30T12:42:00Z",
      windows: [
        {
          id: "0:Gemini:5h",
          label: "Gemini Models · 5h",
          usedPercent: 19,
          remainingPercent: 81,
          windowSeconds: 18000,
          resetAt: "2099-11-30T13:00:00Z",
          allowed: true,
          scope: "Gemini",
        },
        {
          id: "1:Gemini:7d",
          label: "Gemini · 7d",
          usedPercent: 80,
          remainingPercent: 20,
          windowSeconds: 604800,
          resetAt: "2099-12-05T12:00:00Z",
          allowed: true,
          scope: "Gemini",
        },
        {
          id: "2:Claude/GPT:5h",
          label: "Claude and GPT models · 5h",
          usedPercent: 100,
          remainingPercent: 0,
          windowSeconds: 18000,
          resetAt: "2099-11-30T14:00:00Z",
          allowed: false,
          scope: "Claude/GPT",
        },
        {
          id: "3:Claude/GPT:weekly",
          label: "Claude/GPT · weekly",
          usedPercent: 38,
          remainingPercent: 62,
          windowSeconds: 604800,
          resetAt: "2099-12-06T00:00:00Z",
          allowed: true,
          scope: "Claude/GPT",
        },
      ],
      models: [],
      warnings: [],
    };

    const html = renderToStaticMarkup(
      <QuotaCard snapshot={cliSnapshot} compactProvider />,
    );
    expect(html).toContain("ATG 3");
    expect(html).toContain("Antigravity ATG 3");
    expect(html).not.toContain("Atualizada");
    expect(html).not.toContain("Ao vivo");
    expect(html).toContain('class="quota-grid"');
    expect(html).toContain("Gemini · 5 h");
    expect(html).toContain("Gemini · Semana");
    expect(html).toContain("Claude/GPT · 5 h");
    expect(html).toContain("Claude/GPT · Semana");
    expect(html).toContain("81%");
    expect(html).toContain("20%");
    expect(html).toContain("0%");
    expect(html).toContain("62%");
    expect(html).toContain("quota-value low");
    expect(html).toContain("quota-value critical");
    expect(html).toContain("<details");
    expect(html).toContain("Renovações");
    expect(html).toContain('class="reset-time"');
    expect(html).toContain("Renova ");
    expect(html).not.toContain("Resumo: menor saldo informado por família.");
  });

  it("formats dynamic and OpenAI windows cleanly", () => {
    expect(
      formatWindowLabel({
        id: "codex/primary",
        label: "Janela de 5h",
        usedPercent: 10,
        remainingPercent: 90,
        windowSeconds: 18000,
        resetAt: null,
        allowed: true,
        scope: "codex",
      }),
    ).toBe("5 h");

    expect(
      formatWindowLabel({
        id: "custom:1",
        label: "Custom Family · 24h",
        usedPercent: 0,
        remainingPercent: 100,
        windowSeconds: 86400,
        resetAt: null,
        allowed: true,
        scope: "Custom Family",
      }),
    ).toBe("Custom Family · 24h");
  });

  it("marks expired windows and collector failures as previous readings without repeating messages", () => {
    const expiredHtml = renderToStaticMarkup(
      <QuotaCard
        snapshot={{
          ...snapshot,
          origin: "antigravity_cli_snapshot",
          accountLabel: "ATG 1",
          status: "ok",
          expiresAt: "2020-01-01T00:12:00Z",
          models: [],
          windows: [
            {
              id: "0:Gemini:5h",
              label: "Gemini · 5h",
              usedPercent: 100,
              remainingPercent: 0,
              windowSeconds: 18000,
              resetAt: "2020-01-01T00:05:00Z",
              allowed: false,
              scope: "Gemini",
            },
          ],
        }}
      />,
    );
    expect(expiredHtml).toContain("Leitura anterior");
    expect(expiredHtml).toContain("· expirada");
    expect(expiredHtml).toContain("0%");
    expect(expiredHtml).not.toContain("100%");

    const authPreservedHtml = renderToStaticMarkup(
      <QuotaCard
        snapshot={{
          ...snapshot,
          origin: "antigravity_cli_snapshot",
          accountLabel: "ATG 2",
          status: "unauthorized_scope",
          rawErrorCode: "auth_required",
          note: "Reconexão necessária neste perfil; exibindo última leitura.",
          models: [],
          windows: [
            {
              id: "0:Claude/GPT:5h",
              label: "Claude/GPT · 5h",
              usedPercent: 50,
              remainingPercent: 50,
              windowSeconds: 18000,
              resetAt: "2099-11-30T15:00:00Z",
              allowed: true,
              scope: "Claude/GPT",
            },
          ],
        }}
      />,
    );
    expect(authPreservedHtml).toContain("Autenticação · Leitura anterior");
    expect(authPreservedHtml).toContain("saldo anterior");

    const message = "Reconexão necessária para ATG 4 no Antigravity.";
    const emptyAuthHtml = renderToStaticMarkup(
      <QuotaCard
        snapshot={{
          ...snapshot,
          origin: "antigravity_cli_snapshot",
          accountLabel: "ATG 4",
          status: "unauthorized_scope",
          rawErrorCode: "auth_required",
          note: message,
          warnings: [message],
          models: [],
          windows: [],
        }}
      />,
    );
    expect(emptyAuthHtml).toContain("Autenticação");
    expect(emptyAuthHtml.split(message).length - 1).toBe(1);
  });

  it("renders Header without OpenCode subtitle", () => {
    const html = renderToStaticMarkup(
      <Header
        refreshing={false}
        onRefresh={() => {}}
        settingsOpen={false}
        onSettings={() => {}}
        onDragStart={() => {}}
      />,
    );
    expect(html).toContain("QuotaDock");
    expect(html).not.toContain("OpenCode");
  });

  it("renders Aparência in SettingsView with 4 radio theme options and falls back unknown legacy themes to Carbono Azul", () => {
    const mockSettings: PublicSettings = {
      startWithWindows: true,
      theme: "legacy-unknown-theme",
      googleLiveOptIn: true,
      pollIntervalMins: 1,
      notificationsEnabled: false,
      notifyThreshold25: false,
      notifyThreshold10: false,
      notifyThreshold0: false,
      pinned: false,
      showInTaskbar: false,
    };
    const html = renderToStaticMarkup(
      <SettingsView initialSettings={mockSettings} />,
    );
    expect(html).toContain("Aparência");
    expect(html).toContain("Carbono Azul");
    expect(html).toContain("Íris");
    expect(html).toContain("Brasa");
    expect(html).toContain("Porcelana");
    expect(html).toContain('type="radio"');
    expect(html).toContain('checked="" value="carbon-dark"');
    expect(html).toContain('value="iris"');
    expect(html).toContain('value="ember"');
    expect(html).toContain('value="light"');
  });
});
