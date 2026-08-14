import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Estado da permissão de Acessibilidade — necessária apenas para colar
/// automaticamente. Sem ela o app segue funcionando: o item vai para a área
/// de transferência e o usuário cola com ⌘V.
enum Accessibility {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// Abre o diálogo do sistema pedindo a permissão.
    @discardableResult
    static func request() -> Bool {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }

    /// Reabre o app.
    ///
    /// `AXIsProcessTrusted()` é resolvido uma vez por processo: conceder a
    /// permissão com o app aberto não muda o resultado até reiniciá-lo. Em vez
    /// de deixar o usuário adivinhar isso, oferecemos o reinício.
    static func relaunchApp() {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

/// Simula ⌘V no app em foco — o passo final do fluxo "escolher e colar".
enum Paster {
    /// Deve ser chamado depois que o app anterior voltou ao foco.
    ///
    /// Espera o usuário soltar os modificadores do atalho global antes de
    /// postar: com ⌥⌘ ainda pressionados, o app de destino recebe ⌥⌘V em vez
    /// de ⌘V — e o atalho volta a abrir o painel em vez de colar.
    static func pasteIntoFrontmostApp(waitingForModifiers attempt: Int = 0) {
        guard Accessibility.isTrusted else {
            Log.error("colagem automática ignorada: sem permissão de Acessibilidade")
            return
        }

        let held = NSEvent.modifierFlags.intersection([.command, .option, .control, .shift])
        if !held.isEmpty, attempt < 20 {   // até ~1 s esperando as teclas soltarem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                pasteIntoFrontmostApp(waitingForModifiers: attempt + 1)
            }
            return
        }

        // `privateState` isola o evento do teclado real: as flags são
        // exatamente as que definimos, sem herdar teclas ainda pressionadas.
        guard let source = CGEventSource(stateID: .privateState) else { return }
        let key = CGKeyCode(kVK_ANSI_V)
        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: false) else { return }
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand
        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }
}
