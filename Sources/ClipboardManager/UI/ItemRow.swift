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
///
/// O olho de visibilidade existe em **toda** linha: credencial nasce oculta e o
/// olho revela; item comum nasce visível e o olho oculta. Além de ser o que o
/// usuário espera de um olho, isso mantém a faixa da direita com a mesma
/// largura em todas as linhas — se o botão só existisse nas de segredo,
/// fixar/excluir mudariam de posição de uma linha para a outra e o bug 2
/// voltaria pela lateral.
struct ItemRow: View {
    let item: ClipboardItem
    let isSelected: Bool
    /// Índice do atalho ⌘1…⌘9, quando aplicável.
    let shortcutIndex: Int?
    /// Estado do painel, não da linha: assim o `PanelController` zera tudo ao
    /// fechar e o `LazyVStack` pode reciclar a view sem perder o olho.
    let isMasked: Bool
    let onCopy: () -> Void
    let onToggleVisibility: () -> Void
    let onTogglePin: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    private var isPinned: Bool { item.isPinned }
    private var kindColor: Color { item.isSecret ? Theme.secret : Theme.color(for: item.kind) }
    private var isHighlighted: Bool { hovering || isSelected }

    /// Largura reservada à direita — constante, independente de hover e de o
    /// item ser ou não credencial. Quatro vagas de 22 pt com 2 pt de espaço.
    private static let accessoryWidth: CGFloat = 94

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
            Button(isMasked ? "Mostrar" : "Ocultar", action: onToggleVisibility)
            Button(isPinned ? "Desafixar" : "Fixar", action: onTogglePin)
            Divider()
            Button("Excluir", role: .destructive, action: onDelete)
        }
        // O tooltip mostrava 240 caracteres do conteúdo — é o vazamento mais
        // silencioso que existia aqui, porque aparece sem clique nenhum.
        .help(isMasked ? (item.secret?.label ?? "") : item.preview)
    }

    private var content: some View {
        HStack(spacing: 10) {
            icon

            VStack(alignment: .leading, spacing: 2) {
                Text(isMasked ? item.maskedPreview : item.preview)
                    .font(monospaced ? .system(size: 12.5, design: .monospaced) : .system(size: 12.5))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(isMasked ? .secondary : .primary)

                HStack(spacing: 5) {
                    if isPinned {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 8))
                            .foregroundStyle(Theme.accent)
                    }
                    Text(RelativeTime.string(from: item.copiedAt))
                    Text("·")
                    // Para credencial, o rótulo do detector ("Token do GitLab")
                    // diz o que o usuário precisa saber sem revelar nada.
                    Text(subtitle)
                        .foregroundStyle(item.isSecret ? Theme.secret : .secondary)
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

    private var monospaced: Bool { item.kind == .code || isMasked }

    private var subtitle: String {
        if let secret = item.secret { return secret.label }
        return item.lineCount > 1 ? "\(item.lineCount) linhas" : item.kind.label
    }

    private var accessories: some View {
        HStack(spacing: 2) {
            Text(shortcutIndex.map { "⌘\($0)" } ?? "")
                .font(.system(size: 10, weight: .medium, design: .rounded))
                .foregroundStyle(.tertiary)
                .frame(width: 22, alignment: .trailing)

            IconButton(
                symbol: isMasked ? "eye" : "eye.slash",
                help: isMasked ? "Mostrar (⌘E)" : "Ocultar (⌘E)",
                tint: item.isSecret ? Theme.secret : Theme.accent,
                action: onToggleVisibility
            )
            // Numa credencial o olho fica sempre legível: é a ação que o
            // usuário vai querer ali, não um extra que aparece no hover.
            .opacity(item.isSecret || isHighlighted ? 1 : 0.35)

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
                Image(systemName: symbolName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(kindColor)
            )
    }

    /// Credencial troca o ícone de tipo por um cadeado — fechado enquanto
    /// mascarada, aberto enquanto exposta, para não restar dúvida do que está
    /// na tela. Item comum mantém o ícone do tipo mesmo oculto: ocultá-lo é
    /// preferência de exibição, não classificação.
    private var symbolName: String {
        guard item.isSecret else { return item.kind.symbol }
        return isMasked ? "lock.fill" : "lock.open.fill"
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
