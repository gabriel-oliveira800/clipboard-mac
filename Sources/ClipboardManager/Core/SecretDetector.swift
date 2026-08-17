import Foundation

/// O que o detector concluiu sobre um conteúdo copiado.
///
/// `hint` é o único pedaço que continua visível com o item mascarado. O prefixo
/// de um token é público por natureza (`glpat-`, `sk-ant-`, `AKIA`) — mostrá-lo
/// não revela nada e é o que deixa reconhecer *qual* credencial é aquela sem
/// precisar abrir o olho.
struct SecretDetection: Hashable {
    let label: String
    let hint: String
}

/// Classificação de credencial.
///
/// Vive separado de `ItemKind` de propósito: `ItemKind` é cosmético (escolhe
/// ícone e cor), isto é **política de segurança** — decide o que a tela esconde.
/// Misturar os dois faria uma mudança de estilo virar uma mudança de exposição.
///
/// Regra de falha: na dúvida, marcar como segredo. Falso positivo custa um
/// clique no olho; falso negativo deixa um token legível num screen share.
enum SecretDetector {
    /// Só os primeiros 4 KB entram na análise. As marcas que procuramos ficam no
    /// começo (cabeçalho PEM, primeiras linhas de um `.env`) e a captura aceita
    /// itens de até 512 KB (`Retention.maxItemBytes`) — varrer tudo a cada carga
    /// de lista sairia caro sem achar mais nada.
    private static let sampleLimit = 4096

