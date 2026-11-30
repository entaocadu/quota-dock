import React, { useState, useEffect, useCallback, useRef, useMemo } from "react";
import { invoke } from "@tauri-apps/api/core";
import { listen } from "@tauri-apps/api/event";
import { Header } from "../components/Header";
import { QuotaCard, isSnapshotStale } from "../components/QuotaCard";
import { SettingsView } from "../components/SettingsView";
import { FlyoutMotion } from "./flyoutMotion";
import type { QuotaSnapshot } from "../contracts";

// Chrome height: 40px header + 26px footer + 2px top/bottom window border.
const FLYOUT_CHROME_HEIGHT = 68;

interface SnapshotGroup {
  key: string;
  title: string;
  items: QuotaSnapshot[];
}

function groupSnapshots(snapshots: QuotaSnapshot[]): SnapshotGroup[] {
  const atg: QuotaSnapshot[] = [];
  const googleLegacy: QuotaSnapshot[] = [];
  const openai: QuotaSnapshot[] = [];
  const other: QuotaSnapshot[] = [];

  for (const s of snapshots) {
    if (s.origin === "antigravity_cli_snapshot") {
      atg.push(s);
    } else if (s.providerId === "google-antigravity") {
      googleLegacy.push(s);
    } else if (s.providerId === "openai-codex") {
      openai.push(s);
    } else {
      other.push(s);
    }
  }

  atg.sort((a, b) =>
    a.accountLabel.localeCompare(b.accountLabel, "pt-BR", { numeric: true }),
  );

  const groups: SnapshotGroup[] = [];
  if (atg.length > 0) groups.push({ key: "atg", title: "Antigravity", items: atg });
  if (googleLegacy.length > 0)
    groups.push({ key: "google", title: "Google", items: googleLegacy });
  if (openai.length > 0)
    groups.push({ key: "openai", title: "OpenAI", items: openai });
  if (other.length > 0)
    groups.push({ key: "other", title: "Outras contas", items: other });
  return groups;
}

function formatCollectionTime(snapshots: QuotaSnapshot[], fallback: string | null): string | null {
  let latestMs = -Infinity;
  for (const s of snapshots) {
    const raw = s.observedAt || s.attemptedAt;
    if (!raw) continue;
    const ms = new Date(raw).getTime();
    if (Number.isFinite(ms) && ms > latestMs) {
      latestMs = ms;
    }
  }
  if (latestMs > -Infinity) {
    return new Date(latestMs).toLocaleTimeString("pt-BR", {
      hour: "2-digit",
      minute: "2-digit",
    });
  }
  return fallback;
}

