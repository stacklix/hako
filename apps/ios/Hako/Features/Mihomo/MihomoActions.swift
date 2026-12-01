import Foundation

enum MihomoAction: Identifiable, Sendable {
    case mode(String), select(group: String, node: String), delay(String)
    case refresh(MihomoProfile), apply(MihomoProfile, refresh: Bool), interval(MihomoProfile, Int)
    case importProfile(name: String, url: String), disconnect(String?), kernel(String), flush(String)
    var id: String { title }
    var title: String {
        switch self {
        case .mode: return "切换运行模式"
        case .select: return "选择节点"
        case .delay: return "测试策略组延迟"
        case .refresh: return "仅更新订阅"
        case .apply(_, let refresh): return refresh ? "更新并应用" : "应用已保存配置"
        case .interval: return "设置更新周期"
        case .importProfile: return "添加订阅"
        case .disconnect(let id): return id == nil ? "断开全部连接" : "断开连接"
        case .kernel(let command): return ["start": "启动内核", "stop": "停止内核", "restart": "重启内核"][command] ?? "内核操作"
        case .flush(let kind): return kind == "dns" ? "清理 DNS 缓存" : "清理 Fake-IP 缓存"
        }
    }
    var warning: String {
        switch self {
        case .apply: return "将合成并校验所选基础配置与启用的覆盖层，然后重启内核。现有连接可能短暂中断。"
        case .kernel: return "此操作影响远端内核，代理连接可能中断。"
        case .disconnect: return "将断开远端连接，应用可能自动重新建立连接。"
        case .mode: return "运行模式改变后，新连接将按所选模式处理。"
        case .select(let group, let node): return "将「\(group)」的当前选择切换为「\(node)」，并回查远端结果；其他策略组的选择不变。"
        case .flush: return "将清理远端缓存；后续请求会重新解析。服务端没有缓存条目回查接口。"
        default: return "确认执行此操作？"
        }
    }
}

