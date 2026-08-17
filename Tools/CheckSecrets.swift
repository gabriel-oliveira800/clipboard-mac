import Foundation

/// Corpus de regressão do `SecretDetector`.
///
/// O detector é a única parte do app onde "funciona no meu Mac" não basta: são
/// dezenas de regras textuais e uma mudança em qualquer uma delas pode abrir um
/// buraco silencioso. Um falso positivo custa um clique no olho; um falso
/// negativo deixa um token legível na tela.
///
///     swiftc -O Sources/ClipboardManager/Core/SecretDetector.swift \
///            Tools/CheckSecrets.swift -o /tmp/checksecrets && /tmp/checksecrets
///
/// **Nenhuma amostra pode ter forma de credencial viva.** O push protection do
/// GitHub barrou este arquivo na primeira tentativa: o exemplo de Slack era o
/// da documentação oficial e o de Stripe casava com o padrão de chave `live`.
/// Onde isso acontece, o rabo do token leva `EXEMPLO-NAO-REAL` e hifens — eles
/// cortam a sequência alfanumérica longa que os scanners de provedor exigem,
/// sem alterar prefixo nem comprimento, que é o que o detector daqui olha.
/// Não "melhore" estas amostras para valores realistas: o push volta a quebrar.
@main
struct CheckSecrets {
    static let positives: [(String, String)] = [
        ("GitHub PAT clássico", "ghp_EXEMPLO-NAO-REAL-00000000000000000"),
        ("GitHub fine-grained", "github_pat_11ABCDEFG0aBcDeFgHiJkL_MnOpQrStUvWxYz0123456789AbCdEfGhIjKlMnOpQr"),
        ("GitLab PAT", "glpat-ABC123defGHI456jklMNO"),
        ("AWS access key id", "AKIAIOSFODNN7EXAMPLE"),
        ("AWS sessão temporária", "ASIAY34FZKBOKMUTVV7A"),
        ("Slack bot token", "xoxb-0000000000-0000000000-EXEMPLO-NAO-REAL-000000"),
        ("Anthropic", "sk-ant-api03-AbC1dEf2GhI3jKl4MnO5pQr6StU7vWx8YzA9bCd0EfG1hIj2kLm3nOp4"),
        ("OpenAI projeto", "sk-proj-EXEMPLO-NAO-REAL-00000000000000000"),
        ("OpenAI legado", "sk-EXEMPLO-NAO-REAL-000000000000000000000000000000"),
        ("Stripe live", "sk_live_EXEMPLO-NAO-REAL-000000000000000000"),
        ("Google API key", "AIzaSyD-9tSrke72PouQMnMX-a7eZSW0jkFMBWY"),
        ("Google OAuth", "ya29.EXEMPLO-NAO-REAL-0000000000"),
        ("npm token", "npm_EXEMPLO-NAO-REAL-00000000000000000"),
        ("Hugging Face", "hf_EXEMPLO-NAO-REAL-000000000000"),
        ("Figma", "figd_EXEMPLO-NAO-REAL-0000000000"),
        ("Sentry", "sntrys_EXEMPLO-NAO-REAL-00000000"),
        ("Linear", "lin_api_EXEMPLO-NAO-REAL-0000000"),
        ("SendGrid", "SG.AbCdEfGhIjKlMnOpQrSt.UvWxYz0123456789AbCdEfGhIjKlMnOpQrStUv"),
        ("DigitalOcean", "dop_v1_EXEMPLO-NAO-REAL-000000000000000000"),
        ("Shopify", "shpat_EXEMPLO-NAO-REAL-000000000"),
        ("PyPI", "pypi-EXEMPLO-NAO-REAL-00000000000000000000"),
        ("JWT", "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIiwibmFtZSI6IkpvaG4ifQ.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"),
        ("chave privada RSA", "-----BEGIN RSA PRIVATE KEY-----\nMIIEowIBAAKCAQEA1234\n-----END RSA PRIVATE KEY-----"),
        ("chave privada OpenSSH", "-----BEGIN OPENSSH PRIVATE KEY-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH PRIVATE KEY-----"),
        ("chave PKCS8", "-----BEGIN PRIVATE KEY-----\nMIIEvQIBADANBgkq\n-----END PRIVATE KEY-----"),
        ("postgres com senha", "postgres://admin:s3nh4Secreta@db.interno.com:5432/producao"),
        ("mongodb com senha", "mongodb+srv://usuario:MinhaSenha123@cluster0.abcde.mongodb.net/base"),
        ("redis com senha", "redis://default:aBcD1234EfGh@redis-cache.upstash.io:6379"),
        (".env uma linha", "AWS_SECRET_ACCESS_KEY=wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"),
        (".env com export", "export DATABASE_PASSWORD=\"correcthorsebattery\""),
        (".env bloco", "APP_ENV=production\nAPP_DEBUG=false\nSTRIPE_API_KEY=abc123def456\nAPP_URL=https://x.com"),
        (".env minúsculo", "client_secret=GOCSPX-AbCdEfGhIjKlMnOpQrSt"),
        ("JSON service account", "{\n  \"type\": \"service_account\",\n  \"private_key\": \"-----BEGIN PRIVATE KEY-----\\nMIIE\\n-----END PRIVATE KEY-----\\n\"\n}"),
        ("JSON client secret", "{\"client_id\": \"abc\", \"client_secret\": \"xY9zAbCdEfGhIjKlMnOp\"}"),
        ("JSON access_token", "{ \"access_token\": \"abcdef1234567890\", \"expires_in\": 3600 }"),
        ("header Authorization", "Authorization: Bearer abcdefghijklmnop1234567890"),
        ("curl com header", "curl -H 'Authorization: Bearer sk_test_abcdef123456' https://api.exemplo.com/v1/me"),
        ("curl com token conhecido", "curl -H \"PRIVATE-TOKEN: glpat-ABC123defGHI456jklMNO\" https://gitlab.com/api/v4/user"),
        ("token opaco alta entropia", "Xy9Kq2Lm8Np4Rt7Vw1Zb3Cd6Fg0Hj5Ks8Mn2Pq4"),
        ("senha gerada", "Tr0ub4dor&3xKcd-Zq7Pw2Lm9Nv4Bs6Hj1Gf8Dt"),
    ]

