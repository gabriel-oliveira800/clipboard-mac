import SwiftUI
import AppKit
import Carbon.HIToolbox

/// Campo de captura do atalho global.
///
/// Enquanto está gravando, um monitor **local** consome os eventos de tecla,
/// então combinações como ⌘Q não disparam a ação normal do app.
struct ShortcutRecorder: NSViewRepresentable {
    @Binding var combo: HotKeyCombo
    /// Chamado com a nova combinação; devolve `false` se houver conflito.
    var validate: (HotKeyCombo) -> Bool

    func makeNSView(context: Context) -> RecorderView {
        let view = RecorderView()
        view.onCapture = { newCombo in
            guard validate(newCombo) else { return false }
            combo = newCombo
            return true
        }
        view.combo = combo
        return view
    }

    func updateNSView(_ view: RecorderView, context: Context) {
        view.combo = combo
    }

    final class RecorderView: NSView {
        var combo: HotKeyCombo = .default { didSet { needsDisplay = true } }
        /// Retorna `true` se a combinação foi aceita.
        var onCapture: ((HotKeyCombo) -> Bool)?

        private var isRecording = false { didSet { needsDisplay = true } }
        private var isHovering = false { didSet { needsDisplay = true } }
        private var rejected = false { didSet { needsDisplay = true } }
        private var monitor: Any?
        private var trackingArea: NSTrackingArea?

        override var intrinsicContentSize: NSSize { NSSize(width: 150, height: 24) }
        override var acceptsFirstResponder: Bool { true }
        override var isFlipped: Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInKeyWindow], owner: self)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { isHovering = true }
        override func mouseExited(with event: NSEvent) { isHovering = false }

        override func mouseDown(with event: NSEvent) {
            isRecording ? stopRecording() : startRecording()
        }

        private func startRecording() {
            isRecording = true
            rejected = false
            window?.makeFirstResponder(self)
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
                guard let self, self.isRecording else { return event }
                if event.type == .keyDown { self.handle(event) }
                return nil   // consome o evento enquanto grava
            }
        }

        private func stopRecording() {
            isRecording = false
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) {
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return
            }
            let candidate = HotKeyCombo(
                keyCode: event.keyCode,
                modifiers: event.modifierFlags.intersection(.deviceIndependentFlagsMask).rawValue
            )
            guard candidate.isValid else {
                flashRejection()
                return
            }
            if onCapture?(candidate) == true {
                combo = candidate
                stopRecording()
            } else {
                flashRejection()
            }
        }

        private func flashRejection() {
            rejected = true
            NSSound.beep()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.rejected = false }
        }

        override func draw(_ dirtyRect: NSRect) {
            let accent = NSColor(red: 0.42, green: 0.36, blue: 0.98, alpha: 1)
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: 6, yRadius: 6)

            if isRecording {
                accent.withAlphaComponent(0.12).setFill()
            } else if isHovering {
                NSColor.controlAccentColor.withAlphaComponent(0.08).setFill()
            } else {
                NSColor.textBackgroundColor.withAlphaComponent(0.6).setFill()
            }
            path.fill()

            (rejected ? NSColor.systemRed : (isRecording ? accent : NSColor.separatorColor)).setStroke()
            path.lineWidth = isRecording ? 1.5 : 1
            path.stroke()

            let text: String
            let color: NSColor
            if rejected {
                text = "Atalho indisponível"
                color = .systemRed
            } else if isRecording {
                text = "Pressione as teclas…"
                color = accent
            } else {
                text = combo.displayString
                color = .labelColor
            }

            let attributes: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: isRecording || rejected ? 11 : 13, weight: .medium),
                .foregroundColor: color
            ]
            let size = (text as NSString).size(withAttributes: attributes)
            let origin = NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2)
            (text as NSString).draw(at: origin, withAttributes: attributes)
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
