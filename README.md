<div align="center">

# 📋 Clipboard

**Histórico de área de transferência para macOS — rápido, local e sem firulas.**

Um app de barra de menus que guarda o que você copia, deixa buscar, fixar
o que importa e colar direto no app em foco. Como o `Windows + V`, mas nativo.

[![macOS](https://img.shields.io/badge/macOS-13%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org)
[![SwiftUI](https://img.shields.io/badge/SwiftUI%20+%20AppKit-1575F9?style=flat-square&logo=swift&logoColor=white)](https://developer.apple.com/xcode/swiftui/)
[![Dependências](https://img.shields.io/badge/depend%C3%AAncias-nenhuma-2ea44f?style=flat-square)](Package.swift)
[![Release](https://img.shields.io/github/v/tag/gabriel-oliveira800/clipboard-mac?style=flat-square&label=release&color=8A5CF6)](https://github.com/gabriel-oliveira800/clipboard-mac/releases)
[![100% local](https://img.shields.io/badge/dados-100%25%20locais-2ea44f?style=flat-square&logo=lock&logoColor=white)](#-privacidade)
[![License: MIT](https://img.shields.io/badge/licen%C3%A7a-MIT-blue?style=flat-square)](LICENSE)

<img src="screenshot/demo.gif" width="100%" alt="Demonstração: abrir o painel, fixar um item e colar direto no documento">

<sub><a href="screenshot/demo.mp4">▶︎ ver o vídeo completo</a></sub>

</div>

---

## ✨ O que ele faz

| | |
|---|---|
| ⌨️ **Atalho global** | Abre de qualquer app, sem exigir permissão de Acessibilidade |
| 🔍 **Busca instantânea** | Procura em todo o histórico, não só no que está na tela |
| 📌 **Itens fixados** | Ficam no topo e nunca são apagados por retenção ou *limpar* |
| ⚡ **Colar ao selecionar** | Escolhe e cola no app em foco, igual ao `Windows + V` |
| 🏷️ **Tipo por conteúdo** | Link, e-mail, código, cor, número e caminho ganham ícone e cor |
| 🔒 **Nada sai da máquina** | Sem rede, sem telemetria, sem conteúdo em log |
| 🪶 **Leve** | Sem dependências externas; SQLite e Carbon vêm do próprio SDK |

<div align="center">
<img src="screenshot/panel.png" width="46%" align="top" alt="Painel do histórico ancorado na barra de menus">
&nbsp;&nbsp;
<img src="screenshot/preferences.png" width="46%" align="top" alt="Janela de preferências">
</div>

## 🚀 Instalação

```bash
git clone git@github.com:gabriel-oliveira800/clipboard-mac.git
cd clipboard-mac
./build.sh --install
```

Requer só o toolchain do Xcode (Swift 5.9+, macOS 13+).

| Comando | O que faz |
|---|---|
| `./build.sh` | Compila e empacota em `build/Clipboard.app` |
| `./build.sh --run` | Também reinicia o app a partir do bundle local |
| `./build.sh --install` | Copia para `/Applications` e abre |

> [!TIP]
> O script prefere assinar com uma identidade **Apple Development** real. Isso
> importa: o macOS amarra a permissão de Acessibilidade à assinatura, e com
> ad-hoc o hash muda a cada build — a permissão cairia toda vez que você
> recompilasse. Force uma identidade específica com `CODESIGN_IDENTITY=…`.

## ⌨️ Uso

| Ação | Atalho |
|---|---|
| Abrir o painel | <kbd>⇧</kbd><kbd>⌘</kbd><kbd>V</kbd> *(configurável)* |
| Navegar | <kbd>↑</kbd> <kbd>↓</kbd> |
| Copiar (e colar) o item | <kbd>↩</kbd> ou clique |
| Copiar o item *n* | <kbd>⌘</kbd><kbd>1</kbd> … <kbd>⌘</kbd><kbd>9</kbd> |
| Fixar / desafixar | <kbd>⌘</kbd><kbd>P</kbd> |
| Excluir item | <kbd>⌘</kbd><kbd>⌫</kbd> |
| Preferências | <kbd>⌘</kbd><kbd>,</kbd> |
| Limpar a busca / fechar | <kbd>⎋</kbd> |

Botão direito no ícone da barra de menus abre um menu com limpar histórico,
preferências e sair.

A lista é **única**: os fixados ficam no topo pela data de fixação, e os demais
seguem por data de cópia. Não há seções separadas — fixar só reordena, o item
nunca troca de lista.

## 🔒 Privacidade

Tudo fica em:

```
~/Library/Application Support/fun.zig.ClipboardManager/history.sqlite
```

com `0700` no diretório e `0600` nos arquivos. O app **não tem código de rede** —
nenhum `URLSession`, socket ou XPC. Nenhum conteúdo copiado vai para log, nem em
nível de debug, nem em mensagem de erro de SQL.

Cópias marcadas como sensíveis ou transitórias (convenção
[nspasteboard.com](http://nspasteboard.com), respeitada por gerenciadores de
senha) são **ignoradas** na captura.

Com **Gravar histórico** desligado, só os itens fixados ficam em disco; o resto
vive em memória e some ao encerrar o app.

> [!WARNING]
> O banco é SQLite em texto puro, sem criptografia. Ele entra em backups do Time
> Machine como qualquer arquivo em `~/Library`. O filtro acima protege quem
> *marca* o tipo — um token colado do terminal ou uma senha vinda de um `.env`
> não são marcados e ficam no histórico até a retenção passar.

### Retenção

Itens **não fixados** são podados a cada nova cópia por três regras:

| Regra | Limite |
|---|---|
| Quantidade | **Lembrar** (20 – 200, padrão 80) |
| Idade | 30 dias |
| Tamanho total | ~2 MB |

Itens fixados nunca são afetados por nenhuma delas, nem por *Limpar histórico*.

### Permissão de Acessibilidade

Necessária **só para colar automaticamente** (o <kbd>⌘</kbd><kbd>V</kbd>
sintético). Sem ela o app funciona normalmente — o item vai para a área de
transferência e você cola na mão. O atalho global **não** depende dela: usa
`RegisterEventHotKey` do Carbon, não um event tap.

> [!NOTE]
> `AXIsProcessTrusted()` é resolvido uma vez por processo. Conceder a permissão
> com o app aberto não muda nada até reiniciá-lo — por isso as preferências
> oferecem um botão **Reabrir o Clipboard**.

## 🏗️ Mapa do código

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

A regra de dependência: **`Core/` não importa AppKit nem SwiftUI**. O acesso à
área de transferência entra pelo protocolo `PasteboardWriting` e o armazenamento
pelo `HistoryStorage` — as invariantes que o código assume estão em
[`CLAUDE.md`](CLAUDE.md).

## 📄 Licença

[MIT](LICENSE) © Gabriel Oliveira

<div align="center">
<sub>Feito para macOS, em Swift, sem dependências. 🐦</sub>
</div>
