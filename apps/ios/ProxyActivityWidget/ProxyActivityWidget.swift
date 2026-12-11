import ActivityKit
import SwiftUI
import WidgetKit

@main struct ProxyActivityWidgets: WidgetBundle {
    var body: some Widget { ProxyConnectionActivity() }
}

struct ProxyConnectionActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ProxyActivityAttributes.self) { context in
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label("全局代理", systemImage: "network").font(.headline)
                    Spacer()
                    status(context)
                }
                HStack(alignment: .center, spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(context.state.client).font(.subheadline.weight(.medium)).lineLimit(1)
                        Text(context.state.address).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        Text("\(context.state.scope) · \(context.state.protocolName)").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                    stop(context)
                }
                HStack(spacing: 5) {
                    Text("开始于")
                    Text(context.attributes.startedAt, style: .time).monospacedDigit()
                    Spacer(minLength: 8)
                    Text("打开应用更新状态")
                }.font(.caption).foregroundStyle(.secondary)
            }
            .padding(16)
            .activityBackgroundTint(Color(uiColor: .secondarySystemBackground))
            .activitySystemActionForegroundColor(.primary)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("全局代理", systemImage: "network").font(.headline)
                }
                DynamicIslandExpandedRegion(.trailing) { status(context) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(context.state.client).lineLimit(1)
                            Text("\(context.state.scope) · \(context.state.protocolName)").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        stop(context)
                    }.padding(.top, 6)
                }
            } compactLeading: {
                Image(systemName: "network")
            } compactTrailing: {
                Image(systemName: stopNeedsRetry(context) ? "exclamationmark.circle" : context.state.phase == .stopping ? "ellipsis.circle" : "clock")
                    .foregroundStyle(stopNeedsRetry(context) ? Color.orange : Color.secondary)
                    .accessibilityLabel(context.state.title(stale: context.isStale))
            } minimal: {
                Image(systemName: "network")
            }
        }
    }

    private func status(_ context: ActivityViewContext<ProxyActivityAttributes>) -> some View {
        Text(context.state.title(stale: context.isStale)).font(.caption.weight(.medium))
            .foregroundStyle(stopNeedsRetry(context) ? Color.orange : Color.secondary)
    }

    private func stopNeedsRetry(_ context: ActivityViewContext<ProxyActivityAttributes>) -> Bool {
        context.state.phase == .stopUnconfirmed || (context.state.phase == .stopping && context.isStale)
    }

    private func stop(_ context: ActivityViewContext<ProxyActivityAttributes>) -> some View {
        Button(intent: StopGlobalProxyIntent()) {
            Label(context.state.phase == .stopping && !context.isStale ? "正在关闭" : "关闭代理", systemImage: "power").font(.subheadline.weight(.medium))
                .padding(.horizontal, 8).padding(.vertical, 6)
        }
        .buttonStyle(.bordered).buttonBorderShape(.roundedRectangle(radius: 11))
        .tint(.red).disabled(!context.isStale && !context.state.canStop)
        .accessibilityLabel("关闭全局代理")
    }
}
