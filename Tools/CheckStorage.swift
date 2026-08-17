import CryptoKit
import Foundation
import SQLite3

/// Verificação da camada de armazenamento cifrado: round-trip da cifra,
/// migração do formato antigo em texto puro, e troca de chave.
///
/// Nunca imprime conteúdo de item — só contagens e veredictos. O teste central
/// não é "consigo ler de volta", é **procurar o texto em claro nos bytes crus**
/// do `.sqlite` e do `-wal` e não achar.
///
///     swiftc -O Sources/ClipboardManager/Core/{SQLiteStorage,SecretVault,SecretDetector,ClipboardItem,HistoryStorage}.swift \
///            Sources/ClipboardManager/Support/Log.swift Tools/CheckStorage.swift \
///            -o /tmp/checkstorage && /tmp/checkstorage
///
/// Com `--banco-real`, roda a migração também contra uma **cópia** do histórico
/// local, que é o único jeito de saber que ela aguenta dados de verdade.
@main
struct CheckStorage {
    static func main() {
        let includeRealDatabase = CommandLine.arguments.contains("--banco-real")
        let scratch = FileManager.default.temporaryDirectory
            .appendingPathComponent("clipboard-checkstorage", isDirectory: true)
        try? FileManager.default.removeItem(at: scratch)
        try! FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)

        let vault = SecretVault(rootKey: SymmetricKey(size: .bits256))
        var failures = 0

        func check(_ label: String, _ condition: Bool) {
            print(condition ? "  ✓ \(label)" : "  ✗ FALHOU: \(label)")
            if !condition { failures += 1 }
        }

        /// Procura uma sequência de bytes no arquivo bruto — é assim que se
        /// prova que o texto em claro realmente saiu do disco.
        func fileContains(_ url: URL, _ needle: String) -> Bool {
            guard let data = try? Data(contentsOf: url) else { return false }
            return data.range(of: Data(needle.utf8)) != nil
        }

