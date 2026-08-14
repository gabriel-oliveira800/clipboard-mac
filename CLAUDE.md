# CLAUDE.md

Gerenciador de área de transferência para macOS: app de barra de menus (`LSUIElement`),
Swift Package Manager puro, sem dependências externas.

## Comandos

```bash
swift build -c release   # só compila
./build.sh               # compila + empacota em build/Clipboard.app
./build.sh --run         # reinicia o app a partir do bundle local
./build.sh --install     # copia para /Applications e abre
```

Não há suíte de testes. A verificação é manual, pelo app rodando —
`Tools/SendKey.swift` e `Tools/SendClick.swift` enviam teclas/cliques reais via
`CGEvent` para exercitar atalho global e hit-testing da lista.

Se o `swift build` falhar com `PCH was compiled with module cache path …` ou
`missing required module 'SwiftShims'`, o `.build/` ficou preso a um caminho
antigo: `rm -rf .build` e recompile.

## Arquitetura

Quatro camadas, com uma regra de dependência:

- **`Core/`** — modelo, preferências e persistência. **Não importa AppKit nem
  SwiftUI.** O acesso à área de transferência entra pelo protocolo
  `PasteboardWriting`; o armazenamento, pelo `HistoryStorage`.
- **`Support/`** — integrações com o sistema (polling do pasteboard, atalho
  Carbon, ⌘V sintético, `SMAppService`).
- **`UI/`** — SwiftUI, mais dois `NSViewRepresentable` (`SearchField`,
  `ShortcutRecorder`).
- **`App/`** — ciclo de vida AppKit: `AppDelegate` monta tudo, `PanelController`
  cuida do `NSPanel`, do foco e do fluxo copiar→colar.

`HistoryManager` é o centro: aplica retenção, mantém a lista publicada e decide
onde cada item vive.

## Invariantes que o código depende

Quebrar qualquer uma delas causa bugs sutis de ordenação ou de privacidade.

1. **Fixados vivem sempre no SQLite**, mesmo com *Gravar histórico* desligado.
   Os não fixados vivem no SQLite **ou** só em memória (`MemoryStorage`),
   conforme a preferência — é o que `historyStore` resolve.
2. **Retenção e *Limpar histórico* nunca tocam em item fixado.** Vale para as
   três regras (quantidade, idade de 30 dias, ~2 MB totais).
3. **Uma lista só** (`HistoryManager.items`), com fixados no topo por ordenação.
   Duas coleções separadas fazem o item trocar de coleção ao fixar e a linha
   renderizada sair de sincronia com o estado real.
4. **Fixado não ocupa vaga de *Exibir*** — ao fixar, a vaga aberta é reposta a
   partir do histórico (`refillUnpinned`).
5. **UI primeiro, banco depois.** Toda ação (`pin`, `unpin`, `delete`, `record`)
   atualiza as listas publicadas e só então escreve no armazenamento. Um clique
   nunca espera releitura do disco, e falha de escrita não trava a interface.
6. **Nenhum conteúdo copiado vai para log** — nem em debug, nem em mensagem de
   erro de SQL. `Log` só registra eventos e falhas estruturais.
7. **A UI nunca carrega a base inteira**: `recent(limit:)` e `search(_:limit:)`
   aplicam `LIMIT` no próprio SQL.
8. ***Exibir* nunca excede *Lembrar*** — `Preferences` faz o clamp nos dois
   sentidos.

## Detalhes de plataforma que não são óbvios

- **Atalho global via Carbon `RegisterEventHotKey`**, não event tap: essa API
  não exige permissão de Acessibilidade. Escolha deliberada — não trocar.
- **Acessibilidade só é necessária para colar automaticamente.** Sem ela o app
  segue útil (o item vai para a área de transferência). `AXIsProcessTrusted()` é
  resolvido uma vez por processo: conceder a permissão com o app aberto não muda
  nada até reiniciar — daí o botão "Reabrir o Clipboard" nas preferências.
- **Assinatura importa para o TCC.** `build.sh` prefere uma identidade
  "Apple Development" real; com ad-hoc o cdhash muda a cada build e o macOS
  revoga a permissão de Acessibilidade. Sobrescreva com `CODESIGN_IDENTITY`.
- **`Paster` espera os modificadores soltarem** antes de postar ⌘V: com ⇧⌘ ainda
  pressionado, o app de destino recebe ⇧⌘V.
- **Detecção de cópia é por polling** do `changeCount` (0,6 s) — não existe API
  de notificação. Tipos marcados como sensíveis/transitórios (convenção
  nspasteboard.com) são ignorados.
- **`ItemRow`**: o botão de copiar fica *atrás* do conteúdo e as ações por cima;
  fixar/excluir estão sempre presentes (só mudam de opacidade) e a faixa da
  direita tem largura fixa. Layout que muda no hover reposiciona o botão sob o
  cursor no instante do clique — e fixar reordena a lista.

## Convenções

- Comentário explica **por que**, não o que o código já diz. Vários comentários
  existentes registram bugs concretos que motivaram a solução atual — não
  removê-los ao refatorar.
- Interface, comentários e mensagens de log em português.
- Dados em `~/Library/Application Support/fun.zig.ClipboardManager/history.sqlite`,
  com `0700` no diretório e `0600` nos arquivos.
