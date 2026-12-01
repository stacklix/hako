import SwiftUI

struct MihomoResetScheduleView: View {
    @ObservedObject var store: MihomoStore
    let connectionID: String
    let profile: MihomoProfile
    private let initial: MihomoResetSchedule?
    @State private var enabled: Bool
    @State private var dayText: String
    @State private var time: Date
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    init(store: MihomoStore, connectionID: String, profile: MihomoProfile) {
        self.store = store; self.connectionID = connectionID; self.profile = profile
        initial = store.resetPreferences.schedule(connectionID: connectionID, profileID: profile.id)
        _enabled = State(initialValue: initial != nil)
        _dayText = State(initialValue: initial.map { String($0.day) } ?? "")
        _time = State(initialValue: Calendar.current.date(bySettingHour: initial?.hour ?? 0, minute: initial?.minute ?? 0, second: 0, of: .now) ?? .now)
    }
    private var draft: MihomoResetSchedule? {
        guard enabled else { return nil }
        return try? parsedSchedule()
    }
    private func parsedSchedule() throws -> MihomoResetSchedule {
        let clock = Calendar.current.dateComponents([.hour, .minute], from: time)
        return try MihomoResetSchedule.parse(day: dayText, hour: clock.hour ?? 0, minute: clock.minute ?? 0)
    }
    private var hasChanges: Bool {
        enabled != (initial != nil) || dayText != (initial.map { String($0.day) } ?? "") || draft != initial
    }
    var body: some View {
        SettingsSheet(title: "重置时间", hasChanges: hasChanges, isBusy: store.busy,
                      saveEnabled: store.resetPreferenceError == nil && (!enabled || draft != nil), onSave: save) {
            Form {
                Section {
                    LabeledContent("订阅", value: profile.name)
                    LabeledContent("自动获取", value: "当前 API 未提供重置周期")
                } footer: { Text("服务端目前仅返回已用量、总量和到期时间。到期日、订阅更新时间不代表流量重置日。") }
                Section {
                    Toggle("启用手动配置", isOn: $enabled)
                    if enabled {
                        HakoFormTextInput(title: "每月重置日", placeholder: "输入1至31", text: $dayText, keyboard: .numberPad)
                        if !dayText.isEmpty, draft == nil {
                            Text("请输入1至31之间的整数。").font(.footnote).foregroundStyle(.red)
                        }
                        DatePicker("重置时间", selection: $time, displayedComponents: .hourAndMinute)
                    }
                } header: { Text("手动重置周期") } footer: { Text("每月重置日需手动填写，无默认值。按设备本地时区计算；月份没有所选日期时使用该月最后一天。只保存此实例下这一订阅的本地显示设置，不更改服务端配额或刷新计划。") }
                if let message = store.resetPreferenceError {
                    Section {
                        MihomoNotice(text: message, error: true)
                        Button("重新读取重置设置") {
                            store.loadResetPreferences()
                            if store.resetPreferenceError == nil { dismiss() }
                        }
                    }
                }
                if let error { Section { MihomoNotice(text: error, error: true) } }
            }.disabled(store.busy)
        }
    }
    private func save() {
        do {
            let schedule = enabled ? try parsedSchedule() : nil
            try store.saveResetSchedule(schedule, connectionID: connectionID, profileID: profile.id)
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
