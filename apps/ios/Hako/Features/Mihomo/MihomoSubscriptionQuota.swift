import SwiftUI

struct MihomoSubscriptionQuota: View {
    @ObservedObject var store: MihomoStore
    let profile: MihomoProfile
    var showsName = false
    var onOpenProfile: (() -> Void)?
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var details = false
    @State private var editingReset = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 60)) { timeline in
            let schedule = store.resetSchedule(profileID: profile.id)
            let usage = MihomoSubscriptionUsage(profile: profile, now: timeline.date, schedule: schedule)
            Group {
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 16) {
                        values(usage)
                        if profile.remote { ringButton(usage).frame(maxWidth: .infinity, alignment: .trailing) }
                    }
                } else {
                    HStack(spacing: 16) {
                        values(usage)
                        if profile.remote { ringButton(usage) }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
                .sheet(isPresented: $details) {
                    SettingsSheet(title: "剩余流量与重置时间") {
                        Form {
                            Section {
                                LabeledContent("剩余流量", value: quota(usage))
                                LabeledContent("自动获取", value: "当前 API 未提供重置周期")
                                LabeledContent("重置周期", value: schedule?.description ?? "未设置")
                                if let reset = usage.resetDate {
                                    LabeledContent("下次重置", value: reset.formatted(date: .abbreviated, time: .omitted))
                                }
                                LabeledContent("剩余时间", value: usage.countdown)
                                LabeledContent("到期日期", value: expiration(usage))
                            } footer: { Text("外环表示剩余流量，内环表示本周期剩余时间；提前到期时以实际到期日为准。流量配额来自上次订阅响应。") }
                            Section { Button("配置重置时间") { editingReset = true } }
                            if let error = store.resetPreferenceError {
                                Section { MihomoNotice(text: error, error: true); Button("重新读取重置设置") { store.loadResetPreferences() } }
                            }
                        }
                    }
                    .sheet(isPresented: $editingReset) {
                        if let connectionID = store.connection?.id {
                            MihomoResetScheduleView(store: store, connectionID: connectionID, profile: profile)
                        }
                    }
                }
        }
    }
    private func values(_ usage: MihomoSubscriptionUsage) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if showsName {
                if let onOpenProfile {
                    Button(action: onOpenProfile) { name }.buttonStyle(.plain)
                        .accessibilityLabel("查看 \(profile.name) 配置详情")
                } else { name }
            }
            Text(quota(usage)).font(.subheadline).monospacedDigit()
            VStack(alignment: .leading, spacing: 6) {
                if profile.remote { Text(resetDescription(usage)) }
                Text(expiration(usage))
            }.font(.caption).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
    private var name: some View {
        HStack(spacing: 10) {
            Image(systemName: profile.active ? "checkmark.circle.fill" : "circle")
                .accessibilityLabel(profile.active ? "使用中" : "未应用")
            Text(profile.name)
        }.font(.headline).foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    }
    private func quota(_ usage: MihomoSubscriptionUsage) -> String {
        guard let remaining = usage.remainingBytes, let total = usage.totalBytes else { return "服务端未提供流量配额" }
        return "剩余 \(MihomoFormat.bytes(remaining)) / \(MihomoFormat.bytes(total))"
    }
    private func expiration(_ usage: MihomoSubscriptionUsage) -> String {
        usage.expiration.map { $0.formatted(date: .abbreviated, time: .omitted) + " 到期" } ?? "未提供到期时间"
    }
    private func resetDescription(_ usage: MihomoSubscriptionUsage) -> String {
        guard let reset = usage.resetDate else {
            return store.resetPreferenceError != nil ? "重置设置读取失败 · 点圆环重试" : "未提供重置时间 · 点圆环设置"
        }
        if usage.remainingTime == 0 { return "订阅已到期" }
        let resetText = reset.formatted(.dateTime.month().day()) + "重置"
        if let expiration = usage.expiration, expiration < reset {
            return resetText + " · " + usage.countdown + "后到期"
        }
        return resetText + " · 剩余" + usage.countdown
    }
    private func ringButton(_ usage: MihomoSubscriptionUsage) -> some View {
        Button { details = true } label: {
            let size = 72.0, stroke = size * 0.075
            ZStack {
                ring(fraction: usage.remainingFraction, color: .green, stroke: stroke)
                ring(fraction: usage.remainingTimeFraction, color: .blue, stroke: stroke)
                    .padding(size * 0.2)
            }.padding(stroke / 2).frame(width: size, height: size).accessibilityHidden(true)
        }.buttonStyle(.plain).accessibilityLabel("查看剩余流量和重置时间")
    }
    private func ring(fraction: Double?, color: Color, stroke: Double) -> some View {
        ZStack {
            Circle().stroke(MihomoStyle.line, lineWidth: stroke)
            if let fraction, fraction > 0 {
                Circle().trim(from: 1 - min(1, max(0, fraction)), to: 1)
                    .stroke(color, style: StrokeStyle(lineWidth: stroke, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
        }
    }
}
