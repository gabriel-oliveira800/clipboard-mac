import SwiftUI
import AppKit

/// Campo de busca em AppKit.
///
/// Motivo de não usar `TextField`: dentro de um `NSPanel` sem barra de título
/// precisamos controlar o primeiro respondedor na mão e interceptar ↑/↓/↩/⎋
/// antes do campo consumi-los — o que `NSTextFieldDelegate` faz nativamente.
struct SearchField: NSViewRepresentable {
    @Binding var text: String
    var placeholder: String
    var onMoveUp: () -> Void = {}
    var onMoveDown: () -> Void = {}
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}

    func makeNSView(context: Context) -> NSTextField {
        let field = FocusableTextField()
        field.delegate = context.coordinator
        field.placeholderString = placeholder
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 13, weight: .regular)
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        if field.stringValue != text { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SearchField

        init(_ parent: SearchField) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.moveUp(_:)):
                parent.onMoveUp(); return true
            case #selector(NSResponder.moveDown(_:)):
                parent.onMoveDown(); return true
            case #selector(NSResponder.insertNewline(_:)):
                parent.onSubmit(); return true
            case #selector(NSResponder.cancelOperation(_:)):
                // Primeiro ⎋ limpa a busca; com a busca vazia, fecha o painel.
                if parent.text.isEmpty {
                    parent.onCancel()
                } else {
                    parent.text = ""
                    control.stringValue = ""
                }
                return true
            default:
                return false
            }
        }
    }
}

/// `NSTextField` que assume o foco assim que entra na hierarquia.
private final class FocusableTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
            self.currentEditor()?.selectedRange = NSRange(location: self.stringValue.count, length: 0)
        }
    }
}
