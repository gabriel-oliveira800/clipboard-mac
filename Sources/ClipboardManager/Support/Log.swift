import Foundation
import os

/// Logging deliberadamente pobre em dados: **nenhum conteúdo de clipboard
/// jamais é registrado**. Só eventos e falhas estruturais.
enum Log {
    private static let logger = Logger(subsystem: AppInfo.bundleIdentifier, category: "app")

    /// Nível `notice`: fica no armazenamento do sistema, o que torna
    /// `log show --predicate 'subsystem == "…"'` útil para diagnóstico.
    static func info(_ message: String) {
        logger.notice("\(message, privacy: .public)")
    }

    static func error(_ message: String) {
        logger.error("\(message, privacy: .public)")
    }
}

enum AppInfo {
    static let bundleIdentifier = Bundle.main.bundleIdentifier ?? "fun.zig.ClipboardManager"
    static let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
}
