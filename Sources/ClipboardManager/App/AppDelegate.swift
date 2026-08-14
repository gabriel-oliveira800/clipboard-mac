import AppKit
import SwiftUI
import Combine

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let preferences = Preferences.shared
    private let monitor = ClipboardMonitor()
    private var history: HistoryManager!
    private var panelController: PanelController!
    private var statusItem: NSStatusItem!
    private var preferencesWindow: NSWindow?
    private var cancellables = Set<AnyCancellable>()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)

        history = HistoryManager(preferences: preferences, pasteboard: monitor)

        panelController = PanelController(history: history, preferences: preferences)
        panelController.onOpenPreferences = { [weak self] in self?.openPreferences() }
        panelController.statusItemButtonProvider = { [weak self] in self?.statusItem?.button }

        setUpStatusItem()

        monitor.onCopy = { [weak self] content in
            Task { @MainActor in self?.history.record(content) }
        }
        monitor.start()

        registerHotKey(preferences.hotKey)
        HotKeyManager.shared.onPressed = { [weak self] in
            Task { @MainActor in self?.panelController.toggle() }
        }
        preferences.$hotKey
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] combo in
                Task { @MainActor in self?.registerHotKey(combo) }
            }
            .store(in: &cancellables)

        preferences.launchAtLogin = LaunchAtLogin.isEnabled
    }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        HotKeyManager.shared.unregister()
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    private func setUpStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        guard let button = statusItem.button else { return }
        button.image = NSImage(
            systemSymbolName: "paperclip",
            accessibilityDescription: "Clipboard"
        )
        button.image?.isTemplate = true
        button.imagePosition = .imageOnly
        button.target = self
        button.action = #selector(statusItemClicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        button.toolTip = "Clipboard — \(preferences.hotKey.displayString)"
    }

    @objc private func statusItemClicked() {
        guard let event = NSApp.currentEvent else { return }
        if event.type == .rightMouseUp || event.modifierFlags.contains(.control) {
            showStatusMenu()
        } else {
            panelController.toggle()
        }
    }

    private func showStatusMenu() {
        let menu = NSMenu()
        menu.addItem(withTitle: "Abrir Clipboard  \(preferences.hotKey.displayString)", action: #selector(openPanel), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Limpar histórico", action: #selector(clearHistory), keyEquivalent: "")
        menu.addItem(withTitle: "Preferências…", action: #selector(openPreferencesAction), keyEquivalent: ",")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Sair", action: #selector(quit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }

        statusItem.menu = menu
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }

    @objc private func openPanel() { panelController.show() }
    @objc private func clearHistory() { history.clearHistory() }
    @objc private func openPreferencesAction() { openPreferences() }
    @objc private func quit() { NSApp.terminate(nil) }

    private func registerHotKey(_ combo: HotKeyCombo) {
        let registered = HotKeyManager.shared.register(combo)
        statusItem?.button?.toolTip = registered
            ? "Clipboard — \(combo.displayString)"
            : "Clipboard — atalho indisponível"
        if !registered {
            Log.error("atalho global não pôde ser registrado (possível conflito)")
        }
    }

    private func canUse(_ combo: HotKeyCombo) -> Bool {
        guard HotKeyManager.shared.register(combo) else {
            HotKeyManager.shared.register(preferences.hotKey)
            return false
        }
        return true
    }

    private func openPreferences() {
        if let window = preferencesWindow {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            return
        }

        let view = PreferencesView(
            preferences: preferences,
            history: history,
            onToggleLaunchAtLogin: { LaunchAtLogin.set($0) },
            onValidateShortcut: { [weak self] combo in self?.canUse(combo) ?? false }
        )
        let controller = NSHostingController(rootView: view)
        controller.sizingOptions = [.preferredContentSize]

        let window = NSWindow(contentViewController: controller)
        window.title = "Preferências"
        window.styleMask = [.titled, .closable, .fullSizeContentView]
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.center()
        preferencesWindow = window

        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}
