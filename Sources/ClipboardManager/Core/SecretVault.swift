import CommonCrypto
import CryptoKit
import Foundation
import Security

/// De onde sai a chave-raiz que cifra o histórico.
///
/// O padrão (`automatic`) já é por máquina e aleatório — nenhuma chave vem
/// embutida no app. As outras duas existem para quem quer decidir a própria
/// chave: reproduzi-la em outro Mac, ou amarrar o histórico a um arquivo.
enum KeySource: String, CaseIterable, Identifiable {
    /// Chave aleatória de 256 bits, guardada no Keychain. Nada a lembrar.
    case automatic
    /// Derivada do conteúdo de um arquivo, **relida a cada abertura** e nunca
    /// guardada no Keychain: tire o arquivo do lugar e o histórico fica ilegível.
    case file
    /// Derivada de uma senha por PBKDF2. A chave resultante fica no Keychain
    /// para não exigir digitação a cada início; a senha em si nunca é gravada.
    case passphrase

    var id: String { rawValue }

    var label: String {
        switch self {
        case .automatic: return "Automática"
        case .file: return "Arquivo"
        case .passphrase: return "Senha"
        }
    }

    var explanation: String {
        switch self {
        case .automatic:
            return "Chave aleatória criada nesta máquina e guardada no Keychain. Nada para lembrar — e nada para recuperar se o Keychain se perder."
        case .file:
            return "A chave vem de um arquivo que você escolhe e é relida a cada abertura. Sem o arquivo no lugar, o histórico não abre."
        case .passphrase:
            return "A chave é derivada de uma senha sua. Guarde-a: é o que reproduz o mesmo histórico em outro Mac."
        }
    }
}

enum VaultError: LocalizedError {
    case fileUnreadable(String)
    case fileEmpty
    case passphraseTooShort
    case derivationFailed
    case keychainRefused

    var errorDescription: String? {
        switch self {
        case .fileUnreadable(let path):
            return "Não foi possível ler o arquivo de chave em \(path)."
        case .fileEmpty:
            return "O arquivo de chave está vazio."
        case .passphraseTooShort:
            return "A senha precisa ter pelo menos 8 caracteres."
        case .derivationFailed:
            return "Falha ao derivar a chave a partir da senha."
        case .keychainRefused:
            return "O Keychain recusou guardar a chave."
        }
    }
}

/// Cofre da chave que cifra o histórico em disco.
///
/// A chave-raiz de 256 bits vive no Keychain do login, marcada como
/// `WhenUnlockedThisDeviceOnly`: não sai em backup do Keychain, não sincroniza
/// com o iCloud e só é legível com a sessão destravada.
///
/// Dela derivamos **duas** subchaves por HKDF, para que a mesma chave nunca
/// cifre e autentique ao mesmo tempo:
/// - `contentKey` — AES-GCM sobre o conteúdo de cada item;
/// - `hashKey` — HMAC-SHA256 usado como `content_hash`.
///
/// O hash precisa ser chaveado. O FNV-1a original ficava em claro ao lado do
/// conteúdo cifrado, e para segredo curto (PIN, senha de 8 caracteres) um hash
/// não-criptográfico em claro é força-bruta trivial — cifrar o conteúdo e
/// deixar o hash exposto seria trancar a porta e deixar a chave na fechadura.
/// `Sendable` porque a derivação por senha é cara e roda fora da main thread —
/// o cofre pronto precisa atravessar de volta. Seguro: a classe é `final` e
/// todo o estado é imutável.
final class SecretVault: Sendable {
    private let rootKey: SymmetricKey
    private let contentKey: SymmetricKey
    private let hashKey: SymmetricKey

