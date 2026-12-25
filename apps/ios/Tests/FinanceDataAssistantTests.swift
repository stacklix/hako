import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main struct FinanceDataAssistantTests {
    static func main() async throws {
        try await longConversation()
        try arguments()
        try paginationAndAggregates()
        try privacy()
        try providerSelection()
        try await transport()
        print("Data assistant: configured provider routing, source/time metadata, API parsing, query limits, missing values, aggregates and credential redaction passed")
    }
    @MainActor static func longConversation() async throws {
        var config = LanguageModelConfiguration(format: .openAI, model: "fixture", token: "fixture")
        config.contextWindow = 16_000
        let client = LanguageModelClient(configuration: config, transport: { request in
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["tools"] == nil)
            let prompt = AssistantToolJSON.encode(body["messages"]!)!
            precondition(!prompt.contains("private-input") && !prompt.contains("reasoning-only"))
            return .init(events: AsyncThrowingStream { events in
                events.yield(.sent)
                events.yield(.response(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                    headerFields: ["Content-Type": "text/event-stream"])!))
                let event = #"{"choices":[{"index":0,"delta":{"content":"只保留统计结果"},"finish_reason":"stop"}]}"#
                events.yield(.data(Data(("data: " + event + "\n\ndata: [DONE]\n\n").utf8)))
                events.finish()
            })
        })
        let skills = FinanceDataTools.skills()
        precondition(skills.available.map(\.name) == ["load_skills", "list_data_sources", "read_cached_data"])
        precondition((try? skills.load(["skills": ["market", "logs"]])) == nil && skills.loaded.isEmpty)
        let load = LanguageModelCall(id: "select", name: "load_skills", arguments: ["skills": ["macro", "financials", "charts"]])
        let chat = AssistantQueryChat()
        chat.history = (0..<24).map { i in
            [client.userMessage("轮次\(i)" + String(repeating: "数据", count: 260)),
             ["role":"assistant", "content":"private-input", "reasoning_content":"reasoning-only"]]
        }
        let call = LanguageModelCall(id: "lookup", name: FinanceDataTools.sources.name, arguments: [:])
        var record = FinanceDataToolCall(call: call, inputs: [])
        var batches = 0, runs = 0, saves = 0
        try await chat.query(client: client, user: client.userMessage("继续核对"), retry: false,
            system: "只读", skills: skills, runtime: "动态时间", summaryRules: "保留时间范围",
            ensure: {}, summarizing: { batches += 1 }, filter: { $0.replacingOccurrences(of: "private-input", with: "hidden") },
            complete: { messages, tools, continuing in
                let wire = AssistantToolJSON.encode(messages)!
                precondition(wire.contains("只保留统计结果") && wire.contains("继续核对") && wire.contains("轮次23"))
                if !continuing {
                    precondition(tools.count == 3 && wire.contains("动态时间") && !wire.contains("统计期"))
                    return .init(message: ["role":"assistant", "content":"选择"], text: "", calls: [load])
                }
                if runs == 0 {
                    precondition(tools.filter { $0.name == FinanceDataTools.api.name }.count == 1)
                    precondition(!tools.contains { $0.name == FinanceDataTools.prices.name })
                    precondition(tools.contains { $0.name == FinanceDataTools.analyze.name })
                    precondition(wire.contains("统计期") && wire.contains("分组展示") && wire.contains("已接收"))
                    return .init(message: ["role":"assistant", "content":"查询"], text: "", calls: [call])
                }
                precondition(tools.last?.name == "read_tool_history" && wire.contains("样本"))
                return .init(message: ["role":"assistant","content":"核对完毕"], text: "核对完毕", calls: [], inputTokens: 7500)
            }, receive: { $0.messages }, execute: { action in
                if action.name == load.name { return try skills.load(action.arguments!) }
                runs += 1
                record.finish(result: #"{"source":"样本","returned_rows":2}"#, elapsed: 0)
                chat.memory.remember(record)
                return record.result!
            }, save: { saves += 1 })
        precondition(runs == 1 && batches > 0 && saves >= 3 && chat.history.count < 24 && chat.history.count > 1)
        let stored = String(decoding: try chat.encoded(), as: UTF8.self)
        precondition(!stored.contains("动态时间") && !stored.contains("统计期"))
        let snapshot = FinanceDataConversation(messages: [], history: try chat.encoded(), modelKey: "fixture", memory: chat.memory)
        let bytes = try PropertyListEncoder().encode(snapshot)
        let saved = try PropertyListDecoder().decode(FinanceDataConversation.self, from: bytes)
        let resumed = AssistantQueryChat()
        try resumed.restore(saved.history, memory: saved.memory)
        precondition(resumed.memory.usage?.reported == 7500 && resumed.memory.summary == "只保留统计结果")
        let size = resumed.history.count
        try await resumed.query(client: client, user: client.userMessage("重试"), retry: true,
            system: "只读", skills: FinanceDataTools.skills(), runtime: "新的时间", summaryRules: "", ensure: {}, summarizing: { preconditionFailure("重复摘要") },
            complete: { input, tools, _ in
                precondition(tools.count == 4 && !AssistantToolJSON.encode(input)!.contains("核对完毕") && !tools.contains { $0.name == FinanceDataTools.api.name })
                return .init(message: ["role":"assistant", "content":"ok"], text: "ok", calls: [])
            }, receive: { $0.messages }, execute: { _ in preconditionFailure("重复执行了工具") }, save: {})
        precondition(resumed.history.count == size)
        do {
            try await AssistantHarness.run(client: client, exchange: [], limit: 1, request: { _, _ in
                .init(message: [:], text: "", calls: [call, call])
            }, receive: { $0.messages }, execute: { _ in preconditionFailure("重复 ID") }, checkpoint: { _ in false })
            preconditionFailure()
        } catch LanguageModelError.unreadable {}
        print("Shared chat: model summaries, result lookup, restart, retry and tool batch isolation passed")
    }

    static func invalid(_ operation: () throws -> Void) {
        do { try operation(); preconditionFailure("Expected validation to fail") } catch { }
    }
    static func arguments() throws {
        for tool in FinanceDataTools.all {
            precondition(Set(tool.required).isSubset(of: tool.properties.keys), "\(tool.name) requires an undeclared argument")
        }
        precondition(FinanceDataTools.api.required == ["endpoint"])
        precondition(!FinanceDataTools.api.properties.keys.contains("provider"))
        precondition(!FinanceDataTools.prices.properties.keys.contains("provider"))
        let query = try FinanceDataAPI.Query(["provider": "tushare", "endpoint": "cn_gdp", "parameters": ["start_q": "202601", "end_q": "202604"], "limit": 10])
        precondition(query.parameters["limit"] == "10" && query.endpoint == "cn_gdp")
        for endpoint in ["../daily", "https://example.invalid/daily", "daily?token=x", "/daily"] {
            invalid { _ = try FinanceDataAPI.Query(["provider": "tushare", "endpoint": endpoint]) }
        }
        invalid { _ = try FinanceDataAPI.Query(["provider": "tushare", "endpoint": "cn_cpi", "parameters": ["token": "private"]]) }
        invalid { _ = try FinanceDataAPI.Query(["provider": "tushare", "endpoint": "cn_cpi", "limit": true]) }
        invalid { _ = try FinanceDataAPI.Query(["provider": "tushare", "endpoint": "cn_cpi", "limit": 201]) }
        invalid { _ = try FinanceDataAPI.Query(["provider": "tushare", "endpoint": "income", "fields": "revenue"]) }
    }
    static func paginationAndAggregates() throws {
        let data = FinanceDataDataset(title: "测试指标", source: "隔离测试数据源", fetchedAt: Date(timeIntervalSince1970: 1000), dateField: "date", rows: [
            ["date": .text("20260101"), "value": .number(10), "group": .text("A")],
            ["date": .text("2026-01-02"), "value": .number(20), "group": .text("A")],
            ["date": .text("20260103"), "value": .null, "group": .text("A")],
            ["date": .text("20260104"), "value": .number(50), "group": .text("B")]
        ], notice: "仅已接收数据")
        let page = try object(FinanceDataTools.page(data, id: "sample", args: ["from": "2026-01-02", "through": "20260103", "limit": 1]))
        precondition(page["source"] as? String == data.source && page["returned_rows"] as? Int == 1)
        precondition(page["has_more_received_rows"] as? Bool == true && page["matching_received_rows"] as? Int == 2)
        precondition(page["fetched_at"] as? String == data.fetchedAt.ISO8601Format())
        let sum = try object(FinanceDataTools.aggregate(data, id: "sample", args: ["operation": "sum", "field": "value", "filters": ["group": "A"]]))
        let values = sum["results"] as! [[String: Any]]
        precondition(values[0]["value"] as? Double == 30 && values[0]["missing_or_non_numeric_rows"] as? Int == 1)
        let empty = try object(FinanceDataTools.aggregate(data, id: "sample", args: ["operation": "average", "field": "absent"]))
        precondition((empty["results"] as! [[String: Any]])[0]["value"] is NSNull)
        invalid { _ = try FinanceDataTools.page(data, id: "sample", args: ["from": "2026-02-30"]) }
        invalid { _ = try FinanceDataTools.page(data, id: "sample", args: ["from": "20260103", "through": "20260101"]) }
    }
    static func privacy() throws {
        let row = FinanceDataPrivacy.row(["api_key": .text("private"), "data": .object(["authorization": .text("private"), "message": .text("echo private")])], secrets: ["private"])
        precondition(row["api_key"] == nil && row["data"]?.object?["authorization"] == nil)
        precondition(row["data"]?.object?["message"]?.text == "echo [已隐藏]")
    }
    static func providerSelection() throws {
        let name = "finance-data-tests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        var settings = EquitySettings(defaults: defaults)
        settings.providers = ["CN_A": "tushare", "HK": "longbridge", "US": "twelve", "ETF": "regional"]
        settings.save(defaults: defaults)
        let saved = EquitySettings(defaults: defaults)
        let cn = EquityInstrument(market: "CN_A", symbol: "600000", exchange: "SH", currency: "CNY", assetType: "stock")
        let us = EquityInstrument(market: "US", symbol: "AAPL", exchange: "NASDAQ", currency: "USD", assetType: "etf")
        precondition(saved.provider(cn) == "tushare" && saved.provider(us) == "twelve")
        precondition(saved.provider(.init(market: "HK", symbol: "700", exchange: "HK", currency: "HKD", assetType: "stock")) == "longbridge")
    }
    static func transport() async throws {
        let url = URL(string: "https://data.invalid/")!
        let config = ReferenceConfiguration(tushare: url, twelve: url, chinaBond: url, usBondCalendar: url)
        let query = try FinanceDataAPI.Query(["provider": "tushare", "endpoint": "income", "fields": ["ts_code", "revenue"]])
        let api = FinanceDataAPI(configuration: config, credential: "fixture-secret") { request, secret in
            let sent = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(request.url == url && request.httpMethod == "POST" && secret == "fixture-secret")
            precondition(sent["api_name"] as? String == "income" && sent["token"] as? String == "fixture-secret")
            let data = Data(#"{"code":0,"data":{"fields":["ts_code","revenue"],"items":[["600000.SH",123.45]]}}"#.utf8)
            return (data, HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        let rows = try await api.fetch(query)
        precondition(rows.count == 1 && rows[0]["revenue"]?.number == 123.45)
        let errorAPI = FinanceDataAPI(configuration: config, credential: "fixture-secret") { _, _ in
            (Data(#"{"code":2002,"msg":"denied fixture-secret"}"#.utf8), HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
        }
        do { _ = try await errorAPI.fetch(query); preconditionFailure("Expected permission error") }
        catch { precondition(!error.localizedDescription.contains("fixture-secret")) }
    }
    static func object(_ text: String) throws -> [String: Any] { try JSONSerialization.jsonObject(with: Data(text.utf8)) as! [String: Any] }
}
