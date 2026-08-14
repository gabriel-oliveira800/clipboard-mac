import Foundation
import Combine

/// Escreve texto na área de transferência do sistema. Abstraído para manter
/// o Core livre de AppKit.
protocol PasteboardWriting: AnyObject {
    func write(_ text: String)
}

/// Coração do app: aplica o modelo de retenção e mantém a UI alimentada.
///
/// Regras que este tipo garante:
/// - fixados vivem **sempre** no SQLite, independentemente de *Record clipboard history*;
/// - não fixados vivem no SQLite ou só em memória, conforme a preferência;
/// - limpeza automática nunca toca em fixados.
@MainActor
final class HistoryManager: ObservableObject {
    /// Lista única exibida no painel: **fixados primeiro** (por data de
    /// fixação), depois os recentes não fixados por data de cópia, limitados
    /// por *Display*.
    ///
    /// Uma lista só, e não duas seções: quando fixados e recentes eram coleções
    /// separadas, o item trocava de coleção a cada fixar/desafixar e a linha
    /// renderizada saía de sincronia com o estado real.
    @Published private(set) var items: [ClipboardItem] = []
    /// Resultado da busca sobre todo o histórico.
    @Published private(set) var searchResults: [ClipboardItem] = []
    /// Total de itens não fixados guardados (pode ser maior que `recentItems`).
    @Published private(set) var storedCount: Int = 0

    @Published var query: String = "" {
        didSet { if query != oldValue { refreshSearch() } }
    }

