import Foundation
import Combine

/// Limites fixos de retenção. Não são configuráveis nesta primeira versão
/// por decisão de escopo: não adicionar configurações desnecessárias.
enum Retention {
    static let maxAgeDays = 30
    static let maxBytes = 2 * 1024 * 1024        // ~2 MB de histórico não fixado
    static let maxItemBytes = 512 * 1024         // itens gigantes são ignorados na captura
}

/// Preferências do usuário, espelhadas em `UserDefaults`.
final class Preferences: ObservableObject {
    static let shared = Preferences()

    static let rememberOptions = [20, 40, 60, 80, 100, 200]
    static let displayOptions = [10, 20, 30, 40, 50]

    private enum Key {
        static let recordHistory = "recordHistory"
        static let remember = "rememberCount"
        static let display = "displayCount"
        static let hotKeyCode = "hotKeyCode"
        static let hotKeyModifiers = "hotKeyModifiers"
        static let launchAtLogin = "launchAtLogin"
        static let pasteOnSelect = "pasteOnSelect"
    }

    private let defaults: UserDefaults

    /// Controla se o histórico **não fixado** é persistido em disco.
    @Published var recordHistory: Bool { didSet { defaults.set(recordHistory, forKey: Key.recordHistory) } }

    /// Quantos itens não fixados permanecem no histórico.
    @Published var remember: Int {
        didSet {
            defaults.set(remember, forKey: Key.remember)
            if display > remember { display = clampDisplay(to: remember) }
        }
    }

    /// Quantos itens recentes aparecem direto na interface.
    @Published var display: Int {
        didSet {
            let capped = min(display, remember)
            if capped != display { display = capped; return }
            defaults.set(display, forKey: Key.display)
        }
    }

    /// Atalho global.
    @Published var hotKey: HotKeyCombo { didSet {
        defaults.set(Int(hotKey.keyCode), forKey: Key.hotKeyCode)
        defaults.set(Int(hotKey.modifiers), forKey: Key.hotKeyModifiers)
    } }

    /// Reflete o estado real do `SMAppService`; a escrita é feita pelo AppDelegate.
    @Published var launchAtLogin: Bool { didSet { defaults.set(launchAtLogin, forKey: Key.launchAtLogin) } }

    /// Cola o item escolhido direto no app em foco (comportamento do Windows + V).
    /// Depende da permissão de Acessibilidade.
    @Published var pasteOnSelect: Bool { didSet { defaults.set(pasteOnSelect, forKey: Key.pasteOnSelect) } }

    private init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Key.recordHistory: true,
            Key.remember: 80,
            Key.display: 20,
            Key.hotKeyCode: Int(HotKeyCombo.default.keyCode),
            Key.hotKeyModifiers: Int(HotKeyCombo.default.modifiers),
            Key.launchAtLogin: false,
            Key.pasteOnSelect: true
        ])
        let storedRemember = defaults.integer(forKey: Key.remember)
        let resolvedRemember = Preferences.rememberOptions.contains(storedRemember) ? storedRemember : 80
        let storedDisplay = defaults.integer(forKey: Key.display)
        let resolvedDisplay = Preferences.displayOptions.contains(storedDisplay) ? storedDisplay : 20

        recordHistory = defaults.bool(forKey: Key.recordHistory)
        remember = resolvedRemember
        display = min(resolvedDisplay, resolvedRemember)   // Display nunca excede Remember
        hotKey = HotKeyCombo(
            keyCode: UInt16(defaults.integer(forKey: Key.hotKeyCode)),
            modifiers: UInt(defaults.integer(forKey: Key.hotKeyModifiers))
        )
        launchAtLogin = defaults.bool(forKey: Key.launchAtLogin)
        pasteOnSelect = defaults.bool(forKey: Key.pasteOnSelect)
    }

    /// Opções de *Display* válidas para o *Remember* atual.
    var availableDisplayOptions: [Int] {
        Preferences.displayOptions.filter { $0 <= remember }
    }

    private func clampDisplay(to limit: Int) -> Int {
        Preferences.displayOptions.last { $0 <= limit } ?? limit
    }
}
