import AppKit
import SwiftUI

@MainActor
final class PanelController: NSObject, NSWindowDelegate {
    private let history: HistoryManager
    private let preferences: Preferences
    private let state = PanelState()

    private var panel: NSPanel?
    private var keyMonitor: Any?
    private var anchorTopLeft: NSPoint = .zero
    private var previousApp: NSRunningApplication?
    private var activationObserver: NSObjectProtocol?
    private var didRequestAccessibility = false

    var onOpenPreferences: () -> Void = {}
    var statusItemButtonProvider: () -> NSStatusBarButton? = { nil }

    var isVisible: Bool { panel?.isVisible ?? false }

    init(history: HistoryManager, preferences: Preferences) {
        self.history = history
        self.preferences = preferences
        super.init()
        observeAppActivation()
    }

    private func observeAppActivation() {
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
            MainActor.assumeIsolated { self?.previousApp = app }
        }
    }

    deinit {
        if let activationObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
        }
    }

    func toggle() {
        isVisible ? hide(restoringFocus: true) : show()
    }

    func show() {
        let panel = panel ?? makePanel()
        self.panel = panel

        if previousApp == nil,
           let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.processIdentifier != ProcessInfo.processInfo.processIdentifier {
            previousApp = frontmost
        }

        history.query = ""
        history.reload()
        state.selectedIndex = 0
        state.resetVisibility()

        panel.layoutIfNeeded()
        position(panel)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        installKeyMonitor()
    }

    func hide(restoringFocus: Bool = false) {
        removeKeyMonitor()
        panel?.orderOut(nil)
        history.query = ""
        // Revelar vale só enquanto o painel está aberto.
        state.resetVisibility()

        guard restoringFocus, let previousApp, !previousApp.isTerminated else { return }
        if #available(macOS 14.0, *) {
            previousApp.activate()
        } else {
            previousApp.activate(options: [.activateIgnoringOtherApps])
        }
    }

    private func makePanel() -> NSPanel {
        let controller = NSHostingController(rootView: rootView)
        controller.sizingOptions = [.preferredContentSize]

        let panel = KeyablePanel(
            contentRect: NSRect(x: 0, y: 0, width: Theme.panelWidth, height: 400),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.contentViewController = controller
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .utilityWindow
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        // O painel some de captura de tela, gravação e compartilhamento de
        // tela. Mascarar credencial não adianta se um ⇧⌘4 — ou o Zoom aberto do
        // outro lado — leva a lista inteira junto.
        panel.sharingType = .none
        panel.delegate = self
        return panel
    }

    private var rootView: some View {
        ClipboardPanelView(
            history: history,
            preferences: preferences,
            state: state,
            onCopy: { [weak self] item in self?.copy(item) },
            onClose: { [weak self] in self?.hide(restoringFocus: true) },
            onOpenPreferences: { [weak self] in
                // Sem devolver o foco: a janela de preferências é a próxima a receber.
                self?.hide(restoringFocus: false)
                self?.onOpenPreferences()
            },
            onQuit: { NSApp.terminate(nil) }
        )
    }

    /// Fluxo "escolher e usar": copia, fecha, devolve o foco e cola.
    private func copy(_ item: ClipboardItem) {
        history.copy(item)

        let wantsPaste = preferences.pasteOnSelect
        let target = previousApp
        hide(restoringFocus: true)

        guard wantsPaste else { return }
        guard Accessibility.isTrusted else {
            // Sem permissão o conteúdo já está na área de transferência; só
            // pedimos o acesso uma vez por sessão para não virar incômodo.
            if !didRequestAccessibility {
                didRequestAccessibility = true
                Accessibility.request()
            }
            return
        }
        pasteWhenFocusReturns(to: target)
    }

    private func pasteWhenFocusReturns(to app: NSRunningApplication?, attempt: Int = 0) {
        let maxAttempts = 8   // ~400 ms de espera máxima
        guard let app, !app.isActive, attempt < maxAttempts else {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                Paster.pasteIntoFrontmostApp()
            }
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.pasteWhenFocusReturns(to: app, attempt: attempt + 1)
        }
    }

    // MARK: - Posicionamento

    private func position(_ panel: NSPanel) {
        let size = panel.frame.size
        let margin: CGFloat = 8

        // Ancorado ao ícone da barra de menus quando invocado por lá…
        if let button = statusItemButtonProvider(),
           let buttonWindow = button.window {
            let originInScreen = buttonWindow.convertPoint(toScreen: button.convert(button.bounds.origin, to: nil))
            let screen = buttonWindow.screen ?? NSScreen.main
            var x = originInScreen.x + button.bounds.width / 2 - size.width / 2
            if let visible = screen?.visibleFrame {
                x = min(max(x, visible.minX + margin), visible.maxX - size.width - margin)
            }
            anchorTopLeft = NSPoint(x: x, y: originInScreen.y - margin)
        } else {
            // …ou próximo ao topo da tela onde está o cursor (atalho global).
            let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            anchorTopLeft = NSPoint(
                x: visible.midX - size.width / 2,
                y: visible.maxY - margin
            )
        }
        panel.setFrameTopLeftPoint(anchorTopLeft)
    }

    func windowDidResize(_ notification: Notification) {
        guard let panel, panel.isVisible else { return }
        panel.setFrameTopLeftPoint(anchorTopLeft)
    }

    func windowDidResignKey(_ notification: Notification) {
        hide()
    }

    // MARK: - Teclado

    /// Atalhos que o campo de busca não trata: ⌘1…⌘9, fixar, excluir, etc.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handle(event) ? nil : event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let items = history.visibleItems
        let selected = items.indices.contains(state.selectedIndex) ? items[state.selectedIndex] : nil

        // ⎋ fecha quando o foco não está no campo de busca.
        if flags.isEmpty, event.keyCode == 53 {
            hide(restoringFocus: true)
            return true
        }

        guard flags == .command else { return false }

        switch event.charactersIgnoringModifiers {
        case let digit? where digit.count == 1 && ("1"..."9").contains(digit):
            let index = Int(digit)! - 1
            guard items.indices.contains(index) else { return true }
            copy(items[index])
            return true
        case ",":
            hide(restoringFocus: false)
            onOpenPreferences()
            return true
        case "q":
            NSApp.terminate(nil)
            return true
        case "p":
            guard let selected else { return true }
            history.togglePin(selected)
            state.clampSelection(count: history.visibleItems.count)
            return true
        case "e":
            guard let selected else { return true }
            state.toggleVisibility(selected.id)
            return true
        case "\u{8}", "\u{7f}":   // ⌘⌫
            guard let selected else { return true }
            history.delete(selected)
            state.clampSelection(count: history.visibleItems.count)
            return true
        default:
            return false
        }
    }
}

/// Janela sem título precisa declarar explicitamente que aceita foco de teclado.
private final class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}
