import Combine
import Foundation

@MainActor
final class InvestmentExpenseStore: ObservableObject {
    @Published private(set) var data: ExpenseMonth?
    @Published private(set) var busy = false
    @Published private(set) var loadError: String?
    private let auth: any AuthenticatedServerAccess
    private var context: String?
    private var observer: AnyCancellable?

    init(authentication: (any AuthenticatedServerAccess)? = nil) {
        auth = authentication ?? AuthenticatedServerService.shared
        observer = auth.changes.sink { [weak self] in
            Task { @MainActor in
                guard let self, let context = self.context, context != self.auth.requestContext else { return }
                self.data = nil
                self.context = nil
                self.loadError = "登录状态已变化，请重新读取支出。"
            }
        }
    }

    func load(_ month: String) async {
        do { try await request(month: month, change: nil) }
        catch is CancellationError { }
        catch { loadError = error.localizedDescription }
    }

    func save(_ change: ExpenseChange) async throws {
        guard let data, auth.requestContext == context else {
            throw InvestmentError.invalid("登录状态已变化，请重新读取支出。")
        }
        var month = data.month
        if case let .save(entry) = change { month = String(entry.day.prefix(7)) }
        try await request(month: month, change: change)
    }

    func saveBudget(_ budget: ExpenseBudget, for original: ExpenseMonth) async throws {
        guard data?.month == original.month, data?.revision == original.revision else {
            throw InvestmentError.invalid("支出已更新，请关闭表单后重新核对预算。")
        }
        try await save(.saveBudget(budget))
    }

    func previewMonth(_ month: String) async throws -> ExpenseMonth {
        guard let context, auth.requestContext == context, auth.authenticated, !auth.logoutPending else {
            throw CancellationError()
        }
        return try await send(nil, month: month, revision: 0, session: context)
    }

    private func send(_ mutation: ExpenseChange?, month: String, revision: Int64, session: String) async throws -> ExpenseMonth {
        try Task.checkCancellation()
        guard session == auth.requestContext else { throw CancellationError() }
        let body = try mutation?.payload(revision: revision)
        let bytes = try await auth.send("/api/v1/investment/expenses/" + month,
                                        method: mutation == nil ? "GET" : "POST", body: body, logSource: .hako)
        let value = try await Task.detached { try ExpenseMonth.decodeResponse(bytes) }.value
        guard session == auth.requestContext else { throw CancellationError() }
        guard value.month == month else { throw InvestmentError.invalid("支出月份不一致，请重新读取。") }
        return value
    }

    private func request(month: String, change: ExpenseChange?) async throws {
        guard !busy else { throw InvestmentError.invalid("正在同步支出，请稍后再试。") }
        busy = true
        defer { busy = false }
        if change == nil {
            loadError = nil
            await auth.restore()
            try Task.checkCancellation()
        }
        guard auth.authenticated, !auth.logoutPending else { throw InvestmentError.invalid("请先登录 Hako。") }
        let session = auth.requestContext
        do {
            var value = try await send(change, month: month, revision: data?.revision ?? 0, session: session)
            if change == nil, let initial = value.initialCategories() {
                do {
                    value = try await send(.addCategories(initial), month: month, revision: value.revision, session: session)
                } catch let error as ServerHTTPError where error.status == 409 {
                    // Another device wrote first. Accept its state without retrying the write.
                    value = try await send(nil, month: month, revision: 0, session: session)
                } catch let error as ServerHTTPError where error.status == 400 {
                    throw InvestmentError.invalid("服务端拒绝初始化默认分类，请确认 Sora 已升级至 0.20.0 或更高版本。")
                }
            }
            context = session
            data = value
            loadError = nil
        } catch let error as ServerHTTPError where error.status == 409 {
            throw InvestmentError.invalid("支出已在其他设备上更新。请关闭表单并下拉刷新，再核对后保存。")
        } catch let error as ServerHTTPError where error.status == 404 {
            throw InvestmentError.invalid("服务端尚未提供支出接口，请升级到 Sora 0.20.0 或更高版本。")
        } catch let error as ServerHTTPError where error.status == 400 {
            guard case .saveBudget = change else {
                if error.code == "invalid_expense" { throw InvestmentError.invalid("请核对金额、日期、分类和标签，名称不能重复。") }
                throw error
            }
            throw InvestmentError.invalid("请核对预算月份、分类及金额，确认服务端已升级至 Sora 0.20.1 或更高版本。")
        }
    }
}

extension ExpenseMonth {
    static func decodeResponse(_ bytes: Data) throws -> ExpenseMonth {
        do {
            return try JSONDecoder().decode(Self.self, from: bytes)
        } catch DecodingError.typeMismatch(_, let context) where context.codingPath.last?.stringValue == "color" {
            throw InvestmentError.invalid("支出颜色格式不匹配，请先将 Sora 更新至 0.20.0 或更高版本。")
        }
    }
}
