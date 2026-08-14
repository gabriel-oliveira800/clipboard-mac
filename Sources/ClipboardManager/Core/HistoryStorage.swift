import Foundation

/// Contrato de armazenamento do histórico.
///
/// Duas implementações: `SQLiteStorage` (disco) e `MemoryStorage` (volátil).
/// O `HistoryManager` escolhe qual usar para os itens **não fixados**, conforme
/// a preferência *Record clipboard history*. Itens fixados vão sempre
/// para o SQLite.
protocol HistoryStorage: AnyObject {
    /// Insere um item. Se já existir conteúdo idêntico, o antigo é substituído
    /// (o item “sobe” para o topo) — evitando duplicatas no histórico.
    func insert(_ item: ClipboardItem)
    func delete(id: UUID)

    /// Itens não fixados, mais recentes primeiro.
    func recent(limit: Int) -> [ClipboardItem]
    /// Itens fixados, ordenados pela data de fixação (mais recente primeiro).
    func pinned() -> [ClipboardItem]
    /// Busca textual case-insensitive. `includePinned` para as bases que guardam ambos.
    func search(_ query: String, limit: Int) -> [ClipboardItem]

    func unpinnedCount() -> Int
    func clearUnpinned()

    /// Aplica as regras de retenção somente a itens não fixados.
    func enforceRetention(remember: Int, maxAgeDays: Int, maxBytes: Int)
}