    var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }

    var pinnedCount: Int { items.count(where: \.isPinned) }

    private let preferences: Preferences
    private let persistent: SQLiteStorage
    private let volatileStore = MemoryStorage()
    private weak var pasteboard: PasteboardWriting?
    private var cancellables = Set<AnyCancellable>()

    /// Base onde vivem os itens **não fixados** neste momento.
    private var historyStore: HistoryStorage { preferences.recordHistory ? persistent : volatileStore }

    init(preferences: Preferences = .shared, storageURL: URL = HistoryManager.defaultStorageURL, pasteboard: PasteboardWriting? = nil) {
        self.preferences = preferences
        self.persistent = SQLiteStorage(url: storageURL)
        self.pasteboard = pasteboard

        if !preferences.recordHistory {
            // Com a gravação desligada, nada não fixado fica em disco.
            persistent.clearUnpinned()
        }
        applyRetention()
        reload()
        observePreferences()
    }

    nonisolated static var defaultStorageURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base
            .appendingPathComponent(AppInfo.bundleIdentifier, isDirectory: true)
            .appendingPathComponent("history.sqlite")
    }

    // MARK: - Captura

    /// Registra um novo conteúdo copiado.
    func record(_ content: String) {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, content.utf8.count <= Retention.maxItemBytes else { return }

        // Se o conteúdo já é o item mais recente, nada a fazer.
        if let newest = items.first(where: { !$0.isPinned }), newest.content == content { return }
        // Se já está fixado, mantemos apenas a versão fixada — sem duplicar.
        if items.contains(where: { $0.isPinned && $0.content == content }) { return }

        let item = ClipboardItem(content: content)

        // 1. UI
        items.removeAll { !$0.isPinned && $0.content == content }
        items.insert(item, at: firstUnpinnedIndex)
        trimUnpinned()

        // 2. Persistência
        historyStore.insert(item)
        applyRetention()
        storedCount = historyStore.unpinnedCount()
    }

    // MARK: - Ações sobre itens

    func copy(_ item: ClipboardItem) {
        pasteboard?.write(item.content)
    }

    func togglePin(_ item: ClipboardItem) {
        isPinned(item) ? unpin(item) : pin(item)
    }

    /// Estado de fixação segundo a lista exibida — a mesma verdade que o
    /// usuário está vendo na tela.
    func isPinned(_ item: ClipboardItem) -> Bool {
        items.first { $0.id == item.id }?.isPinned ?? item.isPinned
    }

    // As ações abaixo seguem sempre a mesma ordem: **primeiro a UI, depois o
    // banco**. As listas publicadas são o estado que a tela mostra; o SQLite é
    // o registro durável. Assim um clique nunca fica esperando uma releitura do
    // disco para aparecer — e uma falha de escrita não trava a interface.

    /// Fixar move o item para o topo da lista.
    func pin(_ item: ClipboardItem) {
        var pinnedCopy = item
        pinnedCopy.pinnedAt = Date()

        // 1. UI
        items.removeAll { $0.id == item.id }
        items.insert(pinnedCopy, at: 0)
        replaceInSearchResults(pinnedCopy)

        // 2. Persistência
        historyStore.delete(id: item.id)
        persistent.delete(id: item.id)
        persistent.insert(pinnedCopy)
        storedCount = historyStore.unpinnedCount()

        // 3. Fixado não ocupa vaga do Display: a vaga aberta é reposta
        //    com o próximo item do histórico.
        refillUnpinned()
    }

    /// Desafixar devolve o item ao histórico comum — sujeito de novo à retenção.
    func unpin(_ item: ClipboardItem) {
        var unpinnedCopy = item
        unpinnedCopy.pinnedAt = nil

        // 1. UI — reentra entre os não fixados, na posição por data de cópia.
        items.removeAll { $0.id == item.id }
        let position = items.firstIndex { !$0.isPinned && $0.copiedAt < unpinnedCopy.copiedAt }
            ?? items.count
        items.insert(unpinnedCopy, at: max(position, firstUnpinnedIndex))
        trimUnpinned()
        replaceInSearchResults(unpinnedCopy)

        // 2. Persistência
        persistent.delete(id: item.id)
        historyStore.insert(unpinnedCopy)
        applyRetention()
        storedCount = historyStore.unpinnedCount()
    }

    func delete(_ item: ClipboardItem) {
        items.removeAll { $0.id == item.id }
        searchResults.removeAll { $0.id == item.id }

        persistent.delete(id: item.id)
        volatileStore.delete(id: item.id)
        storedCount = historyStore.unpinnedCount()
        refillUnpinned()
    }

    /// *Clear history*: remove todo o histórico não fixado, preservando fixados.
    func clearHistory() {
        items.removeAll { !$0.isPinned }
        searchResults.removeAll { !$0.isPinned }
        storedCount = 0

        persistent.clearUnpinned()
        volatileStore.clearUnpinned()
    }

    /// Recompõe o bloco de não fixados a partir do histórico, preservando os
    /// fixados que já estão na tela (e a ordem em que o usuário os fixou).
    private func refillUnpinned() {
        items = items.filter(\.isPinned) + historyStore.recent(limit: preferences.display)
    }

    /// Índice onde começa o bloco de não fixados.
    private var firstUnpinnedIndex: Int {
        items.firstIndex { !$0.isPinned } ?? items.count
    }

    /// Aplica o limite de *Display* aos não fixados — fixados não contam.
    private func trimUnpinned() {
        let limit = preferences.display
        var seen = 0
        var kept: [ClipboardItem] = []
        for item in items {
            if item.isPinned {
                kept.append(item)
            } else if seen < limit {
                seen += 1
                kept.append(item)
            }
        }
        items = kept
    }

    /// Mantém a lista de busca coerente quando o item muda de estado.
    private func replaceInSearchResults(_ item: ClipboardItem) {
        guard let index = searchResults.firstIndex(where: { $0.id == item.id }) else { return }
        searchResults[index] = item
    }

    // MARK: - Consulta

    /// Recarrega apenas o necessário para a UI — nunca a base inteira.
    func reload() {
        items = persistent.pinned() + historyStore.recent(limit: preferences.display)
        storedCount = historyStore.unpinnedCount()
        if isSearching { refreshSearch() }
    }

    private func refreshSearch() {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else {
            searchResults = []
            return
        }
        // Fixados sempre entram na busca, mesmo com a gravação desligada.
        var results = persistent.search(text, limit: 200)
        if !preferences.recordHistory {
            results += volatileStore.search(text, limit: 200)
        }
        var seen = Set<UUID>()
        searchResults = results
            .filter { seen.insert($0.id).inserted }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.copiedAt > rhs.copiedAt
            }
    }

    // MARK: - Retenção e preferências

    private func applyRetention() {
        historyStore.enforceRetention(
            remember: preferences.remember,
            maxAgeDays: Retention.maxAgeDays,
            maxBytes: Retention.maxBytes
        )
    }

    /// Bytes usados pelo histórico não fixado em disco.
    var persistentBytes: Int { persistent.unpinnedBytes() }

    private func observePreferences() {
        preferences.$recordHistory
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] enabled in
                Task { @MainActor in self?.migrateHistory(recording: enabled) }
            }
            .store(in: &cancellables)

        Publishers.CombineLatest(preferences.$remember, preferences.$display)
            .dropFirst()
            .sink { [weak self] _, _ in
                Task { @MainActor in
                    self?.applyRetention()
                    self?.reload()
                }
            }
            .store(in: &cancellables)
    }

    /// Alternar *Record clipboard history* move o histórico não fixado entre
    /// disco e memória, sem nunca tocar nos fixados.
    private func migrateHistory(recording: Bool) {
        if recording {
            for item in volatileStore.recent(limit: preferences.remember).reversed() {
                persistent.insert(item)
            }
            volatileStore.clearUnpinned()
        } else {
            for item in persistent.recent(limit: preferences.remember).reversed() {
                volatileStore.insert(item)
            }
            persistent.clearUnpinned()   // nada não fixado permanece em disco
        }
        applyRetention()
        reload()
        Log.info("modo de histórico alterado: \(recording ? "persistente" : "memória")")
    }
}
