import React from "react";
import { RefreshCw, Settings2, X, ArrowLeft } from "lucide-react";
import { invoke } from "@tauri-apps/api/core";

export const Header: React.FC<{
  refreshing: boolean;
  onRefresh: () => void;
  settingsOpen: boolean;
  onSettings: () => void;
  onDragStart: () => void;
}> = ({ refreshing, onRefresh, settingsOpen, onSettings, onDragStart }) => (
  <header className="header">
    <div
      className="header-title-group"
      onMouseDown={(e) => {
        if (e.button === 0) {
          e.preventDefault();
          onDragStart();
          void invoke("start_dragging");
        }
      }}
    >
      <span className="logo-mark" aria-hidden="true" />
      <h1>QuotaDock</h1>
    </div>
    <div className="header-actions">
      <button
        type="button"
        className="icon-btn"
        disabled={refreshing}
        onClick={onRefresh}
        title="Atualizar quotas"
        aria-label="Atualizar quotas"
      >
        <RefreshCw size={13} className={refreshing ? "spinning" : ""} />
      </button>
      <button
        type="button"
        className="icon-btn"
        onClick={onSettings}
        aria-label={settingsOpen ? "Voltar às quotas" : "Ajustes"}
        title={settingsOpen ? "Voltar às quotas" : "Ajustes"}
      >
        {settingsOpen ? <ArrowLeft size={13} /> : <Settings2 size={13} />}
      </button>
      <button
        type="button"
        className="icon-btn"
        onClick={() => void invoke("hide_window")}
        aria-label="Recolher na bandeja"
        title="Recolher"
      >
        <X size={13} />
      </button>
    </div>
  </header>
);