    static func detect(in content: String) -> SecretDetection? {
        let sample = String(content.prefix(sampleLimit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return nil }

        // Estes três independem de formato. `CHAVE=valor` sem espaço nenhum é
        // uma linha de `.env` tanto quanto o arquivo inteiro — roteá-los pelo
        // "tem espaço?" deixava `client_secret=GOCSPX-…` passar batido.
        if let match = privateKeyDetection(sample) { return match }
        if let match = assignmentDetection(sample) { return match }

        return sample.contains(where: \.isWhitespace)
            ? embeddedTokenDetection(sample)
            : tokenDetection(sample)
    }

    // MARK: - Token isolado

    /// O caso mais comum: ⌘C em cima da credencial e nada mais.
    private static func tokenDetection(_ token: String) -> SecretDetection? {
        if let match = prefixDetection(token) { return match }
        if let match = jwtDetection(token) { return match }
        if let match = uriCredentialDetection(token) { return match }
        if let match = entropyDetection(token) { return match }
        return passwordDetection(token)
    }

    private struct Prefix {
        let value: String
        let label: String
        /// Comprimento total mínimo — impede que uma palavra qualquer que
        /// comece igual (“ASIACRYPT…”) seja tratada como credencial.
        let minLength: Int
    }

    /// Prefixos públicos, documentados pelos próprios emissores.
    /// **A ordem importa:** `sk-ant-` e `sk-proj-` precisam vir antes de `sk-`.
    private static let prefixes: [Prefix] = [
        Prefix(value: "github_pat_", label: "Token do GitHub", minLength: 40),
        Prefix(value: "ghp_", label: "Token do GitHub", minLength: 36),
        Prefix(value: "gho_", label: "Token do GitHub", minLength: 36),
        Prefix(value: "ghu_", label: "Token do GitHub", minLength: 36),
        Prefix(value: "ghs_", label: "Token do GitHub", minLength: 36),
        Prefix(value: "ghr_", label: "Token do GitHub", minLength: 36),
        Prefix(value: "glpat-", label: "Token do GitLab", minLength: 26),
        Prefix(value: "glptt-", label: "Token do GitLab", minLength: 26),
        Prefix(value: "gldt-", label: "Token do GitLab", minLength: 24),
        Prefix(value: "AKIA", label: "Chave de acesso AWS", minLength: 20),
        Prefix(value: "ASIA", label: "Chave de acesso AWS", minLength: 20),
        Prefix(value: "xoxb-", label: "Token do Slack", minLength: 24),
        Prefix(value: "xoxp-", label: "Token do Slack", minLength: 24),
        Prefix(value: "xoxa-", label: "Token do Slack", minLength: 24),
        Prefix(value: "xoxs-", label: "Token do Slack", minLength: 24),
        Prefix(value: "xapp-", label: "Token do Slack", minLength: 24),
        Prefix(value: "sk-ant-", label: "Chave da Anthropic", minLength: 40),
        Prefix(value: "sk-proj-", label: "Chave da OpenAI", minLength: 40),
        Prefix(value: "sk-", label: "Chave da OpenAI", minLength: 48),
        Prefix(value: "sk_live_", label: "Chave do Stripe", minLength: 24),
        Prefix(value: "rk_live_", label: "Chave do Stripe", minLength: 24),
        Prefix(value: "whsec_", label: "Segredo de webhook", minLength: 24),
        Prefix(value: "AIza", label: "Chave do Google", minLength: 39),
        Prefix(value: "ya29.", label: "Token OAuth do Google", minLength: 30),
        Prefix(value: "SG.", label: "Chave do SendGrid", minLength: 40),
        Prefix(value: "npm_", label: "Token do npm", minLength: 36),
        Prefix(value: "dop_v1_", label: "Token do DigitalOcean", minLength: 40),
        Prefix(value: "hf_", label: "Token do Hugging Face", minLength: 30),
        Prefix(value: "shpat_", label: "Token do Shopify", minLength: 30),
        Prefix(value: "shpss_", label: "Token do Shopify", minLength: 30),
        Prefix(value: "figd_", label: "Token do Figma", minLength: 30),
        Prefix(value: "pypi-", label: "Token do PyPI", minLength: 40),
        Prefix(value: "lin_api_", label: "Token do Linear", minLength: 30),
        Prefix(value: "sntrys_", label: "Token do Sentry", minLength: 30)
    ]

    private static func prefixDetection(_ token: String) -> SecretDetection? {
        for prefix in prefixes where token.hasPrefix(prefix.value) {
            guard token.count >= prefix.minLength,
                  token.dropFirst(prefix.value.count).allSatisfy(tokenCharacters.contains)
            else { continue }
            return SecretDetection(label: prefix.label, hint: prefix.value)
        }
        return nil
    }

    private static func jwtDetection(_ token: String) -> SecretDetection? {
        guard token.hasPrefix("eyJ") else { return nil }
        let parts = token.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count >= 8, parts[1].count >= 8 else { return nil }
        return SecretDetection(label: "JWT", hint: "eyJ")
    }

    /// `postgres://usuario:senha@host/base` — a senha vai junto na string de
    /// conexão, que é justamente o formato que se copia de um painel.
    private static func uriCredentialDetection(_ token: String) -> SecretDetection? {
        guard let separator = token.range(of: "://") else { return nil }
        let scheme = token[token.startIndex..<separator.lowerBound]
        guard !scheme.isEmpty, scheme.allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) })
        else { return nil }

        // Autoridade = tudo entre "://" e a primeira "/". Precisa ter "user:pass@".
        let rest = token[separator.upperBound...]
        let authority = rest.prefix { $0 != "/" }
        guard let at = authority.lastIndex(of: "@") else { return nil }
        let credentials = authority[authority.startIndex..<at]
        guard let colon = credentials.firstIndex(of: ":"),
              colon > credentials.startIndex,
              credentials.index(after: colon) < credentials.endIndex
        else { return nil }

        return SecretDetection(label: "URL com credencial", hint: "\(scheme)://")
    }

    /// Rede de segurança para o token que nenhum prefixo conhece.
    ///
    /// Sozinha, entropia alta pega UUID, SHA de commit e JS minificado — por
    /// isso ela nunca decide sem os três filtros de forma abaixo.
    private static func entropyDetection(_ token: String) -> SecretDetection? {
        // Curto demais não é credencial; longo demais é arquivo em base64.
        guard (32...200).contains(token.count) else { return nil }
        // Charset de token. Exclui de saída código minificado, que carrega
        // `{ } ( ) ; < >` — o falso positivo mais chato dessa heurística.
        guard token.allSatisfy(tokenCharacters.contains) else { return nil }
        // Mistura obrigatória de caixa e dígito: derruba SHA de commit e UUID,
        // que são hexadecimais de caixa única.
        guard token.contains(where: \.isUppercase),
              token.contains(where: \.isLowercase),
              token.contains(where: \.isNumber)
        else { return nil }
        // Hexadecimal puro satura em 4,0 bits/caractere; exigir mais que isso
        // mantém UUID e digest fora mesmo quando vêm em caixa mista.
        guard shannonEntropy(token) >= 4.2 else { return nil }

        return SecretDetection(label: "Possível credencial", hint: "")
    }

    /// Senha gerada — alfabeto misto **com símbolo**, que o `entropyDetection`
    /// rejeita de propósito para não abraçar código.
    ///
    /// Roda depois dos detectores de URL e caminho, e recusa qualquer coisa com
    /// cara de um dos dois: sem isso, `https://…?a=1&b=2` e
    /// `~/Library/…:algo` cairiam aqui.
    private static func passwordDetection(_ token: String) -> SecretDetection? {
        guard (12...64).contains(token.count) else { return nil }
        guard !token.contains("://"), !token.hasPrefix("/"), !token.hasPrefix("~") else { return nil }
        guard token.contains(where: passwordSymbols.contains) else { return nil }
        guard token.allSatisfy({ tokenCharacters.contains($0) || passwordSymbols.contains($0) })
        else { return nil }
        guard token.contains(where: \.isUppercase),
              token.contains(where: \.isLowercase),
              token.contains(where: \.isNumber)
        else { return nil }
        guard shannonEntropy(token) >= 3.5 else { return nil }

        return SecretDetection(label: "Possível senha", hint: "")
    }

    // MARK: - Conteúdo composto

    /// `CHAVE=valor`, JSON e cabeçalho de autorização — as três formas em que a
    /// credencial vem rotulada pelo próprio texto.
    private static func assignmentDetection(_ text: String) -> SecretDetection? {
        if matches(envAssignment, in: text) {
            return SecretDetection(label: "Variáveis com segredo", hint: "")
        }
        if matches(jsonCredential, in: text) {
            return SecretDetection(label: "JSON com credencial", hint: "")
        }
        if matches(authorizationHeader, in: text) {
            return SecretDetection(label: "Cabeçalho de autorização", hint: "")
        }
        return nil
    }

    /// Texto com espaços: procura um token conhecido embutido (um `curl`
    /// colado inteiro, por exemplo).
    private static func embeddedTokenDetection(_ text: String) -> SecretDetection? {
        // Só prefixo — rodar a heurística de entropia palavra a palavra em
        // prosa daria falso positivo em qualquer texto com uma palavra longa.
        for word in text.split(whereSeparator: { $0.isWhitespace || "\"'`,;".contains($0) }) {
            if let match = prefixDetection(String(word)) { return match }
        }
        return nil
    }

    private static func privateKeyDetection(_ text: String) -> SecretDetection? {
        if text.contains("PRIVATE KEY-----") {
            return SecretDetection(label: "Chave privada", hint: "-----BEGIN")
        }
        if text.contains("PuTTY-User-Key-File") {
            return SecretDetection(label: "Chave privada (PuTTY)", hint: "")
        }
        return nil
    }

    // MARK: - Auxiliares

    /// Alfabeto de token: alfanumérico mais os separadores usados em base64,
    /// base64url e chaves com prefixo.
    private static let tokenCharacters = Set(
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/=_-."
    )

    /// Símbolos que aparecem em senha gerada e **não** no alfabeto de token.
    private static let passwordSymbols = Set("!@#$%^&*()[]{}<>?,;:~|")

    private static let envAssignment = try? NSRegularExpression(
        pattern: #"(?:^|\n)[ \t]*(?:export[ \t]+)?[A-Za-z_][A-Za-z0-9_]*"#
            + #"(?:SECRET|TOKEN|PASSWORD|PASSWD|API_?KEY|PRIVATE_?KEY|ACCESS_?KEY|CREDENTIAL|AUTH)"#
            + #"[A-Za-z0-9_]*[ \t]*=[ \t]*["']?\S+"#,
        options: [.caseInsensitive]
    )

    private static let jsonCredential = try? NSRegularExpression(
        pattern: #""(?:private_key|client_secret|api_?key|password|passwd|secret|token"#
            + #"|access_token|refresh_token|credentials?)"[ \t]*:[ \t]*"[^"]{4,}""#,
        options: [.caseInsensitive]
    )

    private static let authorizationHeader = try? NSRegularExpression(
        pattern: #"authorization[ \t]*:[ \t]*(?:bearer|basic|token)[ \t]+\S{8,}"#,
        options: [.caseInsensitive]
    )

    private static func matches(_ regex: NSRegularExpression?, in text: String) -> Bool {
        guard let regex else { return false }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    private static func shannonEntropy(_ text: String) -> Double {
        var counts: [Character: Int] = [:]
        for character in text { counts[character, default: 0] += 1 }
        let total = Double(text.count)
        return counts.values.reduce(into: 0.0) { entropy, occurrences in
            let probability = Double(occurrences) / total
            entropy -= probability * log2(probability)
        }
    }
}
