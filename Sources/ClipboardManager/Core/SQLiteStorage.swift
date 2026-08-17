import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Histórico persistente em SQLite, dentro do container privado do usuário.
///
/// **Todo conteúdo vai cifrado** (AES-GCM, chave do `SecretVault`), credencial
/// ou não — o detector erra, e o que ele deixa passar continua protegido em
/// repouso. O que fica em claro é só metadado: data, tamanho, estado de fixação.
///
/// Consequência direta: `content` não é pesquisável em SQL. `search(_:limit:)`
/// lê uma janela recente, decifra em memória e filtra ali — ver o comentário
/// naquele método.
final class SQLiteStorage: HistoryStorage {
    private var db: OpaquePointer?
    private let url: URL
    /// Trocável: `reencrypt(to:)` reescreve a base inteira e só então adota a
    /// chave nova. Exposto para leitura porque quem coordena a troca precisa
    /// segurar a chave anterior para conseguir desfazer.
    private(set) var vault: SecretVault?

    /// `false` quando o cofre não abriu. Nesse estado nada é lido nem gravado —
    /// preferimos perder a persistência a gravar segredo em claro.
    var isReady: Bool { db != nil }

    /// Versão do schema. 0 = banco da versão anterior, com `content` em texto.
    private static let schemaVersion = 1

    init(url: URL, vault: SecretVault?) {
        self.url = url
        self.vault = vault
        guard vault != nil else {
            Log.error("histórico não será persistido: cofre de chaves indisponível")
            return
        }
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

        // Zera a página ao apagar em vez de só soltá-la na lista de livres. Sem
        // isto, um item excluído continua legível dentro do arquivo até a página
        // ser reaproveitada. Precisa vir antes de qualquer DELETE.
        exec("PRAGMA secure_delete = ON;")
        exec("PRAGMA journal_mode = WAL;")
        exec("PRAGMA synchronous = NORMAL;")

        // Dobra o WAL no arquivo principal antes de migrar. Num banco em WAL as
        // linhas podem estar todas no `-wal`, e a migração renomeia a tabela
        // original — ela precisa enxergar o estado completo, não metade dele.
        checkpoint()

        // `user_version` só avança quando há o que registrar: base nova, ou
        // migração que deu certo. Marcá-la depois de uma migração desfeita
        // faria a próxima abertura pular a retentativa e tratar texto em claro
        // como se fosse blob cifrado — histórico vivo, ilegível para sempre.
        let isLegacy = tableExists("items") && userVersion() < 1
        let migrated = isLegacy ? migrateLegacy() : true
        createSchema()
        if migrated { exec("PRAGMA user_version = \(Self.schemaVersion);") }

        // Reforça permissões restritivas nos arquivos criados pelo SQLite.
        for path in [url.path, url.path + "-wal", url.path + "-shm"] {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        }
    }

