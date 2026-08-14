# Clipboard

Gerenciador de área de transferência para macOS — histórico persistente, busca,
itens fixados e atalho global, na barra de menus.

## Build

```bash
./build.sh            # compila e empacota em build/Clipboard.app
./build.sh --run      # também reinicia o app
./build.sh --install  # copia para /Applications e abre
```

Requer apenas o toolchain do Xcode (Swift 5.9+, macOS 13+). Sem dependências
externas: SQLite vem do próprio SDK e o atalho global usa Carbon.

## Uso

| Ação | Atalho |
|---|---|
| Abrir o painel | ⇧⌘V (configurável) |
| Navegar | ↑ ↓ |
| Copiar (e colar) o item | ↩ ou clique |
| Copiar o item *n* | ⌘1 … ⌘9 |
| Fixar / desafixar | ⌘P |
| Excluir item | ⌘⌫ |
| Preferências | ⌘, |
| Fechar | ⎋ |

Botão direito no ícone da barra de menus abre um menu com limpar histórico,
preferências e sair.

A lista é única: os itens fixados ficam no topo (pela data de fixação) e
os demais seguem por data de cópia. Não há seções separadas — fixar/desafixar só
reordena, sem o item trocar de lista.

### Permissão de Acessibilidade

Só é necessária para **colar automaticamente** no app em foco (o ⌘V sintético).
Sem ela o app funciona normalmente — o item vai para a área de transferência e
você cola manualmente. A permissão é pedida na primeira seleção e pode ser
concedida em Ajustes › Privacidade e Segurança › Acessibilidade.

## Onde ficam os dados

`~/Library/Application Support/fun.zig.ClipboardManager/history.sqlite`, com
permissão `0700` no diretório e `0600` nos arquivos. Nada sai da máquina, e
nenhum conteúdo copiado é escrito em log — nem em nível de debug.

Com **Gravar histórico** desligado, apenas os itens fixados ficam em disco; o
resto vive em memória e some ao encerrar o app.

## Retenção

Itens não fixados são podados por três regras, aplicadas a cada nova cópia:
quantidade (**Lembrar**), idade (30 dias) e tamanho total (~2 MB). Itens fixados
nunca são afetados por nenhuma delas, nem por *Limpar histórico*.

## Mapa do código

```
Core/        modelo, preferências e persistência — sem AppKit
  ClipboardItem.swift    item + detecção de tipo (link, código, cor…)
  HistoryStorage.swift   contrato de armazenamento
  SQLiteStorage.swift    histórico em disco (consultas sempre com LIMIT)
  MemoryStorage.swift    histórico volátil
  HistoryManager.swift   regras de retenção, fixados e busca
  Preferences.swift      UserDefaults + limites de retenção

Support/     integrações com o sistema
  ClipboardMonitor.swift polling do changeCount, ignora conteúdo sensível
  HotKey.swift           atalho global via Carbon (sem exigir Acessibilidade)
  Paster.swift           ⌘V sintético + estado da permissão
  LaunchAtLogin.swift    SMAppService

UI/          SwiftUI
  ClipboardPanelView.swift  painel principal
  PreferencesView.swift     preferências
  ItemRow.swift, Theme.swift, SearchField.swift, ShortcutRecorder.swift

App/         ciclo de vida AppKit
  AppDelegate.swift      monta tudo e cuida da barra de menus
  PanelController.swift  NSPanel, foco, teclado e o fluxo copiar→colar

Tools/       ferramentas de desenvolvimento (não entram no app)
  MakeIcon.swift, SendKey.swift, SendClick.swift
```
