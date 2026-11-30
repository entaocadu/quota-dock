# QuotaDock para OpenCode

**As quotas das contas que você usa no OpenCode, em um painel discreto na bandeja do Windows.**

[![Release](https://img.shields.io/github/v/release/entaocadu/quota-dock?color=34383d)](https://github.com/entaocadu/quota-dock/releases/latest)
[![CI](https://github.com/entaocadu/quota-dock/actions/workflows/ci.yml/badge.svg)](https://github.com/entaocadu/quota-dock/actions/workflows/ci.yml)
[![Licença MIT](https://img.shields.io/badge/licen%C3%A7a-MIT-34383d)](LICENSE)
![Windows x64](https://img.shields.io/badge/Windows-10%20%2F%2011%20x64-34383d)

[**Baixar a versão atual**](https://github.com/entaocadu/quota-dock/releases/latest) · [Primeiros passos](docs/INSTALLATION.md) · [Documentação](docs/README.md) · [Reportar problema](https://github.com/entaocadu/quota-dock/issues/new/choose)

![QuotaDock aberto ao lado do OpenCode, mostrando duas contas Google e uma OpenAI](docs/assets/quotadock-opencode.png)

O QuotaDock é um aplicativo complementar e independente para quem usa o [OpenCode](https://opencode.ai/). Ele reúne as leituras de quota das contas Google/Antigravity e OpenAI usadas no seu fluxo de programação, sem precisar abrir uma página para consultar cada conta.

O OpenCode continua sendo o agente de programação. O QuotaDock cuida do acompanhamento das quotas: consulta os provedores, identifica as contas e apresenta percentuais restantes, horários de renovação e a origem de cada leitura.

## O que ele faz

- **Google/Antigravity:** detecta as contas do plugin do OpenCode e consulta o saldo por modelo. O resumo agrupa Claude, Gemini Flash e Gemini Pro. Suporta integração opcional com o coletor Antigravity CLI / T3.
- **OpenAI:** mostra as janelas de limite Codex da conta, usando um login compatível salvo ou uma conexão própria pelo navegador. Não precisa executar nem manter o Codex aberto.
- **Múltiplas contas e concorrência:** adapta a altura ao conteúdo; listas grandes usam rolagem. As consultas usam concorrência limitada entre contas, preservando a ordem estável dos cartões.
- **Atualização manual sob demanda:** mostra a última leitura salva ao abrir. O botão **Atualizar quotas** consulta as contas sob demanda, sem timers periódicos em segundo plano.
- **Quatro temas de aparência:** escolha entre Carbono Azul (grafite e azul), Íris (violeta e lavanda), Brasa (carvão e cobre) e Porcelana (marfim e framboesa).
- **Painel discreto:** entrada suave pela direita, arrasto pelo título, suporte à redução de movimento e recolhimento para a bandeja ou barra de tarefas.
- **Fixação:** pode permanecer acima de outros aplicativos e continuar aberto quando você clicar fora.
- **Dados locais protegidos:** credenciais ficam no backend; sessões próprias OpenAI usam Windows DPAPI. Não há servidor de telemetria do QuotaDock.

> **O que a quota OpenAI significa:** a fonte retorna os limites Codex da conta. Ela não informa um teto separado do novo compartilhamento de assinatura com o OpenCode. O painel identifica essa origem; não apresenta esse teto separado como se tivesse sido medido. [Entenda as fontes](docs/PROVIDERS.md).

## Comece por aqui

1. Configure no OpenCode as contas que deseja acompanhar. Para Google, use o [plugin Antigravity compatível](https://github.com/pieliesdie/opencode-antigravity-auth). Se usar Antigravity CLI no T3 Code, siga o [guia do coletor](docs/CONFIGURATION.md#integração-opcional-antigravity-cli--t3).
2. Baixe `QuotaDock-0.4.0-Setup.exe` na [release atual](https://github.com/entaocadu/quota-dock/releases/latest). O aplicativo requer Windows 10/11 x64 e Microsoft WebView2.
3. Abra o QuotaDock pelo ícone da bandeja de apps do Windows. Ele inicia recolhido.
4. Para uma sessão OpenAI com renovação independente, acesse **Ajustes → Adicionar conta OpenAI** e conecte a mesma conta usada no OpenCode. Repita para outras contas.

Também há um pacote portátil. Mantenha `WebView2Loader.dll` ao lado de `QuotaDock.exe`. Consulte [instalação, atualização e verificação SHA-256](docs/INSTALLATION.md).

## Como usar

| Ação | Resultado |
|---|---|
| Clique no ícone da bandeja | Abre ou recolhe o painel |
| Arraste o título | Move a janela; a próxima abertura retorna à borda direita |
| Clique fora | Recolhe, quando a fixação está desativada |
| Esc ou botão X | Recolhe mesmo com a janela fixada |
| Botão Atualizar | Força uma nova consulta |
| Clique na fonte abaixo da conta | Abre detalhes, modelos e horários informados |
| Menu da bandeja → Sair | Encerra o aplicativo |

Em **Ajustes**, escolha o tema de aparência, iniciar com o Windows, fixar acima de outros apps e mostrar na barra de tarefas. [Guia de configuração](docs/CONFIGURATION.md).

<details>
<summary>Ver o painel na área de trabalho do Windows</summary>

![QuotaDock na borda direita da área de trabalho](docs/assets/quotadock-desktop.png)

</details>

As imagens foram feitas a partir dos prints fornecidos pelo autor, com edição visual para remover identificações de contas e projetos. Os saldos ilustram aquele momento; não são limites fixos nem uma promessa de quota. [Sobre as imagens](docs/assets/README.md).

## Documentação

| Para quem usa | Para quem desenvolve |
|---|---|
| [Instalação e atualização](docs/INSTALLATION.md) | [Compilar e testar no Windows](docs/DEVELOPMENT.md) |
| [Contas e configurações](docs/CONFIGURATION.md) | [Arquitetura e fluxo de dados](docs/ARCHITECTURE.md) |
| [Fontes e interpretação das quotas](docs/PROVIDERS.md) | [Testes e validação](docs/VALIDATION.md) |
| [Solução de problemas e FAQ](docs/TROUBLESHOOTING.md) | [Preparar uma release](docs/RELEASING.md) |
| [Privacidade e armazenamento](docs/PRIVACY.md) | [Como contribuir](CONTRIBUTING.md) |

Veja também o [histórico de mudanças](CHANGELOG.md), a [política de segurança](SECURITY.md) e os [avisos de terceiros](LICENSE_NOTICES.md).

## Estrutura do repositório

```text
quota-dock/
├── README.md              # Apresentação e primeiros passos
├── docs/                  # Guias e imagens sanitizadas
├── .github/               # CI, formulários de issues e modelo de PR
├── CONTRIBUTING.md        # Fluxo de contribuição
├── SECURITY.md            # Reportar vulnerabilidades
├── CHANGELOG.md           # Histórico das versões
├── LICENSE                # MIT
└── quota-dock/            # Aplicativo Tauri + React + Rust
    ├── src/               # Interface e testes Vitest
    ├── src-tauri/         # Backend, integrações e testes Rust
    ├── tests/fixtures/    # Exemplos fictícios para testes
    └── scripts/           # Ferramentas de verificação do aplicativo
```

## Desenvolvimento rápido

Use **Node.js 24**, Rust e uma toolchain Windows compatível. Os pré-requisitos completos e os comandos de desenvolvimento estão no [guia](docs/DEVELOPMENT.md).

```powershell
cd quota-dock
npm ci
npm test
npm run build
npm run test:rust
npm run tauri build -- --bundles nsis
```

## Licença e independência

Código do QuotaDock sob [MIT](LICENSE). O projeto é mantido por [entaocadu](https://github.com/entaocadu) e não possui afiliação oficial com OpenCode, OpenAI ou Google. Marcas, interfaces e componentes de terceiros seguem seus próprios termos; veja [LICENSE_NOTICES](LICENSE_NOTICES.md).
