import SwiftUI

/// Tela de preferências — deliberadamente enxuta.
struct PreferencesView: View {
    @ObservedObject var preferences: Preferences
    @ObservedObject var history: HistoryManager

    /// Aplica *Start with system* e devolve `false` se o sistema recusar.
    var onToggleLaunchAtLogin: (Bool) -> Bool
    /// Tenta registrar o atalho; `false` em caso de conflito.
    var onValidateShortcut: (HotKeyCombo) -> Bool

    @State private var launchError: String?
    /// Estado da permissão de Acessibilidade — o macOS não notifica mudanças,
    /// então reconsultamos enquanto a janela está aberta.
    @State private var isTrusted = Accessibility.isTrusted
    private let trustTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header

            card(title: "GERAL") {
                toggleRow(
                    title: "Iniciar com o sistema",
                    subtitle: "Abre o Clipboard automaticamente após o login.",
                    isOn: Binding(
                        get: { preferences.launchAtLogin },
                        set: { newValue in
                            if onToggleLaunchAtLogin(newValue) {
                                preferences.launchAtLogin = newValue
                                launchError = nil
                            } else {
                                launchError = "O macOS recusou a alteração. Verifique Ajustes › Geral › Itens de Início."
                            }
                        }
                    )
                )

                if let launchError {
                    Text(launchError)
                        .font(.system(size: 10.5))
                        .foregroundStyle(.orange)
                        .padding(.leading, 2)
                }

                Divider().opacity(0.4)

                toggleRow(
                    title: "Gravar histórico",
                    subtitle: preferences.recordHistory
                        ? "O histórico fica salvo em disco e sobrevive a reinícios."
                        : "Somente em memória: itens não fixados somem ao fechar o app.",
                    isOn: $preferences.recordHistory
                )

                Divider().opacity(0.4)

                pickerRow(
                    title: "Lembrar",
                    subtitle: "Itens não fixados mantidos no histórico.",
                    selection: $preferences.remember,
                    options: Preferences.rememberOptions
                )

                pickerRow(
                    title: "Exibir",
                    subtitle: "Itens recentes mostrados direto na lista.",
                    selection: $preferences.display,
                    options: preferences.availableDisplayOptions
                )
            }

            card(title: "ATALHO") {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Atalho global")
                            .font(.system(size: 12.5, weight: .medium))
                        Text("Abre o Clipboard de qualquer aplicativo.")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    ShortcutRecorder(combo: $preferences.hotKey, validate: onValidateShortcut)
                        .frame(width: 150, height: 24)
                }
                Text("Clique no campo e pressione a combinação desejada. ⎋ cancela.")
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)

                Divider().opacity(0.4)

                toggleRow(
                    title: "Colar ao selecionar",
                    subtitle: "Cola o item direto no app em foco, como o Windows + V.",
                    isOn: $preferences.pasteOnSelect
                )

                if preferences.pasteOnSelect && !isTrusted {
                    accessibilityWarning
                }
            }

            footer
        }
        .padding(20)
        .frame(width: 440)
        .background(VisualEffectBackground(material: .windowBackground, blending: .withinWindow))
        .onReceive(trustTimer) { _ in
            let current = Accessibility.isTrusted
            if current != isTrusted { isTrusted = current }
        }
    }

    /// Aviso acionável: sem Acessibilidade, o item é copiado mas não colado.
    ///
    /// O passo do reinício não é detalhe: o macOS decide o estado de confiança
    /// uma vez por processo, então conceder a permissão com o app aberto não
    /// tem efeito até reabri-lo — e é aí que parece "bugado".
    private var accessibilityWarning: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.orange)
                Text("Falta permissão de Acessibilidade — sem ela o item é copiado, mas não colado.")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }

            Text("1. Ative **Clipboard** em Ajustes › Privacidade e Segurança › Acessibilidade. Se já houver uma entrada antiga, remova-a com “−” e adicione de novo.\n2. Reabra o Clipboard — a permissão só passa a valer no próximo início.")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.leading, 19)

            HStack(spacing: 10) {
                Button("Abrir Ajustes…") {
                    Accessibility.request()
                    Accessibility.openSystemSettings()
                }
                Button("Reabrir o Clipboard") {
                    Accessibility.relaunchApp()
                }
            }
            .controlSize(.small)
            .font(.system(size: 10.5))
            .padding(.leading, 19)
        }
        .padding(8)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(Color.orange.opacity(0.12))
        )
    }

    // MARK: - Blocos

    private var header: some View {
        HStack(spacing: 10) {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Theme.accent.opacity(0.16))
                .frame(width: 34, height: 34)
                .overlay(
                    Image(systemName: "paperclip")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                )
            VStack(alignment: .leading, spacing: 1) {
                Text("Clipboard")
                    .font(.system(size: 15, weight: .semibold))
                Text("Versão \(AppInfo.version)")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    private func card<Content: View>(title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.system(size: 9.5, weight: .bold))
                .kerning(0.8)
                .foregroundStyle(.tertiary)
            VStack(alignment: .leading, spacing: 10) {
                content()
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )
        }
    }

    private func toggleRow(title: String, subtitle: String, isOn: Binding<Bool>) -> some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            Toggle("", isOn: isOn)
                .toggleStyle(.switch)
                .labelsHidden()
                .tint(Theme.accent)
        }
    }

    private func pickerRow(title: String, subtitle: String, selection: Binding<Int>, options: [Int]) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 12.5, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 10.5))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Picker("", selection: selection) {
                ForEach(options, id: \.self) { Text("\($0)").tag($0) }
            }
            .labelsHidden()
            .frame(width: 80)
        }
    }

    private var footer: some View {
        HStack(spacing: 6) {
            Image(systemName: "lock.shield")
                .font(.system(size: 10))
            Text(storageSummary)
            Spacer()
        }
        .font(.system(size: 10))
        .foregroundStyle(.tertiary)
    }

    /// Deixa visível o custo de armazenamento e reforça que tudo é local.
    private var storageSummary: String {
        let pinned = history.pinnedCount
        guard preferences.recordHistory else {
            return "Tudo local. \(pinned) fixados em disco · histórico apenas em memória."
        }
        return "Tudo local. \(pinned) fixados · \(history.storedCount) no histórico · \(history.persistentBytes.byteLabel) de \(Retention.maxBytes.byteLabel)."
    }
}
