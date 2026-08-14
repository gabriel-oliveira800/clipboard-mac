import SwiftUI

/// Uma linha do histórico: ícone por tipo, prévia, metadados e ações rápidas.
///
/// Duas decisões de layout que existem por causa de bugs concretos:
///
/// 1. A área de copiar é um `Button` **atrás** do conteúdo, com as ações por
///    cima. Com `.onTapGesture` na linha inteira, o clique era capturado pela
///    linha antes de chegar em fixar/excluir.
/// 2. Fixar/excluir estão **sempre presentes** (só mudam de opacidade), e a
///    faixa da direita tem largura fixa. Quando elas apareciam só no hover, o
///    layout mudava justamente no instante do clique — e como fixar reordena a
///    lista, o botão sob o cursor passava a pertencer a outro item.
struct ItemRow: View {
    let item: ClipboardItem
    let isSelected: Bool
    /// Índice do atalho ⌘1…⌘9, quando aplicável.
    let shortcutIndex: Int?
    let onCopy: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    private var isPinned: Bool { item.isPinned }
    private var kindColor: Color { Theme.color(for: item.kind) }
    private var isHighlighted: Bool { hovering || isSelected }

    /// Largura reservada à direita — constante, independente de hover.
    private static let accessoryWidth: CGFloat = 78

    var body: some View {
        ZStack(alignment: .trailing) {
            Button(action: onCopy) {
                content
            }
            .buttonStyle(.plain)

            accessories
                .padding(.trailing, 8)
        }
        .frame(height: Theme.rowHeight)
        .background(background)
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Copiar", action: onCopy)
            Button(isPinned ? "Desafixar" : "Fixar", action: onTogglePin)
            Divider()
            Button("Excluir", role: .destructive, action: onDelete)
        }
        .help(item.preview)
    }

    private var content: some View {
        HStack(spacing: 10) {
            icon

            VStack(alignment: .leading, spacing: 2) {
                Text(item.preview)
                    .font(item.kind == .code ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.primary)

                HStack(spacing: 5) {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Theme.accent)
                    }
                    Text(RelativeTime.string(from: item.copiedAt))
                    Text("·")
                    Text(item.lineCount > 1 ? "\(item.lineCount) linhas" : item.kind.label)
                }
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 4)
            Color.clear.frame(width: Self.accessoryWidth, height: 1)
        }
        .padding(.horizontal, 8)
        .frame(height: Theme.rowHeight)
        .contentShape(Rectangle())
    }

    private var accessories: some View {
        HStack(spacing: 2) {
            Text(shortcutIndex.map { "⌘\($0)" } ?? "")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.tertiary)
                .frame(width: 22, alignment: .trailing)

            IconButton(
                symbol: isPinned ? "pin.slash.fill" : "pin",
                help: isPinned ? "Desafixar" : "Fixar",
                tint: Theme.accent,
                action: onTogglePin
            )
            .opacity(isPinned || isHighlighted ? 1 : 0.35)

            IconButton(symbol: "trash", help: "Excluir", tint: .red, action: onDelete)
                .opacity(isHighlighted ? 1 : 0.35)
        }
        .frame(width: Self.accessoryWidth, alignment: .trailing)
        .animation(.easeOut(duration: 0.12), value: isHighlighted)
    }

    private var icon: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous)
            .fill(kindColor.opacity(0.16))
            .frame(width: 28, height: 28)
            .overlay(
                Image(systemName: item.kind.symbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(kindColor)
            )
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
            .fill(isSelected ? Theme.accent.opacity(0.18) : (hovering ? Color.primary.opacity(0.06) : .clear))
            .overlay(
                RoundedRectangle(cornerRadius: Theme.rowRadius, style: .continuous)
                    .strokeBorder(Theme.accent.opacity(isSelected ? 0.35 : 0), lineWidth: 1)
            )
    }
}
