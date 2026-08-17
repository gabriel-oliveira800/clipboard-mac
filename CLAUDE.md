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

Não há suíte de testes para a UI: a verificação é manual, pelo app rodando —
`Tools/SendKey.swift` e `Tools/SendClick.swift` enviam teclas/cliques reais via
`CGEvent` para exercitar atalho global e hit-testing da lista.

**As duas partes de segurança são exceção e têm verificação automatizada.** São
código puro de `Core/`, e regressão nelas é silenciosa — um regex frouxo ou uma
página não zerada não aparecem na tela:

```bash
S=Sources/ClipboardManager
# corpus do detector de credenciais (66 casos)
swiftc -O $S/Core/SecretDetector.swift Tools/CheckSecrets.swift \
  -o /tmp/checksecrets && /tmp/checksecrets

# cifra, migração do formato antigo e troca de chave (50 asserções)
swiftc -O $S/Core/{SQLiteStorage,SecretVault,SecretDetector,ClipboardItem,HistoryStorage}.swift \
  $S/Support/Log.swift Tools/CheckStorage.swift \
  -o /tmp/checkstorage && /tmp/checkstorage --banco-real
```

`--banco-real` roda a migração contra uma **cópia** do histórico local; sem a
flag, só fixtures. Nenhum dos dois imprime conteúdo de item.

Se o `swift build` falhar com `PCH was compiled with module cache path …` ou
`missing required module 'SwiftShims'`, o `.build/` ficou preso a um caminho
antigo: `rm -rf .build` e recompile.

## Arquitetura

Quatro camadas, com uma regra de dependência:

- **`Core/`** — modelo, preferências, persistência e criptografia. **Não importa
  AppKit nem SwiftUI.** O acesso à área de transferência entra pelo protocolo
  `PasteboardWriting`; o armazenamento, pelo `HistoryStorage`. Aqui também vivem
  o `SecretVault` (chave e cifra) e o `SecretDetector` (classificação de
  credencial).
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
7. **A UI nunca carrega a base inteira.** `recent(limit:)` aplica `LIMIT` no
   SQL. `search(_:limit:)` **não pode**: conteúdo cifrado não tem `LIKE`, então
   ele lê uma janela ordenada (`searchWindow`, 1000), decifra em memória e só
   então filtra e corta. É aceitável porque a base é pequena por construção
   (~2 MB, 200 itens); se a retenção crescer, esta é a primeira coisa a rever.
8. ***Exibir* nunca excede *Lembrar*** — `Preferences` faz o clamp nos dois
   sentidos.
9. **Todo conteúdo vai cifrado em disco** (AES-GCM), credencial ou não. Só
   metadado fica em claro: data, tamanho, fixação. Sem chave, `SQLiteStorage`
   **não abre o banco** — degradar para memória é aceitável, gravar em claro
   nunca é.
10. **O hash persistido é HMAC chaveado**, não o FNV-1a do modelo. Guardar um
    hash não-criptográfico em claro ao lado do conteúdo cifrado seria força
    bruta trivial para segredo curto. `ClipboardItem.contentHash` é FNV e serve
    só para deduplicar em memória — nunca chega ao disco.
11. **A dedup no SQLite é só por hash.** O nonce do AES-GCM é novo a cada
    escrita, então dois blobs do mesmo texto nunca são iguais byte a byte.
12. **`SecretDetector` é política, `ItemKind` é cosmética.** Nunca fundir os
    dois: uma mudança de ícone não pode virar uma mudança de exposição. Na
    dúvida o detector marca como segredo — errar para o lado de esconder.
13. **Apagar precisa apagar de verdade.** `secure_delete` zera a página na
    escrita, mas em modo WAL essa escrita vai para o `-wal` e o `.sqlite` fica
    com a página antiga até o checkpoint. Toda operação destrutiva
    (`delete`, `clearUnpinned`, migração) termina em `wal_checkpoint(TRUNCATE)`
    — ver `purge()`.
14. **Trocar a chave é tudo-ou-nada.** `reencrypt(to:)` decifra tudo com a chave
    antiga *antes* de escrever, roda numa transação, confere a contagem e só
    então adota a chave nova; falha em qualquer ponto volta à anterior. O estado
    que não pode existir é "base cifrada com uma chave que ninguém guardou" —
    por isso `HistoryManager.changeKey` segura o cofre antigo para desfazer.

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
  olho/fixar/excluir estão sempre presentes (só mudam de opacidade) e a faixa da
  direita tem largura fixa. Layout que muda no hover reposiciona o botão sob o
  cursor no instante do clique — e fixar reordena a lista. O olho existe em
  **toda** linha pelo mesmo motivo: se só aparecesse nas credenciais,
  fixar/excluir mudariam de coluna de uma linha para a outra.
- **Visibilidade é estado do painel, não da linha.** `PanelState.toggledIDs`
  guarda a *inversão* em relação ao padrão (credencial nasce oculta, o resto
  nasce visível), porque `LazyVStack` recicla as views ao rolar e o
  `PanelController` zera tudo ao fechar — revelar é sempre temporário.
- **`panel.sharingType = .none`**: o painel não entra em captura de tela nem em
  compartilhamento. Mascarar não adianta se um ⇧⌘4 leva a lista inteira.
- **Chave do histórico no Keychain**, `WhenUnlockedThisDeviceOnly`, com duas
  subchaves derivadas por HKDF (uma cifra, outra autentica). Origem escolhível
  em Preferências: automática (sorteada aqui), arquivo ou senha. A de **arquivo
  é a única não guardada no Keychain** — é rederivada a cada abertura, senão o
  arquivo deixaria de ser condição de acesso. Senha usa PBKDF2, 210 mil
  iterações, com sal por instalação.

## Convenções

- Comentário explica **por que**, não o que o código já diz. Vários comentários
  existentes registram bugs concretos que motivaram a solução atual — não
  removê-los ao refatorar.
- Interface, comentários e mensagens de log em português.
- Dados em `~/Library/Application Support/fun.zig.ClipboardManager/history.sqlite`,
  com `0700` no diretório e `0600` nos arquivos.
