import SwiftUI

@MainActor final class MihomoLiveFeed: ObservableObject {
    struct Entry: Identifiable { let id = UUID(); let time = Date(); let level: String; let text: String }
    @Published private(set) var traffic: MihomoJSON?
    @Published private(set) var entries: [Entry] = []
    @Published private(set) var error: String?
    @Published private(set) var receivedAt: Date?
    @Published private(set) var route = "正在连接…"
    private var generation = UUID()
    func clear() { entries = [] }
    func run(client: MihomoClient, logs: Bool, level: String = "info", secrets: [String]) async {
        let token = UUID(); generation = token; error = nil; traffic = nil; receivedAt = nil; route = "正在连接…"
        do {
            let operation = try await client.operation()
            guard token == generation else { return }
            route = operation.routeTitle
            try await operation.stream(.core, [logs ? "logs" : "traffic"], query: logs ? [.init(name: "level", value: level)] : []) { [weak self] line in
                guard let value = try MihomoPrivacy.frame(line) else { return }
                try await self?.accept(value, token: token, logs: logs, secrets: secrets)
            }
        } catch {
            if !Task.isCancelled, token == generation {
                self.error = (error as? LocalizedError)?.errorDescription ?? "实时连接中断，请重新连接。"
            }
        }
    }
    private func accept(_ value: MihomoJSON, token: UUID, logs: Bool, secrets: [String]) throws {
        try Task.checkCancellation()
        guard generation == token else { throw CancellationError() }
        if logs {
            guard !value["payload"].text.isEmpty else { return }
            entries.append(Entry(level: value["type"].text, text: MihomoPrivacy.text(value["payload"].text, secrets: secrets)))
            if entries.count > 300 { entries.removeFirst(entries.count - 300) }
        } else {
            guard value["up"].number != nil, value["down"].number != nil else { throw MihomoFailure(message: "流量数据格式无效。") }
            traffic = value
        }
        receivedAt = .now
    }
}

struct MihomoTrafficView: View {
    @ObservedObject var store: MihomoStore
    let active: Bool
    let onMode: () -> Void
    @StateObject private var feed = MihomoLiveFeed()
    @State private var nonce = UUID()
    private struct Key: Equatable { let active: Bool; let revision: UUID; let nonce: UUID }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                metric("↓ 下载", speed: feed.traffic?["down"].number, total: store.data["connections"]?["downloadTotal"].number)
                Spacer(minLength: 16)
                metric("↑ 上传", speed: feed.traffic?["up"].number, total: store.data["connections"]?["uploadTotal"].number)
            }
            if let error = feed.error {
                if !MihomoReadIssue.visible(store.errors, tab: .overview).contains(where: { $0.message == MihomoReadIssue.summary(error) }) {
                    MihomoNotice(text: MihomoReadIssue.summary(error), error: true)
                }
                Text(store.errors["connections"] == nil && store.updated["connections"] != nil
                     ? "实时流量已暂停，累计流量来自最近一次连接快照。"
                     : "实时流量已暂停，累计流量尚未更新。")
                    .font(.caption).foregroundStyle(.secondary)
                Button("重新连接实时流量") { nonce = UUID() }.font(.caption)
            } else {
                Text(feed.receivedAt.map { "实时流量 · " + $0.formatted(date: .omitted, time: .standard) } ?? "正在接收实时流量…").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            HStack {
                Text("运行模式 · " + (["rule": "规则", "global": "全局代理", "direct": "全部直连"][store.data["configs"]?["mode"].text ?? ""] ?? "未读取"))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("调整 ›", action: onMode).font(.caption)
            }
        }.mihomoCard()
        .task(id: Key(active: active, revision: store.revision, nonce: nonce)) {
            guard active, let connection = store.connection else { return }
            do { await feed.run(client: try MihomoStore.client(connection), logs: false, secrets: []) }
            catch { /* Connection validation errors are also shown by the snapshot refresh. */ }
        }
    }
    private func metric(_ title: String, speed: Double?, total: Double?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(speed.map { MihomoFormat.bytes($0) + "/s" } ?? "—").font(.title2.weight(.semibold)).monospacedDigit()
            Text("累计 " + (total.map(MihomoFormat.bytes) ?? "—")).font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct MihomoLogsView: View {
    @ObservedObject var store: MihomoStore
    @StateObject private var feed = MihomoLiveFeed()
    @State private var level = "info"
    @State private var search = ""
    @State private var paused = false
    @State private var nonce = UUID()
    @State private var error: String?
    @Environment(\.scenePhase) private var phase
    private struct Key: Equatable { let revision: UUID; let active: Bool; let level: String; let nonce: UUID }
    private var values: [MihomoLiveFeed.Entry] { feed.entries.filter { search.isEmpty || $0.text.localizedCaseInsensitiveContains(search) } }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                Picker("日志等级", selection: $level) { ForEach(["debug", "info", "warning", "error"], id: \.self) { Text($0).tag($0) } }.pickerStyle(.segmented)
                MihomoSearchField(title: "搜索已接收日志", text: $search)
                HStack {
                    Button(paused ? "继续接收" : "暂停接收") { paused.toggle() }
                    Spacer()
                    Button("重新连接") { nonce = UUID(); paused = false }
                    Button("清空") { feed.clear() }
                }.font(.caption)
                Text(feed.route + " · 仅本页保留最近 300 条；不补回暂停期间日志。URL 与配置凭据会隐藏，不写入应用日志。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let error = error ?? feed.error { MihomoNotice(text: error, error: true) }
                ForEach(values.reversed()) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.time.formatted(date: .omitted, time: .standard) + " · " + entry.level).font(.caption).foregroundStyle(.secondary)
                        Text(entry.text).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    }.mihomoCard()
                }
                if values.isEmpty { Text(paused ? "接收已暂停" : "等待内核产生符合等级的日志…").foregroundStyle(.secondary) }
            }.padding(20)
        }
        .task(id: Key(revision: store.revision, active: phase == .active && !paused, level: level, nonce: nonce)) {
            guard phase == .active, !paused, let connection = store.connection else { return }
            error = nil
            do {
                let secrets = [connection.secret, connection.controlToken] + connection.internet.headerSecrets + connection.local.headerSecrets + store.profiles.map { $0.raw["url"].text }
                await feed.run(client: try MihomoStore.client(connection), logs: true, level: level, secrets: secrets)
            } catch { self.error = error.localizedDescription }
        }
    }
}
