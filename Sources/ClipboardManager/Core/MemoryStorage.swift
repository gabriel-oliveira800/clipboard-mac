import Foundation

/// Histórico volátil, usado quando *Record clipboard history* está desligado.
/// Nada aqui toca o disco.
final class MemoryStorage: HistoryStorage {
    private var items: [ClipboardItem] = []

    func insert(_ item: ClipboardItem) {
        items.removeAll { $0.contentHash == item.contentHash && $0.content == item.content }
        items.insert(item, at: 0)
    }

    func delete(id: UUID) {
        items.removeAll { $0.id == id }
    }

    func recent(limit: Int) -> [ClipboardItem] {
        Array(items.filter { !$0.isPinned }.sorted { $0.copiedAt > $1.copiedAt }.prefix(limit))
    }

    func pinned() -> [ClipboardItem] {
        items.filter(\.isPinned).sorted { ($0.pinnedAt ?? .distantPast) > ($1.pinnedAt ?? .distantPast) }
    }

    func search(_ query: String, limit: Int) -> [ClipboardItem] {
        guard !query.isEmpty else { return recent(limit: limit) }
        return Array(
            items
                .filter { $0.content.localizedCaseInsensitiveContains(query) }
                .sorted { $0.copiedAt > $1.copiedAt }
                .prefix(limit)
        )
    }

    func unpinnedCount() -> Int {
        items.count { !$0.isPinned }
    }

    func clearUnpinned() {
        items.removeAll { !$0.isPinned }
    }

    func enforceRetention(remember: Int, maxAgeDays: Int, maxBytes: Int) {
        var unpinned = items.filter { !$0.isPinned }.sorted { $0.copiedAt > $1.copiedAt }
        let pinnedItems = items.filter(\.isPinned)

        if maxAgeDays > 0 {
            let cutoff = Date().addingTimeInterval(-Double(maxAgeDays) * 86_400)
            unpinned.removeAll { $0.copiedAt < cutoff }
        }
        if unpinned.count > remember {
            unpinned = Array(unpinned.prefix(remember))
        }
        var total = 0
        var kept: [ClipboardItem] = []
        for item in unpinned {  // do mais novo para o mais antigo
            total += item.byteSize
            if total > maxBytes, !kept.isEmpty { break }
            kept.append(item)
        }
        items = pinnedItems + kept
    }
}
