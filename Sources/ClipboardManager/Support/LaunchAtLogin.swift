import Foundation
import ServiceManagement

/// Inicialização automática com o macOS, via `SMAppService` — a API
/// moderna, sem helper de login separado.
enum LaunchAtLogin {
    static var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    /// Retorna `false` se o sistema recusou (app não assinado, ou desativado
    /// manualmente pelo usuário em Ajustes › Itens de Início).
    @discardableResult
    static func set(_ enabled: Bool) -> Bool {
        do {
            if enabled {
                if SMAppService.mainApp.status == .enabled { return true }
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            return true
        } catch {
            Log.error("falha ao alterar inicialização automática: \((error as NSError).code)")
            return false
        }
    }
}