    private func createSchema() {
        exec("""
        CREATE TABLE IF NOT EXISTS items (
            id           TEXT PRIMARY KEY,
            content      BLOB NOT NULL,
            content_hash TEXT NOT NULL,
            copied_at    REAL NOT NULL,
            pinned_at    REAL,
            byte_size    INTEGER NOT NULL
        );
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_items_copied ON items(copied_at DESC);")
        exec("CREATE INDEX IF NOT EXISTS idx_items_pinned ON items(pinned_at DESC);")
        exec("CREATE INDEX IF NOT EXISTS idx_items_hash ON items(content_hash);")
    }

    /// Converte o banco da versão anterior — `content TEXT` em claro — para o
    /// formato cifrado, uma única vez.
    ///
    /// Recria a tabela em vez de atualizar linha a linha porque o `VACUUM` no
    /// fim é o que efetivamente apaga o texto em claro do arquivo: com
    /// `secure_delete` ligado, as páginas da tabela antiga saem zeradas.
    /// `false` quando a migração foi desfeita — aí o chamador **não** marca a
    /// versão do schema, e a próxima abertura tenta de novo.
    private func migrateLegacy() -> Bool {
        let expected = totalCount()
        Log.info("migrando histórico para o formato cifrado: \(expected) itens")

        // Tudo numa transação, e a tabela antiga só cai depois de a contagem
        // bater. A migração renomeia a original para copiar dela — se ela
        // enxergasse menos linhas do que existem (WAL não recuperado, leitura
        // parcial), soltar o DROP apagaria o histórico do usuário. Rollback
        // deixa `user_version` em 0 e a próxima abertura tenta de novo.
        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            Log.error("migração adiada: não foi possível abrir transação")
            return false
        }

        // Índices acompanham a tabela no RENAME e manteriam os nomes ocupados.
        exec("DROP INDEX IF EXISTS idx_items_copied;")
        exec("DROP INDEX IF EXISTS idx_items_pinned;")
        exec("DROP INDEX IF EXISTS idx_items_hash;")
        exec("ALTER TABLE items RENAME TO items_legacy;")
        createSchema()

        var migrated = 0
        if let stmt = prepare("SELECT id, content, copied_at, pinned_at FROM items_legacy;") {
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let idText = sqlite3_column_text(stmt, 0),
                      let id = UUID(uuidString: String(cString: idText)),
                      let contentText = sqlite3_column_text(stmt, 1) else { continue }
                let pinnedAt: Date? = sqlite3_column_type(stmt, 3) == SQLITE_NULL
                    ? nil
                    : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
                insert(ClipboardItem(
                    id: id,
                    content: String(cString: contentText),
                    copiedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                    pinnedAt: pinnedAt
                ))
                migrated += 1
            }
            sqlite3_finalize(stmt)
        }

        guard migrated == expected, totalCount() == expected else {
            exec("ROLLBACK;")
            Log.error("migração desfeita: \(migrated) de \(expected) itens copiados; histórico intacto")
            return false
        }

        exec("DROP TABLE items_legacy;")
        guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
            exec("ROLLBACK;")
            Log.error("migração desfeita ao confirmar; histórico intacto")
            return false
        }

        purge()
        Log.info("migração concluída: \(migrated) itens cifrados")
        return true
    }

    // MARK: - HistoryStorage

    func insert(_ item: ClipboardItem) {
        guard let vault, let sealed = vault.seal(item.content) else { return }
        let fingerprint = vault.fingerprint(item.content)

        // Deduplicação **só pelo HMAC**: o AES-GCM usa nonce novo a cada escrita,
        // então dois blobs do mesmo texto nunca são iguais byte a byte — a
        // comparação de conteúdo que existia aqui não casaria mais nunca.
        if let stmt = prepare("DELETE FROM items WHERE content_hash = ?1 AND pinned_at IS NULL;") {
            bind(stmt, 1, fingerprint)
            step(stmt, "dedup")
        }
        guard let stmt = prepare("""
            INSERT OR REPLACE INTO items (id, content, content_hash, copied_at, pinned_at, byte_size)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6);
            """) else { return }
        bind(stmt, 1, item.id.uuidString)
        bind(stmt, 2, sealed)
        bind(stmt, 3, fingerprint)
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
        // Excluir uma credencial precisa apagá-la de fato, não só na próxima
        // vez que o SQLite resolver fazer checkpoint sozinho.
        checkpoint()
    }

    func recent(limit: Int) -> [ClipboardItem] {
        query("SELECT \(Self.columns) FROM items WHERE pinned_at IS NULL ORDER BY copied_at DESC LIMIT ?1;") {
            sqlite3_bind_int($0, 1, Int32(limit))
        }
    }

    func pinned() -> [ClipboardItem] {
        query("SELECT \(Self.columns) FROM items WHERE pinned_at IS NOT NULL ORDER BY pinned_at DESC;")
    }

    /// Teto de linhas decifradas por busca. Cobre folgado o maior histórico que
    /// a retenção permite (200 não fixados + fixados).
    private static let searchWindow = 1000

    /// Conteúdo cifrado não tem `LIKE`: lemos uma janela ordenada, deciframos e
    /// filtramos em memória.
    ///
    /// Isto quebra a antiga invariante “a UI nunca carrega a base inteira” — e é
    /// aceitável porque a base **não é grande por construção**: `Retention`
    /// limita o histórico a ~2 MB e 200 itens. Decifrar essa janela custa poucos
    /// milissegundos; o `LIMIT` continua existindo, só que aplicado depois do
    /// filtro em vez de dentro do SQL.
    func search(_ queryText: String, limit: Int) -> [ClipboardItem] {
        guard !queryText.isEmpty else { return recent(limit: limit) }
        let window = query("""
            SELECT \(Self.columns) FROM items
            ORDER BY (pinned_at IS NOT NULL) DESC, copied_at DESC
            LIMIT ?1;
            """) { stmt in
            sqlite3_bind_int(stmt, 1, Int32(Self.searchWindow))
        }
        return Array(
            window
                .filter { $0.content.localizedCaseInsensitiveContains(queryText) }
                .prefix(limit)
        )
    }

    func unpinnedCount() -> Int {
        guard let stmt = prepare("SELECT COUNT(*) FROM items WHERE pinned_at IS NULL;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    func clearUnpinned() {
        exec("DELETE FROM items WHERE pinned_at IS NULL;")
        purge()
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

    // MARK: - Troca de chave

    struct ReencryptionResult {
        let migrated: Int
        /// Itens que a chave atual já não conseguia abrir e ficaram para trás.
        let dropped: Int
    }

    /// Reescreve todo o histórico com uma chave nova. `nil` em caso de falha,
    /// e aí **nada** mudou: a base continua legível com a chave antiga.
    ///
    /// Tudo acontece numa transação e a troca de `vault` só é adotada no fim.
    /// Uma falha no meio aqui não é um item perdido — é o histórico inteiro
    /// virando ruído, então o caminho de erro importa mais que o de sucesso.
    func reencrypt(to newVault: SecretVault) -> ReencryptionResult? {
        guard isReady, let oldVault = vault else { return nil }

        // Decifra tudo com a chave antiga antes de escrever qualquer coisa.
        let items = query("SELECT \(Self.columns) FROM items;")
        let total = totalCount()
        let dropped = max(0, total - items.count)
        if dropped > 0 {
            Log.error("\(dropped) itens ilegíveis com a chave atual serão descartados na troca")
        }

        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else {
            Log.error("troca de chave: não foi possível abrir transação")
            return nil
        }

        vault = newVault
        exec("DELETE FROM items;")
        for item in items { insert(item) }

        // Confere antes de confirmar: se a contagem não bater, a escrita falhou
        // em algum ponto e desfazer ainda é possível.
        guard totalCount() == items.count,
              sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
            exec("ROLLBACK;")
            vault = oldVault
            Log.error("troca de chave desfeita: a base continua com a chave anterior")
            return nil
        }

        purge()
        Log.info("histórico reencriptado: \(items.count) itens")
        return ReencryptionResult(migrated: items.count, dropped: dropped)
    }

    private func totalCount() -> Int {
        guard let stmt = prepare("SELECT COUNT(*) FROM items;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    /// Bytes ocupados pelos itens não fixados — exibido nas preferências.
    /// Continua sendo o tamanho do texto original, não o do blob cifrado: é o
    /// número que a retenção controla e o que faz sentido para o usuário.
    func unpinnedBytes() -> Int {
        guard let stmt = prepare("SELECT COALESCE(SUM(byte_size), 0) FROM items WHERE pinned_at IS NULL;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : 0
    }

    // MARK: - Helpers

    private static let columns = "id, content, copied_at, pinned_at, byte_size"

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
        guard let vault,
              let idText = sqlite3_column_text(stmt, 0),
              let id = UUID(uuidString: String(cString: idText)),
              let blob = sqlite3_column_blob(stmt, 1) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, 1))
        guard count > 0, let content = vault.open(Data(bytes: blob, count: count)) else { return nil }

        let pinnedAt: Date? = sqlite3_column_type(stmt, 3) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))
        return ClipboardItem(
            id: id,
            content: content,
            copiedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
            pinnedAt: pinnedAt
        )
    }

    private func userVersion() -> Int {
        guard let stmt = prepare("PRAGMA user_version;") else { return 0 }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int(stmt, 0)) : 0
    }

    private func tableExists(_ name: String) -> Bool {
        guard let stmt = prepare("SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?1;") else { return false }
        defer { sqlite3_finalize(stmt) }
        bind(stmt, 1, name)
        return sqlite3_step(stmt) == SQLITE_ROW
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

    private func bind(_ stmt: OpaquePointer, _ index: Int32, _ value: Data) {
        _ = value.withUnsafeBytes { buffer in
            sqlite3_bind_blob(stmt, index, buffer.baseAddress, Int32(buffer.count), SQLITE_TRANSIENT)
        }
    }

    private func exec(_ sql: String) {
        guard let db else { return }
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    /// Compacta o arquivo e devolve o WAL ao arquivo principal, truncando-o.
    ///
    /// `secure_delete` zera a página apagada **na escrita**, e em modo WAL essa
    /// escrita vai para o `-wal` — o `.sqlite` continua com a página antiga até
    /// alguém fazer checkpoint. Sem o par `VACUUM` + `wal_checkpoint(TRUNCATE)`,
    /// o texto em claro de antes da migração seguia legível dentro do arquivo,
    /// que é exatamente o que a migração existe para eliminar.
    private func purge() {
        exec("VACUUM;")
        checkpoint()
    }

    private func checkpoint() {
        exec("PRAGMA wal_checkpoint(TRUNCATE);")
    }
}
