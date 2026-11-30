# Contas e configurações

## Google / Antigravity no OpenCode

Configure e autentique as contas no [plugin Antigravity compatível com OpenCode](https://github.com/pieliesdie/opencode-antigravity-auth). O QuotaDock lê `%USERPROFILE%\.config\opencode\antigravity-accounts.json` e detecta todas as contas registradas, independentemente de qual está ativa no OpenCode.

Não há um cadastro Google separado dentro do QuotaDock. Adicione ou reautentique contas no plugin e use o botão **Atualizar quotas**. O arquivo do plugin não é modificado pelo monitor. Tokens Google de acesso são renovados em memória para consultar o provedor.

### Integração opcional: Antigravity CLI / T3

O QuotaDock suporta acompanhar quotas obtidas via Antigravity CLI / T3 como fonte complementar (`antigravity_cli_snapshot`).

O instalador NSIS e a versão portátil distribuem a pasta `antigravity-quota/` ao lado do executável `QuotaDock.exe` contendo os scripts de runtime `collect-antigravity-cli-quotas.ps1` e `register-antigravity-quota-task.ps1`, além do modelo de configuração `antigravity-cli-accounts.example.json`.

**O instalador não registra tarefas nem inicia coletas por padrão.** A integração é estritamente opcional e requer apenas uma configuração inicial por usuário:

1. A partir da pasta instalada ou extraída do pacote portátil, crie o arquivo de configuração de contas `%APPDATA%\QuotaDock\antigravity-cli-accounts.json` (ou ao lado do coletor) com base no exemplo `antigravity-cli-accounts.example.json`.
2. Configure os identificadores fictícios/locais de perfil e seus rótulos de exibição:
   ```json
   {
     "accounts": [
       { "id": "antigravity", "label": "ATG 1" },
       { "id": "antigravity_profile_2", "label": "ATG 2" }
     ]
   }
   ```
   Nenhuma credencial ou token é escrito nesse arquivo; o coletor utiliza os perfis locais já autorizados pelo Antigravity CLI / T3.
3. No PowerShell, execute o comando de registro único:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\antigravity-quota\register-antigravity-quota-task.ps1 -Action Register
   ```
   Esse comando compila um launcher C# sem janela (`quotadock-quota-runner.exe`) e registra a tarefa no Agendador do Windows configurada exclusivamente para execução sob demanda (sem timers de repetição).
4. **Uso diário:** após o registro único, basta clicar no botão **Atualizar quotas** no painel do QuotaDock. O monitor solicita a execução da tarefa de forma concorrente e lê o arquivo atômico `%APPDATA%\QuotaDock\antigravity-cli-quotas.json`. Não há piscar de tela de console, temporizadores contínuos ou senhas salvas.
5. Para desativar ou remover a tarefa a qualquer momento:
   ```powershell
   powershell -NoProfile -ExecutionPolicy Bypass -File .\antigravity-quota\register-antigravity-quota-task.ps1 -Action Unregister
   ```

## OpenAI usada no OpenCode

Para uma sessão de quota independente:

1. Abra **Ajustes → Adicionar conta OpenAI**.
2. Faça login no navegador com a mesma conta usada no OpenCode.
3. Aguarde a confirmação no QuotaDock.
4. Repita para cada outra conta desejada.

Cada sessão própria é armazenada separadamente e pode ser renovada pelo QuotaDock. **Reconectar** exige a mesma identidade da conexão selecionada. Para adicionar outra identidade, use **Adicionar conta OpenAI**.

O aplicativo também pode ler logins compatíveis já salvos no OpenCode ou em `CODEX_HOME/auth.json` / `~/.codex/auth.json`. Essas fontes são somente leitura: o QuotaDock não altera nem renova o login compartilhado de outro aplicativo e não executa o Codex. Fontes reconhecidas da mesma conta são reunidas em um cartão, priorizando uma sessão própria saudável.

Conectar a mesma conta não muda o significado da quota OpenAI. Consulte [fontes e limites](PROVIDERS.md).

## Opções de janela e aparência

Em **Ajustes**, você pode personalizar o comportamento e o visual do QuotaDock:

| Opção | Efeito |
|---|---|
| Iniciar com o Windows | Registra o executável para iniciar recolhido na sessão do usuário |
| Fixar acima dos outros apps | Mantém a janela acima e impede o recolhimento ao clicar fora |
| Mostrar na barra de tarefas | Ao recolher, minimiza na barra; desativado, oculta na bandeja |

### Temas de aparência

O QuotaDock oferece quatro temas para combinar com o ambiente de trabalho:

- **Carbono Azul** (`carbon-dark`): Grafite neutro e azul clássico (tema padrão).
- **Íris** (`iris`): Violeta profundo e lavanda.
- **Brasa** (`ember`): Carvão quente e cobre.
- **Porcelana** (`light`): Fundo claro em marfim e framboesa.

A preferência é salva localmente no banco SQLite e preservada nas próximas inicializações.

Esc e X continuam recolhendo a janela fixada. Para parar o monitoramento, use **Sair** no menu da bandeja. O aplicativo mantém uma única instância.

## Janela e leitura

O painel tem 360 pixels lógicos de largura. A altura acompanha o conteúdo até 640 pixels lógicos e respeita a área útil do monitor. Muitas contas e detalhes abertos usam rolagem.

Ao abrir, o painel se posiciona na borda direita do monitor e desliza para dentro. A preferência de reduzir movimento do Windows elimina o deslocamento. Você pode arrastar o título; a próxima abertura volta à posição de entrada.

Clique na fonte abaixo de cada conta para ver os modelos, horários de renovação e avisos disponíveis. Os e-mails são mascarados na interface. As configurações descritas aqui são as disponíveis na UI atual; campos legados nos contratos não significam funcionalidades expostas ao usuário.

[Voltar à documentação](README.md)