extension MihomoOperation {
    func execute(_ action: MihomoAction) async throws -> String {
        var dispatched = false
        do {
            switch action {
            case .mode(let mode):
                guard ["rule", "global", "direct"].contains(mode) else { throw MihomoFailure(message: "运行模式无效。") }
                dispatched = true
                _ = try await call(.core, ["configs"], method: "PATCH", body: .fields(["mode": mode]))
                guard try await call(.core, ["configs"])["mode"].text == mode else { throw unverified() }
            case .select(let group, let node):
                let current = try await call(.core, ["proxies", group])
                guard current["type"].text == "Selector", current["all"].array?.contains(.string(node)) == true else {
                    throw MihomoFailure(message: "此策略组不能手动选择，或节点已不存在，请刷新。")
                }
                dispatched = true
                _ = try await call(.core, ["proxies", group], method: "PUT", body: .fields(["name": node]))
                guard try await call(.core, ["proxies", group])["now"].text == node else { throw unverified() }
            case .delay(let group):
                let result = try await call(.core, ["group", group, "delay"], query: [
                    URLQueryItem(name: "url", value: "https://www.gstatic.com/generate_204"), URLQueryItem(name: "timeout", value: "5000")])
                guard !result.object.isEmpty, result.object.values.allSatisfy({ $0.number != nil }) else { throw MihomoFailure(message: "延迟测试未返回有效结果。") }
                return "延迟测试返回 \(result.object.count) 个节点结果；0 表示超时或不可达。"
            case .refresh(let profile):
                guard profile.remote else { throw MihomoFailure(message: "仅远程配置可更新。") }
                let before = try await profiles().first(where: \.active)?.id
                dispatched = true
                let result = try await call(.control, ["profiles", profile.id, "refresh"], method: "POST")
                let after = try await profiles()
                guard result["id"].text == profile.id, result["updatedAt"].number != nil, let saved = after.first(where: { $0.id == profile.id }),
                      saved.raw["updatedAt"] == result["updatedAt"], after.first(where: \.active)?.id == before else { throw unverified() }
                return "订阅已下载保存，当前基础配置未切换；未请求应用或重启。"
            case .apply(let profile, let refresh):
                guard !profile.layer, !refresh || profile.remote else { throw MihomoFailure(message: "请选用基础配置。") }
                let before = try await call(.control, ["kernel", "status"])
                dispatched = true
                _ = try await call(.control, ["profiles", profile.id, refresh ? "refresh-and-activate" : "activate"], method: "POST")
                try await verifyKernel(command: "restart", before: before)
                guard try await profiles().first(where: \.active)?.id == profile.id else { throw unverified() }
            case .interval(let profile, let minutes):
                guard profile.remote, [0, 60, 360, 720, 1440].contains(minutes) else { throw MihomoFailure(message: "更新周期无效。") }
                dispatched = true
                _ = try await call(.control, ["profiles", profile.id], method: "PUT", body: .object(["updateInterval": .number(Double(minutes))]))
                guard try await profiles().first(where: { $0.id == profile.id })?.interval == minutes else { throw unverified() }
            case .importProfile(let name, let url):
                guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      let parts = URLComponents(string: url), ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
                      parts.host?.isEmpty == false, parts.user == nil, parts.password == nil else { throw MihomoFailure(message: "请填写名称和有效的 HTTP(S) 订阅地址。") }
                let before = try await profiles().first(where: \.active)?.id
                dispatched = true
                let result = try await call(.control, ["profiles", "import"], method: "POST", body: .fields(["name": name, "url": url]))
                let after = try await profiles()
                guard !result["id"].text.isEmpty, after.contains(where: { $0.id == result["id"].text && $0.remote }),
                      after.first(where: \.active)?.id == before else { throw unverified() }
                return "订阅已添加并回查，当前配置未切换。"
            case .disconnect(let id):
                let root = try await call(.core, ["connections"])
                guard let connections = root["connections"].array else { throw MihomoFailure(message: "连接快照格式无效。") }
                let ids = Set(connections.map { $0["id"].text }.filter { id == nil || $0 == id })
                dispatched = true
                _ = try await call(.core, ["connections"] + (id.map { [$0] } ?? []), method: "DELETE")
                guard let after = try await call(.core, ["connections"])["connections"].array,
                      !after.contains(where: { ids.contains($0["id"].text) }) else { throw unverified() }
                return "目标连接已断开并回查；新建立的连接不会被重复断开。"
            case .kernel(let command):
                guard ["start", "stop", "restart"].contains(command) else { throw MihomoFailure(message: "内核操作无效。") }
                let before = try await call(.control, ["kernel", "status"])
                dispatched = true
                _ = try await call(.control, ["kernel", command], method: "POST")
                try await verifyKernel(command: command, before: before)
            case .flush(let kind):
                guard ["dns", "fakeip"].contains(kind) else { throw MihomoFailure(message: "缓存类型无效。") }
                dispatched = true
                _ = try await call(.core, ["cache", kind, "flush"], method: "POST")
                return "服务端已确认清理请求；API 不提供缓存条目回查。"
            }
            return action.title + "完成，远端状态已核验。"
        } catch {
            if dispatched {
                let failure = error as? MihomoFailure
                if let status = failure?.status, (400..<500).contains(status) { throw error }
                throw MihomoFailure(message: "\(action.title)的最终结果未确认。请刷新远端状态后再操作；不会自动重发。", outcomeUnknown: true)
            }
            throw error
        }
    }
    private func unverified() -> MihomoFailure { MihomoFailure(message: "远端状态回查不匹配。", outcomeUnknown: true) }
    func verifyKernel(command: String, before: MihomoJSON) async throws {
        for attempt in 0..<8 {
            if attempt > 0 { try await Task.sleep(for: .seconds(1)) }
            guard let state = try? await call(.control, ["kernel", "status"]) else { continue }
            if command == "stop", state["status"].text == "stopped" { return }
            if command != "stop", state["status"].text == "running" {
                if command == "restart", state["pid"] == before["pid"], state["startedAt"] == before["startedAt"] { continue }
                if let version = try? await call(.core, ["version"]), !version["version"].text.isEmpty { return }
            }
        }
        throw unverified()
    }
}
