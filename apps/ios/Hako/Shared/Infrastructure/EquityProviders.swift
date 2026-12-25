import Foundation
import SwiftUI

/// One refresh uses one set of local credentials, including all history pages.
@MainActor final class EquityClient {
    private var signer: LongbridgeRequest?
    private let logSource: HakoLogSource
    init(source: HakoLogSource) { self.logSource = source }

    func longbridge(_ instrument: EquityInstrument, kind: LongbridgePrices.Kind,
                    from: String = "", through: String = "") async throws -> [EquityBar] {
        try await LongbridgePrices.read(instrument, kind: kind, from: from, through: through, send: sendLongbridge)
    }

    func dividendYields(symbols: Set<String>) async throws -> [String: Double] {
        try await LongbridgePrices.dividendYields(symbols: symbols, send: sendLongbridge)
    }

    private func sendLongbridge(_ operation: LongbridgePrices.Operation, body: [String: Any]) async throws -> Data {
        if signer == nil {
            signer = LongbridgeRequest(values: try HakoTokens.readGroup(containing: "longbridge.app-key"))
        }
        guard let signer else { throw LongbridgeRequest.Failure.missing }
        let request = try signer.make(operation, body: body)
        let secrets = Array(signer.values.values) + [request.value(forHTTPHeaderField: "X-Api-Signature") ?? ""]
        let (data, response) = try await HTTPTransport.data(for: request, source: logSource, secrets: secrets, logBody: false)
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw LongbridgeRequest.Failure.malformed }
        if status == 429 { throw LongbridgeRequest.Failure.limited }
        guard status == 200, data.count <= 4 << 20,
              let envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              envelope["code"] as? Int == 0, let value = envelope["data"] as? [String: Any]
        else { throw LongbridgeRequest.Failure.denied }
        return try JSONSerialization.data(withJSONObject: value)
    }
}

extension Notification.Name {
    static let equityProvidersChanged = Notification.Name("EquityProvidersChanged")
}

struct EquitySettingsButton: View {
    @State private var presented = false
    var body: some View {
        Button { presented = true } label: {
            HStack {
                Label("选择行情提供商", systemImage: "slider.horizontal.3")
                Spacer()
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("为 A 股、港股、美股和 ETF 分别选择行情提供商")
        .hakoFormRow()
        .sheet(isPresented: $presented) { EquitySettingsSheet() }
    }
}

private struct EquitySettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var original = EquitySettings()
    @State private var draft = EquitySettings()
    @State private var picking: EquitySettings.Group?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private var changed: Bool { draft != original }

    var body: some View {
        SettingsSheet(title: "行情提供商", hasChanges: changed, isBusy: picking != nil, saveEnabled: changed, onSave: save) {
            Form {
                Section {
                    ForEach(EquitySettings.groups, id: \.id) { group in
                        let name = draft.providers[group.id] == group.alternativeID ? group.alternativeTitle : "长桥"
                        Button { picking = group } label: {
                            HStack(spacing: 6) {
                                Text(group.title)
                                Spacer(minLength: 4)
                                Text(name).foregroundStyle(HakoStyle.muted)
                                Image(systemName: "chevron.up.chevron.down")
                                    .font(.caption.weight(.medium)).foregroundStyle(.tertiary)
                            }
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(group.title + " 行情提供商")
                        .accessibilityValue(name)
                        .hakoFormRow()
                    }
                } footer: {
                    if draft.providers["ETF"] == "regional" {
                        VStack(alignment: .leading, spacing: 7) {
                            Text("ETF 单独设置，不随上方股票选择变化。")
                            LabeledContent("沪深、港股 ETF", value: "Tushare Pro")
                            LabeledContent("美股 ETF", value: "Twelve Data")
                        }
                    } else {
                        Text("ETF 单独设置，沪深、港股和美股 ETF 均使用长桥。切换为「按上市市场」可使用原有接口。")
                    }
                }
                Section {
                    Text("金融数据的股价走势和区间涨跌幅使用前复权价，投资账本的股价图和估值使用实际价。")
                        .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
                } footer: {
                    Text("仅在本机生效，投资记账和金融数据共用。请在主应用设置的「金融 API Token」中管理凭据。")
                }
            }
        }
        .accessibilityHidden(picking != nil)
        .overlay(alignment: .bottom) {
            if let group = picking {
                Color(red: 0.03, green: 0.06, blue: 0.15).opacity(0.29)
                    .ignoresSafeArea()
                    .onTapGesture { picking = nil }
                    .accessibilityHidden(true)
                    .transition(.opacity)
                EquityProviderMenu(group: group, selected: draft.providers[group.id]) { choice in
                    if let choice { draft.providers[group.id] = choice }
                    picking = nil
                }
                .padding(10)
                .transition(reduceMotion ? .opacity : .move(edge: .bottom))
            }
        }
        .animation(.easeOut(duration: 0.2), value: picking?.id)
    }

    private func save() {
        draft.save()
        original = draft
        NotificationCenter.default.post(name: .equityProvidersChanged, object: nil)
        dismiss()
    }
}

private struct EquityProviderMenu: View {
    let group: EquitySettings.Group
    let selected: String?
    let finish: (String?) -> Void

    var body: some View {
        ViewThatFits(in: .vertical) {
            panel.fixedSize(horizontal: false, vertical: true)
            ScrollView { panel }
        }
        .background(Color(uiColor: .systemGroupedBackground), in: RoundedRectangle(cornerRadius: 26))
        .accessibilityAction(.escape) { finish(nil) }
    }

    private var panel: some View {
        VStack(spacing: 10) {
            Text(group.title + " 行情提供商")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)
            VStack(spacing: 0) {
                option("longbridge", "长桥", "模拟账户 · 本机凭据")
                Divider().padding(.leading, 16)
                option(group.alternativeID, group.alternativeTitle, group.alternativeID == "regional"
                       ? "沪深、港股 ETF 使用 Tushare Pro\n美股 ETF 使用 Twelve Data"
                       : "使用已配置的 " + group.alternativeTitle + " 凭据")
            }
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 19))
            Button { finish(nil) } label: {
                Text("取消").font(.body.weight(.semibold)).foregroundStyle(.blue)
                    .frame(maxWidth: .infinity, minHeight: 48)
                    .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 16)
    }

    private func option(_ id: String, _ title: String, _ detail: String) -> some View {
        let active = selected == id
        return Button { finish(id) } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(active ? Color.blue : .primary)
                    Text(detail).font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if active {
                    Image(systemName: "checkmark").font(.body.weight(.semibold)).foregroundStyle(.blue)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 57)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