    /// Interno, e não privado, para que a verificação de armazenamento consiga
    /// montar um cofre com chave descartável — encostar no Keychain real do
    /// usuário a partir de um binário de teste amarraria a chave do app ao
    /// binário errado.
    init(rootKey: SymmetricKey) {
        self.rootKey = rootKey
        // Contextos distintos ⇒ subchaves independentes a partir da mesma raiz.
        self.contentKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey,
            info: Data("fun.zig.ClipboardManager/content-encryption".utf8),
            outputByteCount: 32
        )
        self.hashKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: rootKey,
            info: Data("fun.zig.ClipboardManager/content-hash".utf8),
            outputByteCount: 32
        )
    }

    // MARK: - Cifra

    /// Caixa selada AES-GCM (nonce + texto cifrado + tag, no formato `combined`).
    /// O nonce é novo a cada chamada, então **dois itens de conteúdo idêntico
    /// produzem bytes diferentes** — é por isso que a deduplicação passou a se
    /// apoiar só no `content_hash`, e não na comparação do blob.
    func seal(_ text: String) -> Data? {
        guard let sealed = try? AES.GCM.seal(Data(text.utf8), using: contentKey) else {
            Log.error("falha ao cifrar item do histórico")
            return nil
        }
        return sealed.combined
    }

    func open(_ data: Data) -> String? {
        guard let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: contentKey) else {
            // Acontece se a chave do Keychain foi trocada — a linha antiga é
            // ilegível e será descartada pela retenção. Nunca logamos o dado.
            Log.error("falha ao decifrar item do histórico")
            return nil
        }
        return String(data: plain, encoding: .utf8)
    }

    /// HMAC-SHA256 em hexadecimal — identidade estável do conteúdo, usada para
    /// deduplicar sem nunca comparar texto em claro no SQL.
    func fingerprint(_ text: String) -> String {
        let code = HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: hashKey)
        return code.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Keychain

    private static let service = AppInfo.bundleIdentifier
    private static let account = "history-encryption-key"

    // MARK: - Fontes de chave

    /// Monta o cofre para a configuração atual, na abertura do app.
    ///
    /// `.file` é a única fonte que **não** consulta o Keychain: a chave é
    /// rederivada do arquivo toda vez, que é justamente o que faz o arquivo
    /// valer como condição de acesso.
    static func resolve(source: KeySource, filePath: String, salt: Data) -> SecretVault? {
        switch source {
        case .file:
            guard let key = try? keyFromFile(filePath, salt: salt) else {
                Log.error("arquivo de chave indisponível: o histórico não será aberto")
                return nil
            }
            return SecretVault(rootKey: key)

        case .automatic, .passphrase:
            if let existing = loadKey() { return SecretVault(rootKey: existing) }
            // Sem chave guardada, só a fonte automática consegue se virar
            // sozinha — a senha depende do usuário digitar de novo.
            guard source == .automatic else {
                Log.error("chave derivada de senha não está no Keychain; refaça a configuração")
                return nil
            }
            let fresh = SymmetricKey(size: .bits256)
            guard storeKey(fresh) else {
                Log.error("cofre indisponível: o Keychain recusou guardar a chave do histórico")
                return nil
            }
            Log.info("chave do histórico criada no Keychain")
            return SecretVault(rootKey: fresh)
        }
    }

    /// Monta um cofre a partir do que o usuário acabou de informar, sem tocar
    /// em nada persistido — quem grava é `commit(for:)`, só depois de a
    /// reencriptação dar certo.
    static func prepare(source: KeySource, material: String, salt: Data) throws -> SecretVault {
        switch source {
        case .automatic:
            // Aplicar "Automática" gira a chave: nova aleatória, sempre.
            return SecretVault(rootKey: SymmetricKey(size: .bits256))
        case .file:
            return SecretVault(rootKey: try keyFromFile(material, salt: salt))
        case .passphrase:
            return SecretVault(rootKey: try keyFromPassphrase(material, salt: salt))
        }
    }

    /// Grava (ou remove) a chave no Keychain conforme a fonte escolhida.
    func commit(for source: KeySource) throws {
        switch source {
        case .automatic, .passphrase:
            guard Self.storeKey(rootKey) else { throw VaultError.keychainRefused }
        case .file:
            // Guardar aqui anularia a proteção: bastaria o Keychain para abrir
            // o histórico, com ou sem o arquivo.
            Self.deleteKey()
        }
    }

    private static func keyFromFile(_ path: String, salt: Data) throws -> SymmetricKey {
        guard !path.isEmpty,
              let handle = FileHandle(forReadingAtPath: path) else {
            throw VaultError.fileUnreadable(path)
        }
        defer { try? handle.close() }
        // 1 MB basta: o que importa é o material ser estável, não ser grande.
        guard let material = try? handle.read(upToCount: 1_048_576), !material.isEmpty else {
            throw VaultError.fileEmpty
        }
        return HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: material),
            salt: salt,
            info: Data("\(AppInfo.bundleIdentifier)/key-file".utf8),
            outputByteCount: 32
        )
    }

    /// PBKDF2-HMAC-SHA256. Senha é material de baixa entropia — HKDF sozinho
    /// não serviria aqui, porque não tem fator de trabalho contra força bruta.
    private static func keyFromPassphrase(_ passphrase: String, salt: Data) throws -> SymmetricKey {
        guard passphrase.count >= 8 else { throw VaultError.passphraseTooShort }

        let password = Array(passphrase.utf8)
        let saltBytes = Array(salt)
        var derived = [UInt8](repeating: 0, count: 32)

        let status = password.withUnsafeBufferPointer { passwordBuffer in
            passwordBuffer.baseAddress!.withMemoryRebound(to: CChar.self, capacity: password.count) { passwordChars in
                saltBytes.withUnsafeBufferPointer { saltBuffer in
                    derived.withUnsafeMutableBufferPointer { output in
                        CCKeyDerivationPBKDF(
                            CCPBKDFAlgorithm(kCCPBKDF2),
                            passwordChars, password.count,
                            saltBuffer.baseAddress, saltBytes.count,
                            CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                            UInt32(passphraseIterations),
                            output.baseAddress, 32
                        )
                    }
                }
            }
        }
        guard status == kCCSuccess else { throw VaultError.derivationFailed }
        return SymmetricKey(data: Data(derived))
    }

    /// Só roda quando o usuário troca a chave, então pode ser caro de propósito.
    private static let passphraseIterations = 210_000

    private static func loadKey() -> SymmetricKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else {
            if status != errSecItemNotFound {
                Log.error("leitura da chave no Keychain falhou (status \(status))")
            }
            return nil
        }
        return SymmetricKey(data: data)
    }

    private static func deleteKey() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func storeKey(_ key: SymmetricKey) -> Bool {
        deleteKey()   // SecItemAdd não sobrescreve; trocar de chave exige apagar antes.
        let raw = key.withUnsafeBytes { Data($0) }
        let attributes: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecValueData as String: raw,
            // Nunca sincroniza, nunca sai em backup do Keychain, exige sessão
            // destravada. O histórico é local por definição.
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecAttrSynchronizable as String: false
        ]
        let status = SecItemAdd(attributes as CFDictionary, nil)
        guard status == errSecSuccess else {
            Log.error("gravação da chave no Keychain falhou (status \(status))")
            return false
        }
        return true
    }
}
