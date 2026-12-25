import SwiftUI

// Owned by the page rather than its lazy List cell. Scrolling the header off
// screen must neither cancel the request nor start another quota read.
@MainActor final class WorkshopQuotaState: ObservableObject {
    @Published var cached: WorkshopQuotaCacheEntry?
    @Published var identity = ""
    @Published private(set) var quotaError: String?
    @Published private(set) var fetching = false
    private var refreshID = UUID()
    private var expiration: Task<Void, Never>?
    @Published var displayedAt = Date.now
    @Published private(set) var usage: WorkshopUsageReport?
    @Published private(set) var usageIdentity = ""
    @Published private(set) var usageFetching = false
    @Published private(set) var usageError: String?
    private var usageRequest = UUID()

    func refreshUsage(store: WorkshopStore, agent: WorkshopAgent) async {
        let ticket = store.scope, identity = store.scope + "|" + agent.id
        guard !Task.isCancelled else { return }
        let request = UUID()
        usageRequest = request
        if usageIdentity != identity { usage = nil }
        usageIdentity = identity; usageError = nil; usageFetching = true
        defer { if usageRequest == request { usageFetching = false } }
        async let remote = readAccount(store: store, agent: agent)
        async let computer = readComputer(store: store, agent: agent)
        let (account, local) = await (remote, computer)
        guard !Task.isCancelled, ticket == store.scope, usageRequest == request else { return }
        usage = WorkshopUsageReport(account: account.0, local: local.0)
        let errors = [account.1, local.1].compactMap { $0 }
        usageError = errors.isEmpty ? nil : errors.joined(separator: "\n")
    }

    private func readAccount(store: WorkshopStore, agent: WorkshopAgent) async -> (WorkshopAccountTokens?, String?) {
        do {
            let result: WorkshopAccountTokens = try await store.call(agent, "account.tokens.read")
            guard result.isValid else { return (nil, "OpenAI 返回的每日 Token 数据不完整或格式无效。") }
            return (result, nil)
        } catch { return (nil, "账号 Token 读取失败。" + error.localizedDescription) }
    }

    private func readComputer(store: WorkshopStore, agent: WorkshopAgent) async -> (WorkshopUsageSnapshot?, String?) {
        do { return (try await store.codexUsage(agent), nil) }
        catch { return (nil, "本机统计读取失败。" + error.localizedDescription) }
    }

    func refresh(store: WorkshopStore, agent: WorkshopAgent, clearCache: Bool) async {
        guard !Task.isCancelled else { return }
        let request = UUID()
        refreshID = request
        fetching = true
        defer { if refreshID == request { fetching = false } }
        let ticket = store.scope
        let account = store.settingsAccount + "|" + agent.id
        identity = account
        quotaError = nil
        if clearCache {
            display(nil)
            do { try await store.clearCachedQuota(for: agent.id) }
            catch { HakoLog.record(.codeWorkshop, .warning, "额度缓存无法清空", detail: WorkshopSocketDiagnostics.error(error)) }
            guard !Task.isCancelled, refreshID == request, ticket == store.scope else { return }
        }
        display(store.cachedQuota(for: agent.id))
        if cached == nil {
            let entry = await store.loadCachedQuota(for: agent.id)
            guard !Task.isCancelled, refreshID == request, ticket == store.scope else { return }
            display(entry)
        }
        do {
            let result = try await readQuota(store: store, agent: agent, request: request)
            try Task.checkCancellation()
            guard refreshID == request, ticket == store.scope else { return }
            guard !result.buckets.isEmpty else {
                quotaError = "OpenAI 暂未返回额度或 Credits，请检查电脑上的 Codex 登录状态。"
                return
            }
            let entry = WorkshopQuotaCacheEntry(value: result, cachedAt: .now)
            display(entry)
            store.cacheQuota(entry, for: agent.id)
        } catch {
            guard !Task.isCancelled, refreshID == request, ticket == store.scope else { return }
            display(cached)
            quotaError = "额度刷新失败。" + error.localizedDescription
        }
    }

    private func readQuota(store: WorkshopStore, agent: WorkshopAgent, request: UUID) async throws -> WorkshopQuotaSnapshot {
        do { return try await store.call(agent, "account.limits.read") }
        catch {
            let code = (error as? WorkshopFailure)?.code ?? ""
            guard WorkshopReadIssue.needsNewConnection(error) ||
                    ["query_timeout", "workshop_timeout", "codex_connection_closed", "account_read_failed"].contains(code)
            else { throw error }
            try await Task.sleep(for: .seconds(1))
            guard refreshID == request else { throw CancellationError() }
            return try await store.call(agent, "account.limits.read")
        }
    }

    private func display(_ entry: WorkshopQuotaCacheEntry?) {
        expiration?.cancel(); expiration = nil
        displayedAt = .now
        cached = entry?.snapshot(at: displayedAt) == nil ? nil : entry
        guard let cached else { return }
        let expiry = cached.expiresAt
        expiration = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, expiry.timeIntervalSinceNow))) }
            catch { return }
            guard !Task.isCancelled, self?.cached?.cachedAt == cached.cachedAt else { return }
            self?.cached = nil
        }
    }

    deinit { expiration?.cancel() }
}
