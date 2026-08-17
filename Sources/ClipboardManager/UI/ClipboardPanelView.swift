import SwiftUI

/// Seleção corrente do painel — mantida fora da view para que o controlador
/// AppKit (teclado) e o SwiftUI compartilhem o mesmo estado.
@MainActor
final class PanelState: ObservableObject {
    @Published var selectedIndex: Int = 0

    /// Itens cuja visibilidade foi **invertida em relação ao padrão** nesta
    /// abertura do painel.
    ///
    /// Guardamos a inversão, e não "está revelado", porque o padrão depende do
    /// item: credencial nasce oculta, o resto nasce visível. Um único conjunto
    /// atende os dois sentidos — revelar um token e esconder um texto comum são
    /// a mesma operação.
    ///
    /// Mora aqui, e não em `@State` da linha, por dois motivos: o `LazyVStack`
    /// recria a view ao rolar (o olho piscaria sozinho) e o `PanelController`
    /// precisa zerar tudo ao fechar — revelar é sempre temporário, senão o
    /// mascaramento vira decoração depois do primeiro clique.
    @Published private(set) var toggledIDs: Set<UUID> = []

    /// Credencial oculta por padrão, demais itens visíveis; o toggle inverte.
    func isMasked(_ item: ClipboardItem) -> Bool {
        item.isSecret != toggledIDs.contains(item.id)
    }

    func toggleVisibility(_ id: UUID) {
        if toggledIDs.remove(id) == nil { toggledIDs.insert(id) }
    }

    func resetVisibility() {
        guard !toggledIDs.isEmpty else { return }
        toggledIDs.removeAll()
    }

    func clampSelection(count: Int) {
        guard count > 0 else { selectedIndex = 0; return }
        selectedIndex = min(max(selectedIndex, 0), count - 1)
    }
}

extension HistoryManager {
    /// Lista exibida no painel — a mesma ordem usada pelo teclado.
    var visibleItems: [ClipboardItem] {
        isSearching ? searchResults : items
    }
}

struct ClipboardPanelView: View {
    @ObservedObject var history: HistoryManager
    @ObservedObject var preferences: Preferences
    @ObservedObject var state: PanelState

    var onCopy: (ClipboardItem) -> Void
    var onClose: () -> Void
    var onOpenPreferences: () -> Void
    var onQuit: () -> Void

    @State private var confirmingClear = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().opacity(0.5)
            content
            Divider().opacity(0.5)
            footer
        }
        .frame(width: Theme.panelWidth)
        .background(VisualEffectBackground())
        .clipShape(RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Theme.cornerRadius, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        )
    }

    // MARK: - Busca

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)

            SearchField(
                text: $history.query,
                placeholder: "Buscar no histórico…",
                onMoveUp: { move(-1) },
                onMoveDown: { move(1) },
                onSubmit: activateSelection,
                onCancel: onClose
            )
            .frame(height: 20)

            if history.isSearching {
                Text("\(history.searchResults.count)")
                    .font(.system(size: 10, weight: .medium, design: .rounded))
                    .foregroundStyle(.secondary)
                IconButton(symbol: "xmark.circle.fill", help: "Limpar busca") { history.query = "" }
            } else if !preferences.recordHistory {
                memoryBadge
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    /// Sinaliza que nada não fixado está indo para o disco.
    private var memoryBadge: some View {
        Text("MEMÓRIA")
            .font(.system(size: 8.5, weight: .bold))
            .kerning(0.5)
            .foregroundStyle(.orange)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.orange.opacity(0.15)))
            .help("Histórico somente em memória — nada é gravado em disco")
    }

    // MARK: - Lista

    @ViewBuilder
    private var content: some View {
        if history.visibleItems.isEmpty {
            emptyState
        } else {
            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: false) {
                    // Uma lista só, fixados no topo por ordenação.
                    LazyVStack(spacing: 2) {
                        ForEach(Array(history.visibleItems.enumerated()), id: \.element.id) { index, item in
                            ItemRow(
                                item: item,
                                isSelected: index == state.selectedIndex,
                                shortcutIndex: index < 9 ? index + 1 : nil,
                                isMasked: state.isMasked(item),
                                onCopy: { onCopy(item) },
                                onToggleVisibility: { state.toggleVisibility(item.id) },
                                onTogglePin: { history.togglePin(item) },
                                onDelete: { delete(item) }
                            )
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                }
                .frame(maxHeight: Theme.panelMaxHeight)
                .onChange(of: state.selectedIndex) { index in
                    guard history.visibleItems.indices.contains(index) else { return }
                    withAnimation(.easeOut(duration: 0.12)) {
                        proxy.scrollTo(history.visibleItems[index].id, anchor: .center)
                    }
                }
            }
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: history.isSearching ? "text.magnifyingglass" : "paperclip")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(.tertiary)
            Text(history.isSearching ? "Nada encontrado" : "Nenhum item ainda")
                .font(.system(size: 12.5, weight: .medium))
            Text(history.isSearching
                 ? "Nenhum item do histórico contém “\(history.query)”."
                 : "Copie qualquer texto e ele aparece aqui.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 44)
        .padding(.horizontal, 24)
    }

    // MARK: - Rodapé

    private var footer: some View {
        HStack(spacing: 6) {
            if confirmingClear {
                Text("Limpar o histórico não fixado?")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Cancelar") { confirmingClear = false }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Button("Limpar") {
                    history.clearHistory()
                    confirmingClear = false
                }
                .buttonStyle(.plain)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.red)
            } else {
                Text(footerSummary)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                Spacer()
                IconButton(symbol: "trash", help: "Limpar histórico", tint: .red) {
                    confirmingClear = true
                }
                .disabled(history.storedCount == 0)
                IconButton(symbol: "gearshape", help: "Preferências (⌘,)", tint: Theme.accent, action: onOpenPreferences)
                IconButton(symbol: "power", help: "Sair (⌘Q)", tint: .primary, action: onQuit)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .animation(.easeInOut(duration: 0.15), value: confirmingClear)
    }

    private var footerSummary: String {
        var parts: [String] = []
        if history.pinnedCount > 0 {
            parts.append("\(history.pinnedCount) fixado\(history.pinnedCount == 1 ? "" : "s")")
        }
        parts.append("\(history.storedCount) no histórico")
        return parts.joined(separator: " · ")
    }

    // MARK: - Teclado

    private func move(_ delta: Int) {
        let count = history.visibleItems.count
        guard count > 0 else { return }
        state.selectedIndex = (state.selectedIndex + delta + count) % count
    }

    private func activateSelection() {
        let items = history.visibleItems
        guard items.indices.contains(state.selectedIndex) else { return }
        onCopy(items[state.selectedIndex])
    }

    private func delete(_ item: ClipboardItem) {
        history.delete(item)
        state.clampSelection(count: history.visibleItems.count)
    }
}