    static let negatives: [(String, String)] = [
        ("texto comum", "Bom dia, vou revisar o PR hoje à tarde e te aviso."),
        ("URL simples", "https://github.com/anthropics/claude-code/issues/1234"),
        ("URL com query", "https://app.datadoghq.com/dashboard/abc-def-ghi?from_ts=1700000000&to_ts=1700003600"),
        ("e-mail", "gabriel.oliveira@zig.fun"),
        ("SHA de commit", "7dbeff1a4c9e2b6f8d3a1c5e7b9f0d2a4c6e8b0f"),
        ("SHA completo maiúsculo", "7DBEFF1A4C9E2B6F8D3A1C5E7B9F0D2A4C6E8B0F"),
        ("UUID", "3f2504e0-4f89-11d3-9a0c-0305e82c3301"),
        ("UUID maiúsculo", "3F2504E0-4F89-11D3-9A0C-0305E82C3301"),
        ("MD5", "d41d8cd98f00b204e9800998ecf8427e"),
        ("SHA-256", "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"),
        ("caminho de arquivo", "/Users/gabriel/Documents/tech/ClipboardManager/Sources/Core/HistoryManager.swift"),
        ("código Swift", "func applyRetention() {\n    historyStore.enforceRetention(remember: preferences.remember)\n}"),
        ("SQL", "SELECT id, content, copied_at FROM items WHERE pinned_at IS NULL ORDER BY copied_at DESC;"),
        ("JS minificado", "const a=(b,c)=>{return b.map(d=>d.id).filter(Boolean).join(\",\")};export default a;"),
        ("JSON sem segredo", "{\"name\": \"clipboard-manager\", \"version\": \"1.0.0\", \"private\": true}"),
        (".env sem segredo", "APP_ENV=production\nAPP_DEBUG=false\nPORT=3000"),
        ("git diff", "diff --git a/README.md b/README.md\n index 7dbeff1..5cf1433 100644"),
        ("número", "1234567890"),
        ("cor hex", "#6B5CFA"),
        ("frase longa", "O gerenciador de área de transferência para macOS agora cifra todo o conteúdo em repouso."),
        ("nome de classe longo", "AbstractSingletonProxyFactoryBeanConfigurationProviderImpl"),
        ("base64 curto", "SGVsbG8gV29ybGQ="),
        ("docker image", "ghcr.io/anthropics/clipboard-manager:1.0.0-arm64"),
        ("branch", "feature/criptografia-do-historico-e-mascaramento"),
        ("timestamp ISO", "2026-08-17T16:37:42.123456Z"),
        ("versão semver", "v1.2.3-rc.4+build.5678"),
    ]

    static func main() {
        var failures = 0

        func check(_ label: String, _ detected: Bool, expected: Bool, detail: String = "") {
            if detected == expected {
                print("  ✓ \(label.padded(26)) \(detail)")
            } else {
                print("  ✗ \(expected ? "FALSO NEGATIVO" : "FALSO POSITIVO"): \(label) \(detail)")
                failures += 1
            }
        }

        print("── positivos (devem ser detectados) ──")
        for (name, sample) in positives {
            let detection = SecretDetector.detect(in: sample)
            let detail = detection.map { "\($0.label.padded(28)) hint: \($0.hint.isEmpty ? "—" : $0.hint)" } ?? ""
            check(name, detection != nil, expected: true, detail: detail)
        }

        print("\n── negativos (não podem ser detectados) ──")
        for (name, sample) in negatives {
            let detection = SecretDetector.detect(in: sample)
            check(name, detection != nil, expected: false, detail: detection.map { "→ \($0.label)" } ?? "")
        }

        print("\n\(positives.count + negatives.count) casos, \(failures) falha(s)")
        exit(failures == 0 ? 0 : 1)
    }
}

private extension String {
    func padded(_ width: Int) -> String {
        count >= width ? self : self + String(repeating: " ", count: width - count)
    }
}
