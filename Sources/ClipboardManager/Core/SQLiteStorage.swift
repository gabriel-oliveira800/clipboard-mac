import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Histórico persistente em SQLite, dentro do container privado do usuário.
///
/// A UI nunca carrega a base inteira: `recent(limit:)` e `search(_:limit:)`
/// aplicam `LIMIT` no próprio SQL.
final class SQLiteStorage: HistoryStorage {
    private var db: OpaquePointer?
    private let url: URL

    init(url: URL) {
        self.url = url
        open()
    }

    deinit {
        if let db { sqlite3_close_v2(db) }
    }

    // MARK: - Ciclo de vida

    private func open() {
        let directory = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]   // apenas o dono lê o histórico
        )

        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url.path, &db, flags, nil) == SQLITE_OK else {
            Log.error("não foi possível abrir o banco do histórico")
            db = nil
            return
        }

        exec("PRAGMA journal_mode = WAL;")
        exec("PRAGMA synchronous = NORMAL;")
        exec("""
        CREATE TABLE IF NOT EXISTS items (
            id           TEXT PRIMARY KEY,
            content      TEXT NOT NULL,
            content_hash TEXT NOT NULL,
            copied_at    REAL NOT NULL,
            pinned_at    REAL,
            byte_size    INTEGER NOT NULL
        );
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_items_copied ON items(copied_at DESC);")
        exec("CREATE INDEX IF NOT EXISTS idx_items_pinned ON items(pinned_at DESC);")
        exec("CREATE INDEX IF NOT EXISTS idx_items_hash ON items(content_hash);")

        // Reforça permissões restritivas nos arquivos criados pelo SQLite.
        for path in [url.path, url.path + "-wal", url.path + "-shm"] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }
    }

    // MARK: - HistoryStorage

    func insert(_ item: ClipboardItem) {
        // Deduplicação: conteúdo idêntico anterior sai, o novo entra no topo.
        if let stmt = prepare("DELETE FROM items WHERE content_hash = ?1 AND content = ?2 AND pinned_at IS NULL;") {
            bind(stmt, 1, item.contentHash)
            bind(stmt, 2, item.content)
            step(stmt, "dedup")
        }
        guard let stmt = prepare("""
            INSERT OR REPLACE INTO items (id, content, content_hash, copied_at, pinned_at, byte_size)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6);
            """) else { return }
        bind(stmt, 1, item.id.uuidString)
        bind(stmt, 2, item.content)
        bind(stmt, 3, item.contentHash)
        sqlite3_bind_double(stmt, 4, item.copiedAt.timeIntervalSince1970)
        if let pinnedAt = item.pinnedAt {
            sqlite3_bind_double(stmt, 5, pinnedAt.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(stmt, 5)
        }
        sqlite3_bind_int64(stmt, 6, Int64(item.byteSize))
        step(stmt, "insert")
    }

    func delete(id: UUID) {
        guard let stmt = prepare("DELETE FROM items WHERE id = ?1;") else { return }
        bind(stmt, 1, id.uuidString)
        step(stmt, "delete")
    }

    func recent(limit: Int) -> [ClipboardItem] {
        query("SELECT \(Self.columns) FROM items WHERE pinned_at IS NULL ORDER BY copied_at DESC LIMIT ?1;") {
            sqlite3_bind_int($0, 1, Int32(limit))
        }
    }

    func pinned() -> [ClipboardItem] {
        query("SELECT \(Self.columns) FROM items WHERE pinned_at IS NOT NULL ORDER BY pinned_at DESC;")
    }

    func search(_ queryText: String, limit: Int) -> [ClipboardItem] {
        guard !queryText.isEmpty else { return recent(limit: limit) }
        let pattern = "%" + escapeLike(queryText) + "%"
        return query("""
            SELECT \(Self.columns) FROM items
            WHERE content LIKE ?1 ESCAPE '\\'
            ORDER BY (pinned_at IS NOT NULL) DESC, copied_at DESC
            LIMIT ?2;
            """) { stmt in
            self.bind(stmt, 1, pattern)
            sqlite3_bind_int(stmt, 2, Int32(limit))
        }
    }

    func unpinnedCount() -> Int {
        guard let stmt = prepare("SELECT COUNT(*) FROM items WHERE pinned_at IS NULL;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    func clearUnpinned() {
        exec("DELETE FROM items WHERE pinned_at IS NULL;")
        exec("VACUUM;")
    }

    func enforceRetention(remember: Int, maxAgeDays: Int, maxBytes: Int) {
        // 1. Regra de quantidade — mantém os `remember` mais recentes não fixados.
        if let stmt = prepare("""
            DELETE FROM items WHERE pinned_at IS NULL AND id NOT IN (
                SELECT id FROM items WHERE pinned_at IS NULL ORDER BY copied_at DESC LIMIT ?1
            );
            """) {
            sqlite3_bind_int(stmt, 1, Int32(remember))
            step(stmt, "retencao/quantidade")
        }

        // 2. Regra de idade — remove não fixados mais velhos que `maxAgeDays`.
        if maxAgeDays > 0,
           let stmt = prepare("DELETE FROM items WHERE pinned_at IS NULL AND copied_at < ?1;") {
            let cutoff = Date().addingTimeInterval(-Double(maxAgeDays) * 86_400).timeIntervalSince1970
            sqlite3_bind_double(stmt, 1, cutoff)
            step(stmt, "retencao/idade")
        }

        // 3. Regra de tamanho — soma acumulada do mais novo para o mais antigo;
        //    tudo que passar do teto é descartado.
        if let stmt = prepare("""
            DELETE FROM items WHERE pinned_at IS NULL AND id IN (
                SELECT id FROM (
                    SELECT id, SUM(byte_size) OVER (ORDER BY copied_at DESC
                                                    ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running
                    FROM items WHERE pinned_at IS NULL
                ) WHERE running > ?1
            );
            """) {
            sqlite3_bind_int64(stmt, 1, Int64(maxBytes))
            step(stmt, "retencao/tamanho")
        }
    }

    /// Bytes ocupados pelos itens não fixados — exibido nas preferências.
    func unpinnedBytes() -> Int {
        guard let stmt = prepare("SELECT COALESCE(SUM(byte_size), 0) FROM items WHERE pinned_at IS NULL;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    // MARK: - Helpers

    private static let columns = "id, content, content_hash, copied_at, pinned_at, byte_size"

    private func query(_ sql: String, bind binder: ((OpaquePointer) -> Void)? = nil) -> [ClipboardItem] {
        guard let stmt = prepare(sql) else { return [] }
        defer { sqlite3_finalize(stmt) }
        binder?(stmt)
        var result: [ClipboardItem] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let item = row(stmt) { result.append(item) }
        }
        return result
    }

    private func row(_ stmt: OpaquePointer) -> ClipboardItem? {
        guard let idText = sqlite3_column_text(stmt, 0),
              let id = UUID(uuidString: String(cString: idText)),
              let contentText = sqlite3_column_text(stmt, 1),
              let hashText = sqlite3_column_text(stmt, 2) else { return nil }
        let pinnedAt: Date? = sqlite3_column_type(stmt, 4) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 4))
        return ClipboardItem(
            id: id,
            content: String(cString: contentText),
            contentHash: String(cString: hashText),
            copiedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3)),
            pinnedAt: pinnedAt,
            byteSize: Int(sqlite3_column_int64(stmt, 5))
        )
    }

    private func prepare(_ sql: String) -> OpaquePointer? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            Log.error("falha ao preparar consulta")   // nunca logamos o SQL/conteúdo
            return nil
        }
        return stmt
    }

    /// Executa e finaliza — para statements de escrita.
    ///
    /// Erros de escrita eram engolidos aqui: uma falha silenciosa aparecia lá
    /// na frente como "a UI não atualizou".
    @discardableResult
    private func step(_ stmt: OpaquePointer, _ operation: String) -> Bool {
        let result = sqlite3_step(stmt)
        sqlite3_finalize(stmt)
        guard result == SQLITE_DONE else {
            let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "sem conexão"
            Log.error("escrita falhou (\(operation), código \(result)): \(message)")
            return false
        }
        return true
    }

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, SQLITE_TRANSIENT)
    }

    private func exec(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func escapeLike(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
    }
}
