import React, { useEffect, useState } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import {
  THEME_OPTIONS,
  normalizeThemeId,
  type PublicSettings,
  type SafeSettingsPatch,
  type ThemeId,
} from "../contracts";

export const SettingsView: React.FC<{
  activeTheme?: ThemeId;
  onThemeChange?: (theme: ThemeId) => void;
  initialSettings?: PublicSettings | null;
}> = ({ activeTheme, onThemeChange, initialSettings = null }) => {
  const [settings, setSettings] = useState<PublicSettings | null>(
    initialSettings,
  );
  const [error, setError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [connections, setConnections] = useState<
    { accountKey: string; accountLabel: string }[]
  >([]);
  const [connecting, setConnecting] = useState(false);
  const [loginMessage, setLoginMessage] = useState<string | null>(null);

  useEffect(() => {
    if (initialSettings) return;
    void invoke<PublicSettings>("get_settings")
      .then((loaded) => {
        setSettings(loaded);
        onThemeChange?.(normalizeThemeId(loaded.theme));
      })
      .catch(() => setError("Não foi possível carregar os ajustes."));
    void invoke<typeof connections>("openai_connections")
      .then(setConnections)
      .catch(() => {});
    const pending = listen<string>("openai-login-state", (e) => {
      setConnecting(false);
      setLoginMessage(e.payload);
      void invoke<typeof connections>("openai_connections").then(
        setConnections,
      );
    });
    return () => {
      void pending.then((f) => f());
    };
  }, []);

  const connect = async (accountKey?: string) => {
    setConnecting(true);
    setLoginMessage(
      "Conclua a conexão no navegador com a mesma conta do OpenCode.",
    );
    try {
      await invoke("connect_openai", { accountKey: accountKey ?? null });
    } catch (e) {
      setConnecting(false);
      setLoginMessage(
        typeof e === "string" ? e : "Não foi possível iniciar a conexão.",
      );
    }
  };

  const update = async (patch: SafeSettingsPatch) => {
    setSaving(true);
    try {
      const updated = await invoke<PublicSettings>("update_settings", { patch });
      setSettings(updated);
      onThemeChange?.(normalizeThemeId(updated.theme));
      setError(null);
    } catch {
      setError("Não foi possível salvar. Tente novamente.");
    } finally {
      setSaving(false);
    }
  };

  const selectedTheme = normalizeThemeId(settings?.theme ?? activeTheme);

  return (
    <div className="settings-view">
      <div className="settings-header">
        <h2>Ajustes</h2>
      </div>

      {error && (
        <p className="error-note" role="alert">
          {error}
        </p>
      )}

      {settings && (
        <>
          <section className="settings-group" aria-label="Aparência">
            <span className="settings-group-title">Aparência</span>
            <div className="theme-grid" role="radiogroup" aria-label="Tema do painel">
              {THEME_OPTIONS.map((option) => {
                const checked = selectedTheme === option.id;
                return (
                  <label
                    key={option.id}
                    className={"theme-option" + (checked ? " selected" : "")}
                  >
                    <input
                      type="radio"
                      name="theme"
                      className="theme-radio"
                      value={option.id}
                      checked={checked}
                      disabled={saving}
                      onChange={() => void update({ theme: option.id })}
                    />
                    <span className="theme-option-header">
                      <span className="theme-option-name">{option.name}</span>
                      <span className="theme-swatches" aria-hidden="true">
                        {option.swatches.map((color, idx) => (
                          <span
                            key={idx}
                            className="theme-swatch"
                            style={{ backgroundColor: color }}
                          />
                        ))}
                      </span>
                    </span>
                    <span className="theme-option-desc">{option.description}</span>
                  </label>
                );
              })}
            </div>
          </section>

          <section className="settings-group" aria-label="Comportamento da janela">
            <span className="settings-group-title">Janela e coleta</span>

            <label className="setting-row">
              <span className="setting-row-text">
                Fixar acima dos outros apps
                <small>Continua aberto ao clicar fora. Esc ainda recolhe.</small>
              </span>
              <input
                type="checkbox"
                disabled={saving}
                checked={settings.pinned}
                onChange={(e) => void update({ pinned: e.target.checked })}
              />
            </label>

            <label className="setting-row">
              <span className="setting-row-text">
                Mostrar na barra de tarefas
                <small>
                  {settings.showInTaskbar
                    ? "Ao recolher, fica minimizado na barra."
                    : "Aparece somente na bandeja de apps ocultos."}
                </small>
              </span>
              <input
                type="checkbox"
                disabled={saving}
                checked={settings.showInTaskbar}
                onChange={(e) =>
                  void update({ showInTaskbar: e.target.checked })
                }
              />
            </label>

            <label className="setting-row">
              <span className="setting-row-text">
                Iniciar com o Windows
                <small>Em segundo plano, apenas na bandeja.</small>
              </span>
              <input
                type="checkbox"
                disabled={saving}
                checked={settings.startWithWindows}
                onChange={(e) =>
                  void update({ startWithWindows: e.target.checked })
                }
              />
            </label>

            <label className="setting-row">
              <span className="setting-row-text">
                Intervalo de atualização do painel
                <small>O painel também é atualizado ao abrir.</small>
              </span>
              <select
                disabled={saving}
                value={settings.pollIntervalMins}
                onChange={(e) =>
                  void update({ pollIntervalMins: Number(e.target.value) })
                }
              >
                <option value={1}>1 min</option>
                <option value={2}>2 min</option>
                <option value={5}>5 min</option>
                <option value={10}>10 min</option>
              </select>
            </label>
          </section>

          <section className="settings-group" aria-label="Conexões OpenAI">
            <span className="settings-group-title">Conexões e fontes</span>

            <p className="source-note">
              OpenAI:{" "}
              {connections.length > 0
                ? `${connections.length} conexão(ões) própria(s), com renovação automática.`
                : "leitura do login local da mesma conta, sem executar o Codex."}{" "}
              Limites específicos do compartilhamento com o OpenCode podem ser
              diferentes.
            </p>

            <div>
              <button
                type="button"
                className="connect-btn"
                onClick={() => void connect()}
                disabled={connecting}
              >
                {connecting ? "Aguardando navegador…" : "Adicionar conta OpenAI"}
              </button>
            </div>

            {connections.length === 0 && (
              <p className="source-note">
                Conecte cada conta uma vez para renovar sua sessão sem depender
                do login salvo de outro app. Google: todas as contas do
                Antigravity são detectadas automaticamente.
              </p>
            )}

            {connections.map((account, i) => (
              <div className="connection-row" key={account.accountKey}>
                <span>
                  {i + 1} · {account.accountLabel}
                </span>
                <button
                  type="button"
                  className="connect-btn secondary"
                  disabled={connecting}
                  onClick={() => void connect(account.accountKey)}
                >
                  Reconectar
                </button>
              </div>
            ))}

            {loginMessage && (
              <p className="source-note" role="status">
                {loginMessage}
              </p>
            )}
          </section>

          <p className="source-note">
            As consultas vão diretamente à Google e à OpenAI. O QuotaDock não
            envia seus dados a um servidor próprio. Arraste o título para mover
            a janela; ao reabrir, ela volta à borda direita da tela.
          </p>
        </>
      )}
    </div>
  );
};