export const App: React.FC = () => {
  const [settingsOpen, setSettingsOpen] = useState(false);
  const [snapshots, setSnapshots] = useState<QuotaSnapshot[]>([]);
  const [refreshing, setRefreshing] = useState(false);
  const [error, setError] = useState<string | null>(null);
  const [lastAttempt, setLastAttempt] = useState<string | null>(null);
  const loading = useRef(false);
  const panel = useRef<HTMLDivElement>(null);
  const motion = useRef<FlyoutMotion | null>(null);
  const [, setWindowPreferences] = useState({
    pinned: false,
    showInTaskbar: false,
  });
  const content = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const element = content.current;
    if (!element) return;
    let frame = 0;
    const observer = new ResizeObserver(() => {
      cancelAnimationFrame(frame);
      frame = requestAnimationFrame(() => {
        void invoke("resize_flyout", {
          height: Math.ceil(element.getBoundingClientRect().height + FLYOUT_CHROME_HEIGHT),
        }).catch(() => {});
      });
    });
    observer.observe(element);
    return () => {
      observer.disconnect();
      cancelAnimationFrame(frame);
    };
  }, []);

  useEffect(() => {
    if (!panel.current) return;
    const controller = new FlyoutMotion(
      panel.current,
      (command, args) => invoke<boolean>(command, args),
      () => window.matchMedia("(prefers-reduced-motion: reduce)").matches,
    );
    motion.current = controller;
    let disposed = false;
    const registrations = [
      listen<number>("flyout-opening", (e) => {
        setSettingsOpen(false);
        void controller.open(e.payload).catch(() => {});
      }),
      listen<number>("flyout-closing", (e) => {
        void controller.close(e.payload).catch(() => {});
      }),
      listen<{ pinned: boolean; showInTaskbar: boolean }>(
        "window-preferences",
        (e) => setWindowPreferences(e.payload),
      ),
    ];
    void Promise.all(registrations)
      .then(async () => {
        const state = await invoke<{
          openingToken: number | null;
          pinned: boolean;
          showInTaskbar: boolean;
        }>("get_window_state");
        if (disposed) return;
        setWindowPreferences({
          pinned: state.pinned,
          showInTaskbar: state.showInTaskbar,
        });
        if (state.openingToken !== null)
          void controller.open(state.openingToken).catch(() => {});
      })
      .catch(() => {});
    return () => {
      disposed = true;
      controller.cancel();
      motion.current = null;
      registrations.forEach((p) => void p.then((unlisten) => unlisten()));
    };
  }, []);

  const loadOverview = useCallback(async (force = false) => {
    if (loading.current) return;
    loading.current = true;
    setRefreshing(true);
    try {
      setSnapshots(
        await invoke<QuotaSnapshot[]>(
          force ? "request_refresh" : "get_overview",
        ),
      );
      setError(null);
    } catch {
      setError("Falha ao atualizar. A leitura anterior pode ter mudado.");
      setSnapshots((prev) => prev.map((s) => ({ ...s, status: "stale" })));
    } finally {
      setLastAttempt(
        new Date().toLocaleTimeString("pt-BR", {
          hour: "2-digit",
          minute: "2-digit",
        }),
      );
      setRefreshing(false);
      loading.current = false;
    }
  }, []);

  useEffect(() => {
    void loadOverview();
    const escape = (e: KeyboardEvent) => {
      if (e.key === "Escape") void invoke("hide_window");
    };
    window.addEventListener("keydown", escape);
    const listeners = [
      listen<QuotaSnapshot[]>("quotas-updated", (e) => {
        setSnapshots(e.payload);
        setLastAttempt(
          new Date().toLocaleTimeString("pt-BR", {
            hour: "2-digit",
            minute: "2-digit",
          }),
        );
      }),
      listen("trigger-refresh", () => void loadOverview(true)),
      listen("flyout-opening", () => {
        setSettingsOpen(false);
        void loadOverview();
      }),
    ];
    return () => {
      window.removeEventListener("keydown", escape);
      listeners.forEach((p) => {
        void p.then((f) => f());
      });
    };
  }, [loadOverview]);

  const groups = useMemo(() => groupSnapshots(snapshots), [snapshots]);
  const collectionTime = useMemo(
    () => formatCollectionTime(snapshots, lastAttempt),
    [snapshots, lastAttempt],
  );
  const attentionCount = useMemo(
    () =>
      snapshots.filter(
        (s) => isSnapshotStale(s) || (s.status !== "ok" && s.status !== "partial"),
      ).length,
    [snapshots],
  );

  const footerState = error
    ? { label: "Falha na coleta", tone: "attention" }
    : refreshing
      ? { label: "Sincronizando", tone: "busy" }
      : attentionCount > 0
        ? {
            label: `${attentionCount} ${attentionCount === 1 ? "atenção" : "atenções"}`,
            tone: "attention",
          }
        : snapshots.length > 0
          ? {
              label: `${snapshots.length} ${snapshots.length === 1 ? "conta" : "contas"}`,
              tone: "ok",
            }
          : { label: "Sem contas", tone: "busy" };

  return (
    <div ref={panel} className="window-container" data-motion="hidden">
      <Header
        refreshing={refreshing}
        onRefresh={() => void loadOverview(true)}
        settingsOpen={settingsOpen}
        onSettings={() => setSettingsOpen((v) => !v)}
        onDragStart={() => motion.current?.cancel()}
      />
      <main className="content-body" aria-busy={refreshing}>
        <div ref={content} className="content-inner">
          {settingsOpen ? (
            <SettingsView />
          ) : (
            <>
              {error && (
                <p role="alert" className="error-note">
                  {error}
                </p>
              )}
              {snapshots.length === 0 && (
                <div className="empty-state">
                  {refreshing
                    ? "Consultando suas contas…"
                    : "Nenhuma leitura recebida."}
                </div>
              )}
              {groups.map((group) => (
                <section
                  key={group.key}
                  className="provider-group"
                  aria-label={group.title}
                >
                  <div className="group-heading">
                    <span>{group.title}</span>
                    <span className="group-count">{group.items.length}</span>
                  </div>
                  {group.items.map((s) => (
                    <QuotaCard
                      key={s.providerId + "-" + s.accountKey}
                      snapshot={s}
                      compactProvider={group.key === "atg"}
                    />
                  ))}
                </section>
              ))}
            </>
          )}
        </div>
      </main>
      <footer className="footer-bar">
        <span>
          {refreshing
            ? "Coletando…"
            : collectionTime
              ? `Coleta ${collectionTime}`
              : "Aguardando coleta"}
        </span>
        <span className="footer-state">
          <span className={`footer-dot ${footerState.tone}`} aria-hidden="true" />
          {footerState.label}
        </span>
      </footer>
    </div>
  );
};
