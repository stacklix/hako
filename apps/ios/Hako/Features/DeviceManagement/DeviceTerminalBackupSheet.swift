import SwiftUI

struct DeviceTerminalBackupSheet: View {
    @ObservedObject var store: DeviceSSHTerminalStore
    let operation: DeviceSSHTerminalStore.BackupOperation
    @State private var password = ""
    @State private var confirmation = ""
    @State private var working = false
    @State private var error: String?
    @State private var task: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss

    private var canSubmit: Bool {
        !password.isEmpty && password.utf16.count <= 1024 &&
            (operation == .pull || confirmation == password)
    }
    var body: some View {
        SettingsSheet(title: operation.title, hasChanges: !password.isEmpty, isBusy: working,
            saveEnabled: canSubmit, onSave: submit, saveInProgress: working,
            saveAccessibilityLabel: operation == .pull ? "解密并导入" : "加密并保存") {
            Form {
                Section {
                    HakoConnectionSecretInput(text: $password, label: "备份密码", wholeRowFocus: true)
                        .listRowInsets(EdgeInsets()).hakoFormRow()
                    if operation == .save {
                        HakoConnectionSecretInput(text: $confirmation, label: "再次输入备份密码", wholeRowFocus: true)
                            .listRowInsets(EdgeInsets()).hakoFormRow()
                    }
                } footer: {
                    Text(operation == .pull
                        ? "使用在 Sora Web 或 Hako 保存这份备份时设置的密码。相同连接 ID 会被覆盖，本机其他连接保留。"
                        : "与 Sora Web 共用同一份备份。使用本次密码加密当前连接并覆盖后台备份，无需旧密码。请保存好密码，后台无法找回。")
                }.disabled(working)
                if working { Section { ProgressView(store.syncStatus).hakoFormRow() } }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.orange).hakoFormRow() } }
            }.background(HakoFormKeyboardDismissal())
        }
        .privacySensitive()
        .onDisappear { task?.cancel(); password = ""; confirmation = "" }
    }
    private func submit() {
        guard canSubmit, !working else { return }
        working = true; error = nil
        task = Task {
            defer { working = false }
            do {
                try await store.synchronize(operation, password: password)
                password = ""; confirmation = ""; dismiss()
            } catch { if !Task.isCancelled { self.error = error.localizedDescription } }
        }
    }
}
