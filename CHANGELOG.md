# Changelog

## 0.4.0 — 2026-11-30

- Quatro temas de aparência selecionáveis em Ajustes: Carbono Azul (`carbon-dark`, padrão grafite e azul), Íris (`iris`, violeta e lavanda), Brasa (`ember`, carvão e cobre) e Porcelana (`light`, marfim e framboesa), com persistência local em SQLite.
- Atualização de quotas estritamente manual sob demanda pelo botão **Atualizar quotas** no painel, eliminando consultas periódicas por temporizador em segundo plano e apresentando imediatamente o cache salvo na abertura.
- Coleta concorrente limitada entre contas Google e OpenAI, acelerando o tempo de resposta sob demanda e mantendo a ordem estável dos cartões.
- Inclusão declarativa dos recursos de runtime em `antigravity-quota/` (`collect-antigravity-cli-quotas.ps1`, `register-antigravity-quota-task.ps1` e `antigravity-cli-accounts.example.json`) ao lado do executável no instalador NSIS e orientações para o pacote portátil.
- Suporte à integração opcional com o coletor Antigravity CLI / T3 (`antigravity_cli_snapshot`) configurada uma vez pelo usuário para execução sob demanda, utilizando launcher silencioso em C# sem janela de console e sem incorporar credenciais.
- Reorganização e saneamento da documentação: guias de instalação, configuração, fontes de dados, solução de problemas, arquitetura, desenvolvimento, validação e releases, além de CI com Node.js 24 e checagem de links.
- Bump coordenado de versão 0.4.0 em `package.json`, `package-lock.json`, `Cargo.toml`, `Cargo.lock` e `tauri.conf.json`, preservando requisitos e compatibilidade com Microsoft WebView2.

## 0.3.0 — 2026-10-12

- Entrada de 230 ms e saída de 170 ms pela borda direita, com movimento suave e suporte à preferência de reduzir animações do Windows.
- Janela alinhada ao centro da borda direita do monitor; mantém altura automática, rolagem e arrasto pelo título.
- Ajuste para fixar acima dos outros apps e manter aberto ao perder o foco. Esc e o botão de recolher continuam disponíveis.
- Ajuste para barra de tarefas ou apenas bandeja. No modo barra, recolher minimiza; restaurar reapresenta a janela.
- Preferências antigas preservadas na migração; transições repetidas descartam eventos antigos sem ocultar uma janela recém-aberta.

## 0.2.0 — 2026-10-12

- Popup de 360 pixels de largura em preto carbono, barras monocromáticas e altura automática; listas grandes usam rolagem.
- Posição junto à bandeja respeita área útil, DPI e múltiplos monitores. Arraste pelo título; clique fora ou Esc oculta.
- Inicialização Windows real, oculta; instância única e ausência da barra de tarefas.
- Consultas Google ao vivo, por conta e por modelo, com tokens em memória e cache anterior explicitamente marcado.
- OpenAI consulta diretamente wham/usage, lê credenciais atuais OpenCode/SQLite e login Codex compatível sem executar Codex.
- Conexão OpenAI própria com OAuth PKCE, DPAPI e renovação independente; nunca renova credenciais compartilhadas de outro app.
- Quantidade variável de contas Google e OpenAI; conexões protegidas individuais, consultas concorrentes limitadas e seleção de fonte saudável da mesma conta.
- Atualização em segundo plano a cada minuto e atualização manual forçada.
- Dados ausentes não viram zero ou cem por cento; não há versões de modelo ou durações de quota inventadas.
- Histórico limitado a 2000 leituras sanitizadas, testes de parsers, identidade, callbacks fragmentados e proteção Windows.
- Vitest atualizado; auditoria npm sem vulnerabilidades após a atualização.
