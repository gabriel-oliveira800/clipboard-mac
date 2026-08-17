import Foundation

/// Um registro do histórico. Imutável exceto pelo estado de fixação.
///
/// O modelo é deliberadamente livre de AppKit/SwiftUI: a camada Core não conhece
/// a plataforma, o que mantém a porta para outros sistemas aberta.
struct ClipboardItem: Identifiable, Hashable {
    let id: UUID
    let content: String
    /// Hash do conteúdo para deduplicação **em memória**, sem comparar strings
    /// longas. Não vai para o disco: o SQLite guarda um HMAC chaveado, gerado
    /// pelo `SecretVault` (ver `SQLiteStorage.insert`).
    let contentHash: String
    let copiedAt: Date
    /// Data/hora em que o item foi fixado. `nil` = não fixado.
    var pinnedAt: Date?
    /// Tamanho em bytes (UTF-8) usado pelas regras de retenção por tamanho.
    let byteSize: Int
    /// Classificação de credencial, resolvida **uma vez na criação**.
    ///
    /// Calcular sob demanda seria mais barato de escrever e caro de rodar: a
    /// lista relê `secret` a cada redesenho de linha, e o detector varre até
    /// 4 KB por item.
    let secret: SecretDetection?

    var isPinned: Bool { pinnedAt != nil }
    var isSecret: Bool { secret != nil }

    init(id: UUID = UUID(), content: String, copiedAt: Date = Date(), pinnedAt: Date? = nil) {
        self.id = id
        self.content = content
        self.contentHash = ClipboardItem.hash(of: content)
        self.copiedAt = copiedAt
        self.pinnedAt = pinnedAt
        self.byteSize = content.utf8.count
        self.secret = SecretDetector.detect(in: content)
    }

    static func hash(of content: String) -> String {
        var hasher = FNV1a()
        hasher.combine(content)
        return String(hasher.value, radix: 16)
    }

    // MARK: - Apresentação

    /// Prévia com o olho fechado. Para credencial, mantém o prefixo público,
    /// que já a identifica (`glpat-••••`) sem revelar nada; para o resto, só
    /// bolinhas — qualquer item pode ser ocultado, não só os segredos.
    ///
    /// A quantidade de bolinhas é **fixa** de propósito: proporcional ao
    /// tamanho real, ela entregaria o comprimento do segredo de graça.
    var maskedPreview: String {
        let dots = String(repeating: "•", count: 12)
        guard let hint = secret?.hint, !hint.isEmpty else { return dots }
        return hint + dots
    }

    /// Texto de uma linha para a lista (sem quebras, sem indentação sobrando).
    var preview: String {
        let flattened = content
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
            .joined(separator: " ⏎ ")
        return String(flattened.prefix(240))
    }

    var lineCount: Int {
        content.reduce(into: 1) { count, ch in if ch.isNewline { count += 1 } }
    }

    var kind: ItemKind { ItemKind.detect(in: content) }
}

/// Classificação leve do conteúdo — só para dar ícone e cor à linha.
enum ItemKind: String {
    case url, email, code, color, number, filePath, multiline, text

    var symbol: String {
        switch self {
        case .url: return "link"
        case .email: return "envelope"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .color: return "paintpalette"
        case .number: return "number"
        case .filePath: return "folder"
        case .multiline: return "text.alignleft"
        case .text: return "textformat"
        }
    }

    var label: String {
        switch self {
        case .url: return "Link"
        case .email: return "E-mail"
        case .code: return "Código"
        case .color: return "Cor"
        case .number: return "Número"
        case .filePath: return "Caminho"
        case .multiline: return "Texto"
        case .text: return "Texto"
        }
    }

    static func detect(in content: String) -> ItemKind {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .text }
        let isSingleLine = !trimmed.contains(where: \.isNewline)

        if isSingleLine {
            let lower = trimmed.lowercased()
            if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("www.") {
                return .url
            }
            if trimmed.count <= 254, !trimmed.contains(" "),
               trimmed.contains("@"), trimmed.contains("."),
               trimmed.first != "@", trimmed.last != "@" {
                return .email
            }
            if isHexColor(trimmed) { return .color }
            if trimmed.count <= 40, Double(trimmed.replacingOccurrences(of: ",", with: ".")) != nil {
                return .number
            }
            if (trimmed.hasPrefix("/") || trimmed.hasPrefix("~/")) && !trimmed.contains(" ") && trimmed.contains("/") {
                return .filePath
            }
        }

        if looksLikeCode(trimmed) { return .code }
        return isSingleLine ? .text : .multiline
    }

    private static func isHexColor(_ s: String) -> Bool {
        guard s.hasPrefix("#") else { return false }
        let hex = s.dropFirst()
        guard [3, 4, 6, 8].contains(hex.count) else { return false }
        return hex.allSatisfy(\.isHexDigit)
    }

    private static let codeTokens = [
        "func ", "class ", "struct ", "import ", "const ", "let ", "var ", "def ", "return ",
        "SELECT ", "select ", "INSERT ", "UPDATE ", "DELETE ", "FROM ", "WHERE ",
        "=>", "->", "{", "};", "</", "/>", "()", "#include", "public ", "private "
    ]

    private static func looksLikeCode(_ s: String) -> Bool {
        let sample = String(s.prefix(400))
        let hits = codeTokens.reduce(into: 0) { $0 += sample.contains($1) ? 1 : 0 }
        return hits >= 2
    }
}

/// FNV-1a de 64 bits — suficiente para deduplicação local e sem dependências.
private struct FNV1a {
    private(set) var value: UInt64 = 0xcbf2_9ce4_8422_2325

    mutating func combine(_ string: String) {
        for byte in string.utf8 {
            value ^= UInt64(byte)
            value = value &* 0x100_0000_01b3
        }
    }
}
