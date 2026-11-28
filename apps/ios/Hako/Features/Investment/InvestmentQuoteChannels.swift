import SwiftUI

struct InvestmentQuoteChannels: View {
    let open: (InvestmentChannelDefinition) -> Void

    var body: some View {
        ForEach(InvestmentChannelCatalog.all) { channel in
            Button { open(channel) } label: {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(channel.title).font(.body)
                        Text(channel.summary).font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let key = channel.credentialKey {
                        HakoCredentialStatus(key: key)
                    } else {
                        Text("无需密钥").font(.caption).foregroundStyle(.secondary)
                    }
                    InvestmentChevron()
                }
                .padding(.vertical, 4)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .investmentListRow()
            .accessibilityHint("查看调用图表、失败详情和接口用途")
        }
    }
}
