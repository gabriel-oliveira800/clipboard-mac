import SwiftUI

/// Vocabulário visual do app — um único lugar para cor, raio e espaçamento.
enum Theme {
    static let accent = Color(red: 0.42, green: 0.36, blue: 0.98)

    /// Credencial. Sobrepõe a cor do tipo — um segredo precisa se destacar do
    /// resto da lista antes de qualquer leitura de conteúdo.
    static let secret = Color(red: 0.95, green: 0.48, blue: 0.24)

    static let panelWidth: CGFloat = 384
    static let panelMaxHeight: CGFloat = 560
    static let cornerRadius: CGFloat = 14
    static let rowRadius: CGFloat = 9
    static let rowHeight: CGFloat = 46

    /// Cor de destaque por tipo de conteúdo — dá leitura instantânea da lista.
    static func color(for kind: ItemKind) -> Color {
        switch kind {
        case .url: return Color(red: 0.20, green: 0.55, blue: 0.98)
        case .email: return Color(red: 0.12, green: 0.68, blue: 0.68)
        case .code: return Color(red: 0.62, green: 0.40, blue: 0.98)
        case .color: return Color(red: 0.94, green: 0.35, blue: 0.60)
        case .number: return Color(red: 0.95, green: 0.60, blue: 0.15)
        case .filePath: return Color(red: 0.88, green: 0.75, blue: 0.20)
        case .multiline, .text: return Color.secondary
        }
    }
}

/// Fundo translúcido nativo do macOS.
struct VisualEffectBackground: NSViewRepresentable {
    var material: NSVisualEffectView.Material = .popover
    var blending: NSVisualEffectView.BlendingMode = .behindWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blending
        view.state = .active
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {
        view.material = material
        view.blendingMode = blending
    }
}

/// "há 3 min", "ontem" — formatação relativa em pt-BR, reaproveitando o formatter.
enum RelativeTime {
    private static let formatter: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = Locale(identifier: "pt_BR")
        formatter.unitsStyle = .abbreviated
        formatter.dateTimeStyle = .named
        return formatter
    }()

    static func string(from date: Date) -> String {
        if Date().timeIntervalSince(date) < 45 { return "agora" }
        return formatter.localizedString(for: date, relativeTo: Date())
    }
}

extension Int {
    /// "1,2 KB" — usado no rodapé e nas preferências.
    var byteLabel: String {
        ByteCountFormatter.string(fromByteCount: Int64(self), countStyle: .file)
    }
}

/// Botão de ícone discreto, com realce ao passar o mouse.
struct IconButton: View {
    let symbol: String
    var help: String = ""
    var tint: Color = .secondary
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(hovering ? tint : Color.secondary)
                .frame(width: 22, height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(hovering ? tint.opacity(0.14) : Color.clear)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