        /// Base no formato antigo: `user_version` ainda em 0.
        func isLegacyFormat(_ url: URL) -> Bool {
            var db: OpaquePointer?
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return false }
            defer { sqlite3_close_v2(db) }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW && sqlite3_column_int(stmt, 0) == 0
        }

        func rawRowCount(_ url: URL) -> Int {
            var db: OpaquePointer?
            guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return -1 }
            defer { sqlite3_close_v2(db) }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM items;", -1, &stmt, nil) == SQLITE_OK else { return -1 }
            defer { sqlite3_finalize(stmt) }
            return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : -1
        }

        // ─────────────────────────────────────────────────────────────
        print("── A. banco novo, ciclo completo ──")

        let dbA = scratch.appendingPathComponent("a.sqlite")
        do {
            let store = SQLiteStorage(url: dbA, vault: vault)
            check("cofre pronto", store.isReady)

            let secreto = "glpat-ABC123defGHI456jklMNO"
            store.insert(ClipboardItem(content: "primeiro texto comum"))
            store.insert(ClipboardItem(content: secreto))
            store.insert(ClipboardItem(content: "SELECT * FROM pedidos WHERE total > 100"))

            let recent = store.recent(limit: 10)
            check("três itens gravados", recent.count == 3)
            check("round-trip da cifra preserva o conteúdo", recent.contains { $0.content == secreto })
            check("detector marcou o token como segredo", recent.first { $0.content == secreto }?.isSecret == true)
            check("texto comum não foi marcado", recent.first { $0.content == "primeiro texto comum" }?.isSecret == false)

            // O teste que importa: o conteúdo não existe em claro no arquivo.
            check("token NÃO aparece em claro no .sqlite", !fileContains(dbA, secreto))
            check("texto comum NÃO aparece em claro no .sqlite", !fileContains(dbA, "primeiro texto comum"))
            check("token NÃO aparece em claro no -wal",
                  !fileContains(URL(fileURLWithPath: dbA.path + "-wal"), secreto))

            // Deduplicação agora se apoia só no HMAC (o blob muda a cada nonce).
            store.insert(ClipboardItem(content: "duplicado"))
            store.insert(ClipboardItem(content: "duplicado"))
            let afterDup = store.recent(limit: 20)
            check("dedup por HMAC deixa uma cópia só", afterDup.count { $0.content == "duplicado" } == 1)

            // Busca em memória.
            check("busca acha por substring", store.search("pedidos", limit: 10).count == 1)
            check("busca é case-insensitive", store.search("PEDIDOS", limit: 10).count == 1)
            check("busca acha dentro do segredo", store.search("glpat", limit: 10).count == 1)
            check("busca respeita o limite", store.search("o", limit: 2).count <= 2)
            check("busca sem resultado devolve vazio", store.search("zzzznadaaqui", limit: 10).isEmpty)

            // Fixar / retenção.
            var pinnedItem = ClipboardItem(content: "item fixado importante")
            pinnedItem.pinnedAt = Date()
            store.insert(pinnedItem)
            check("fixado é lido de volta", store.pinned().count == 1)

            store.enforceRetention(remember: 2, maxAgeDays: 30, maxBytes: 2 * 1024 * 1024)
            check("retenção corta não fixados", store.recent(limit: 50).count == 2)
            check("retenção não toca em fixado", store.pinned().count == 1)

            store.clearUnpinned()
            check("limpar preserva fixado", store.recent(limit: 50).isEmpty && store.pinned().count == 1)
        }

        // ─────────────────────────────────────────────────────────────
        print("\n── B. migração de banco legado sintético ──")

        let dbB = scratch.appendingPathComponent("b.sqlite")
        let marker = "glpat-LegadoEmClaro987xyzAb"
        do {
            // Reproduz exatamente o schema da versão anterior do app.
            var db: OpaquePointer?
            sqlite3_open_v2(dbB.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
            sqlite3_exec(db, """
                CREATE TABLE items (
                    id TEXT PRIMARY KEY, content TEXT NOT NULL, content_hash TEXT NOT NULL,
                    copied_at REAL NOT NULL, pinned_at REAL, byte_size INTEGER NOT NULL
                );
                CREATE INDEX idx_items_copied ON items(copied_at DESC);
                CREATE INDEX idx_items_pinned ON items(pinned_at DESC);
                CREATE INDEX idx_items_hash ON items(content_hash);
                """, nil, nil, nil)
            let now = Date().timeIntervalSince1970
            for (index, text) in ["nota antiga um", marker, "nota antiga três"].enumerated() {
                let pinned = index == 2 ? "\(now)" : "NULL"
                sqlite3_exec(db, """
                    INSERT INTO items VALUES ('\(UUID().uuidString)', '\(text)', 'fnv\(index)',
                                              \(now - Double(index)), \(pinned), \(text.utf8.count));
                    """, nil, nil, nil)
            }
            sqlite3_close_v2(db)

            check("fixture legada tem o texto em claro", fileContains(dbB, marker))
            check("fixture legada tem 3 linhas", rawRowCount(dbB) == 3)

            let store = SQLiteStorage(url: dbB, vault: vault)
            let migrated = store.recent(limit: 50) + store.pinned()
            check("os 3 itens sobreviveram à migração", migrated.count == 3)
            check("conteúdo legível depois de migrar", migrated.contains { $0.content == marker })
            check("estado de fixação preservado", store.pinned().count == 1)
            check("segredo legado foi reclassificado", migrated.first { $0.content == marker }?.isSecret == true)
            check("texto em claro SUMIU do arquivo", !fileContains(dbB, marker))
            check("texto em claro SUMIU do -wal",
                  !fileContains(URL(fileURLWithPath: dbB.path + "-wal"), marker))
            check("tabela legada foi removida", !fileContains(dbB, "items_legacy"))

            // Segunda abertura não pode migrar de novo nem duplicar.
            let reopened = SQLiteStorage(url: dbB, vault: vault)
            check("reabrir não duplica (migração roda uma vez)",
                  reopened.recent(limit: 50).count + reopened.pinned().count == 3)
        }

        // ─────────────────────────────────────────────────────────────
        print("\n── C. migração do banco real do usuário (cópia) ──")

        let realDB = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/fun.zig.ClipboardManager/history.sqlite")

        if includeRealDatabase, FileManager.default.fileExists(atPath: realDB.path) {
            let dbC = scratch.appendingPathComponent("c.sqlite")
            // Copia `.sqlite` e `-wal`, **nunca** o `-shm`: ele é memória
            // compartilhada do processo que abriu o banco e, se vier obsoleto,
            // atrapalha a recuperação do WAL na cópia. O SQLite recria o dele.
            for suffix in ["", "-wal"] {
                let from = URL(fileURLWithPath: realDB.path + suffix)
                guard FileManager.default.fileExists(atPath: from.path) else { continue }
                try? FileManager.default.copyItem(at: from, to: URL(fileURLWithPath: dbC.path + suffix))
            }

            // Esta seção só faz sentido contra uma base **anterior** à cifra.
            // Depois de o app rodar uma vez, o histórico já está migrado e a
            // chave é a do Keychain do usuário — que este binário não usa de
            // propósito, para não amarrar a chave real a um executável de teste.
            if !isLegacyFormat(dbC) {
                // Nunca `exit` aqui: encerrar o processo levaria embora as
                // seções seguintes, e uma suíte que sai antes do fim aparenta
                // ter coberto tudo.
                print("  · pulado: o histórico local já está no formato cifrado")
                print("    (só migra uma vez; para exercitar de novo, use uma cópia antiga)")
            } else {

            let before = rawRowCount(dbC)
            print("  · \(before) itens no banco real (conteúdo nunca é impresso)")

            // Amostra um conteúdo real só para confirmar depois que ele saiu do disco.
            var sample: String?
            var probe: OpaquePointer?
            if sqlite3_open_v2(dbC.path, &probe, SQLITE_OPEN_READONLY, nil) == SQLITE_OK {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(probe, "SELECT content FROM items WHERE length(content) > 12 LIMIT 1;", -1, &stmt, nil) == SQLITE_OK,
                   sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) {
                    sample = String(cString: text)
                }
                sqlite3_finalize(stmt)
            }
            sqlite3_close_v2(probe)

            let store = SQLiteStorage(url: dbC, vault: vault)
            let after = store.recent(limit: 10_000).count + store.pinned().count
            check("nenhum item perdido na migração (\(before) → \(after))", before == after)
            if let sample {
                check("amostra real legível depois de migrar",
                      store.search(String(sample.prefix(12)), limit: 5).contains { $0.content == sample })
                check("amostra real SUMIU em claro do arquivo", !fileContains(dbC, sample))
                check("amostra real SUMIU em claro do -wal",
                      !fileContains(URL(fileURLWithPath: dbC.path + "-wal"), sample))
            }
            let secrets = (store.recent(limit: 10_000) + store.pinned()).count(where: \.isSecret)
            print("  · \(secrets) de \(after) itens classificados como credencial")
            }
        } else {
            print("  · pulado (use --banco-real para incluir a base local)")
        }

        // ─────────────────────────────────────────────────────────────
        print("\n── D. troca de chave ──")

        let dbD = scratch.appendingPathComponent("d.sqlite")
        let salt = Data((0..<32).map { UInt8($0) })
        do {
            let v1 = SecretVault(rootKey: SymmetricKey(size: .bits256))
            let store = SQLiteStorage(url: dbD, vault: v1)
            for index in 1...5 { store.insert(ClipboardItem(content: "item número \(index)")) }
            store.insert(ClipboardItem(content: "glpat-ABC123defGHI456jklMNO"))
            check("6 itens antes da troca", store.recent(limit: 50).count == 6)

            let keyFile = scratch.appendingPathComponent("chave.bin")
            try! Data("material-de-chave-do-usuario".utf8).write(to: keyFile)
            let v2 = try! SecretVault.prepare(source: .file, material: keyFile.path, salt: salt)

            let result = store.reencrypt(to: v2)
            check("reencriptação reportou 6 migrados, 0 descartados",
                  result?.migrated == 6 && result?.dropped == 0)
            check("todos os itens continuam legíveis", store.recent(limit: 50).count == 6)
            check("conteúdo preservado na troca", store.recent(limit: 50).contains { $0.content == "item número 3" })
            check("credencial continua classificada", store.recent(limit: 50).count(where: \.isSecret) == 1)

            check("chave antiga não lê mais nada",
                  SQLiteStorage(url: dbD, vault: v1).recent(limit: 50).isEmpty)

            let sameFileAgain = try! SecretVault.prepare(source: .file, material: keyFile.path, salt: salt)
            check("rederivar do mesmo arquivo reabre o histórico",
                  SQLiteStorage(url: dbD, vault: sameFileAgain).recent(limit: 50).count == 6)

            let otherFile = scratch.appendingPathComponent("outra.bin")
            try! Data("outro material qualquer".utf8).write(to: otherFile)
            let fromOtherFile = try! SecretVault.prepare(source: .file, material: otherFile.path, salt: salt)
            check("arquivo diferente não abre",
                  SQLiteStorage(url: dbD, vault: fromOtherFile).recent(limit: 50).isEmpty)

            let byPassphrase = try! SecretVault.prepare(source: .passphrase, material: "senha-bem-longa", salt: salt)
            check("troca de arquivo para senha funciona", store.reencrypt(to: byPassphrase)?.migrated == 6)

            let samePassphrase = try! SecretVault.prepare(source: .passphrase, material: "senha-bem-longa", salt: salt)
            check("mesma senha reabre o histórico",
                  SQLiteStorage(url: dbD, vault: samePassphrase).recent(limit: 50).count == 6)

            let wrongPassphrase = try! SecretVault.prepare(source: .passphrase, material: "senha-errada-xyz", salt: salt)
            check("senha errada não abre",
                  SQLiteStorage(url: dbD, vault: wrongPassphrase).recent(limit: 50).isEmpty)

            let otherSalt = Data((0..<32).map { UInt8(255 - $0) })
            let sameSecretOtherSalt = try! SecretVault.prepare(source: .passphrase, material: "senha-bem-longa", salt: otherSalt)
            check("sal diferente separa instalações",
                  SQLiteStorage(url: dbD, vault: sameSecretOtherSalt).recent(limit: 50).isEmpty)

            var rejectedShort = false
            do { _ = try SecretVault.prepare(source: .passphrase, material: "curta", salt: salt) }
            catch { rejectedShort = true }
            check("senha com menos de 8 caracteres é recusada", rejectedShort)

            var rejectedMissing = false
            do { _ = try SecretVault.prepare(source: .file, material: "/caminho/que/nao/existe", salt: salt) }
            catch { rejectedMissing = true }
            check("arquivo inexistente é recusado", rejectedMissing)

            var rejectedEmpty = false
            let emptyFile = scratch.appendingPathComponent("vazio.bin")
            try! Data().write(to: emptyFile)
            do { _ = try SecretVault.prepare(source: .file, material: emptyFile.path, salt: salt) }
            catch { rejectedEmpty = true }
            check("arquivo vazio é recusado", rejectedEmpty)

            let rotated = try! SecretVault.prepare(source: .automatic, material: "", salt: salt)
            let rotatedAgain = try! SecretVault.prepare(source: .automatic, material: "", salt: salt)
            check("automática sorteia chave nova a cada aplicação",
                  rotated.fingerprint("x") != rotatedAgain.fingerprint("x"))
        }

        try? FileManager.default.removeItem(at: scratch)
        print("\n\(failures == 0 ? "tudo verde" : "\(failures) falha(s)")")
        exit(failures == 0 ? 0 : 1)
    }
}
