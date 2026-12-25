import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@main
struct InvestmentAgentTests {
    @MainActor
    static func sharedTurnUsesTheSameHarness() async throws {
        let created = ISO8601DateFormatter().date(from: "2026-12-31T15:59:00Z")!
        let now = created.addingTimeInterval(120)
        let share = InvestmentAgentHarness.sharedScreenshot(createdAt: created)
        var catalog = InvestmentAgentCatalog()
        try catalog.select(["skills": ["add_event", "market"]])
        let app = try InvestmentAgentConversation.harness(now: now, sharedAt: created,
            catalog: catalog, pending: nil, stale: false)
        precondition(app.runtime.contains("2026-12-31") && app.runtime.contains("2027-01-01"))
        precondition(!share.runtime.contains("2027-01-01") && !share.system.contains("本月17号"))
        precondition(Set(share.tools.map(\.name)) == Set(["load_skills", "read_ledger", "search_instruments", "read_expenses"]))
        let write = LanguageModelCall(id: "write", name: InvestmentAgentAction.toolName, arguments: [:])
        do {
            try share.validate([write])
            preconditionFailure("Share cannot request changes")
        } catch LanguageModelError.unreadable {}
        for format in LanguageModelFormat.allCases {
            let client = LanguageModelClient(configuration: .init(format: format))
            let args = ["query": "159525", "asset_type": "etf"]
            let payload = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
            let response: [String: Any]
            switch format {
            case .responses:
                response = ["output": [["type": "function_call", "call_id": "lookup", "name": "search_instruments", "arguments": payload]]]
            case .openAI:
                response = ["choices": [["message": ["role": "assistant", "tool_calls": [
                    ["id": "lookup", "type": "function", "function": ["name": "search_instruments", "arguments": payload]]]]]]]
            case .anthropic:
                response = ["content": [["type": "tool_use", "id": "lookup", "name": "search_instruments", "input": args]]]
            }
            let data = try JSONSerialization.data(withJSONObject: response)
            let user = client.userMessage("本月17号买入", images: [Data([1, 2])])
            var queries = 0, modelTurns = 0, checkpoints = 0
            try await app.run(client: client, prior: [], exchange: [user], pendingResponse: data, sharedAt: created,
                complete: { input, continuing in
                    modelTurns += 1
                    precondition(queries == 1 && input.count == 3 && continuing)
                    let body = String(decoding: try JSONSerialization.data(withJSONObject: input), as: UTF8.self)
                    precondition(body.components(separatedBy: "本月17号买入").count == 2 && body.contains("159525.SZ"))
                    return LanguageModelReply(message: ["role": "assistant", "content": "ok"], text: "ok", calls: [])
                }, receive: { _ in }, execute: { call in
                    queries += 1
                    precondition(call.id == "lookup" && call.arguments?["query"] as? String == "159525")
                    return "159525.SZ"
                }, checkpoint: { _ in checkpoints += 1; return false })
            precondition(modelTurns == 1 && queries == 1 && checkpoints == 2)
        }
        let client = LanguageModelClient(configuration: .init(format: .openAI))
        var turns = 0
        try await app.run(client: client, prior: [], exchange: [client.userMessage("录入交易")],
            pendingResponse: nil, sharedAt: nil, complete: { _, _ in
                turns += 1
                precondition(turns == 1)
                return LanguageModelReply(message: ["role": "assistant"], text: "", calls: [write])
            }, receive: { _ in }, execute: { _ in "pending_user_confirmation" }, checkpoint: { _ in true })
        precondition(turns == 1, "A staged preview must stop the loop")
    }

    @MainActor
    static func main() async throws {
        try await adaptiveMemory()
        try await sharedTurnUsesTheSameHarness()
        try currentAndHistoricalValuations()
        try expenseAgentPreviews()
        try await expenseTurnContext()
        try await progressiveTools()
        try await assistedTrade()
        try previewChecksOnlyRelatedSourcesAndMergesSafely()
        try transferPreviewChecksBothAccounts()
        try persistedPreviewRetainsItsSourceAndOldPreviewIsDiscardable()
        try snapshotPreviewIgnoresCheckpointsAndKeepsLatestMarketInputs()
        try deletingPositionDetectsNewReferencesInOtherAccounts()
        // Editing a signed cost in an assistant draft must remain a draft and
        // replay the same cost-only operation, rather than a cash adjustment.
        let costDay = InvestmentBook.day()
        let costAccount = InvestmentAccount(name: "成本调整", currency: .cny, type: .securities)
        var costBook = InvestmentClosingPriceFixtures.book(accounts: [costAccount])
        let costAsset = try costBook.register(.init(name: "测试股票", code: "600036.SH", market: "SH", kind: .stock, currency: .cny))
        try costBook.post(.init(day: costDay, kind: .opening, assetID: costAsset, quantity: 100, price: 10), accountID: costAccount.id)
        try costBook.post(.init(day: costDay, kind: .costAdjustment, assetID: costAsset, price: 9), accountID: costAccount.id)
        let costEvent = costBook.account(costAccount.id)!.events.last!
        try InvestmentAgentAction(kind: .editEvent, values: ["account_id": costAccount.id.uuidString,
            "event_id": costEvent.id.uuidString, "price": "-1"]).apply(to: &costBook)
        let costLedger = try costBook.ledger(costBook.account(costAccount.id)!)
        precondition(costLedger.cash == 0 && costLedger.positions[costAsset]?.quantity == 100 && costLedger.positions[costAsset]?.netCost == -100)
        try genericDraftsUseBalanceFormsAndRejectContracts()
        precondition(LanguageModelError.response(400).allowsManualRetry)
        precondition(LanguageModelError.rejected(400, "请求参数无效").allowsManualRetry)
        precondition(LanguageModelError.connection(.timedOut, retries: 2).allowsManualRetry)
        precondition(LanguageModelError.unreadable.allowsManualRetry)
        precondition(!LanguageModelError.invalid("请先配置模型").allowsManualRetry)
        try insuranceFormsAndPreviewsFollowPolicyCurrency()
        try premiumEditUsesBackfilledSameDayCash()
        try insuranceWithdrawalsUseOptionalCashValue()
        try proposedTransferIncludesBothSidesWithoutChangingBook()
        try fractionalCryptoQuantityKeepsUserInput()
        try proposalRetainsCashImpactAndAutomaticallyAddedDeposit()

        try followUpReplacesUncommittedDraft()

        try formInspectionCollectsMissingFieldsWithoutWriting()
        try unitPricePrecisionMatchesEntryForms()

        try businessActionsGroupLinkedRecords()
        try cashBalanceUsesAdjustment()
        try editingEntriesKeepsPageSignAndClearingRules()
        try termDepositsAndPlansFollowPageForms()
        try planActionsSupportEveryPeriod()
        try snapshotPreviewIncludesFetchedInputs()
        try cryptoSpotQuotesRequireMarketData()
        try wealthActionsUseAmountsAndBalances()

        try lifecycleActionsUseOneBusinessPreview()
        try await nativeEditorOnlyRevisesThePendingDraft()
        try nativeEditorKeepsSharedRegistrationsAndOtherEntries()
        try nativeEditorUsesTheBalanceBeforeItsEntry()
        try nativeEditorPreservesPlanIdentityAndCanClearItsAsset()
        try nativeEditorKeepsOptionalValuationInTheSamePreview()
        try deletionPreviewsHaveNoEntryEditor()
        try await modelRetriesOnlyTheFailedRequest()
        try await modelRetriesAreBoundedAndCancellable()
        try streamingFramesAndToolsAreCompleteBeforeUse()
        streamingPresentationSurvivesToolsAndRetries()
        try savesToolRepliesAndInterruptedReplies()
        try await streamingProgressArrivesBeforeCompletion()
        try await truncatedStreamsRetryWithoutMixingContent()
        try await cancellingAStreamClosesItsTransport()
        try rejectsMalformedModelArguments()
        try modelWireFormatsRoundTripToolCallsAndImages()
        try modelPresetsConfigureOnlySupportedParameters()
        try await responsesPreserveToolsAndReasoningAcrossTurns()
        try await modelAPIErrorsExplainAndRedactCredentials()
        try anthropicMessagesUsesVersionAfterGatewayPrefix()
        sanitizesModelHTML()
        try savesConversationAndPendingProposal()
        try savesConfirmedPreviewWithoutAnActiveDraft()
        try confirmedTradesKeepIndependentDirections()
        try confirmedTypesMatchPendingPreview()
        try savesComposerWithoutChangingTheConversation()
        try await recordsEveryToolAttemptAndItsOutcome()
        try await toolCancellationAndMalformedArgumentsRemainVisible()
        try savesToolRecordsWithoutChangingConversationFormat()
        try toolFollowUpsKeepTheOriginalCheck()
        try persistsModelSelection()
        try assertAssistantFileRoundTrip(InvestmentAgentConversationFile(url: URL(fileURLWithPath: "Tests/Fixtures/investment-assistant.plist")))
        print("Investment agent tests passed")
    }

    @MainActor
    private static func recordsEveryToolAttemptAndItsOutcome() async throws {
        let (base, _) = try stockDraft()
        let call = LanguageModelCall(id: "same-provider-id", name: "propose_changes", arguments: ["mode": "inspect", "actions": []])
        var updates: [InvestmentAgentToolCall] = []
        let ok = "{\"forms\":[{\"operation\":\"开空\",\"missing\":[]}]}"
        let missing = "{\"forms\":[{\"operation\":\"开空\",\"missing\":[\"账户\"]}]}"
        let invalid = "{\"forms\":[{\"operation\":\"首次录入\",\"missing\":[],\"validation_error\":\"开仓请选择开空\"}]}"
        for output in [ok, missing, invalid] {
            let result = try await InvestmentAgentToolCall.perform(call, book: base.book, update: { updates.append($0) }) {
                precondition(updates.last?.state == .running, "A real invocation must be visible before execution")
                return output
            }
            precondition(result == output, "Recording must not change the result sent back to the model")
        }
        precondition(updates.count == 6)
        precondition(Set(updates.map(\.id)).count == 3, "Repeated provider IDs are separate invocations")
        precondition(updates[0].id == updates[1].id && updates[2].id == updates[3].id)
        precondition(updates[1].state == .succeeded && updates[1].elapsed! >= 0)
        precondition(updates[3].state == .needsClarification && updates[3].statusTitle == "参数待完善")
        precondition(updates[5].state == .needsClarification && updates[5].statusTitle == "校验未通过")
        precondition(updates[5].outputs.contains { $0.value == "开仓请选择开空" })

        let proposal = LanguageModelCall(id: "draft", name: "propose_changes", arguments: ["actions": []])
        _ = try await InvestmentAgentToolCall.perform(proposal, book: base.book, update: { updates.append($0) }) {
            "{\"status\":\"pending_user_confirmation\",\"summary\":\"1 笔交易\"}"
        }
        let drafted = updates.last!
        precondition(drafted.state == .succeeded && drafted.summary == "已生成草稿 · 1 笔交易")
        precondition(drafted.outputs.contains { $0.value.contains("尚未写入") })
        precondition(!drafted.message.text.contains("已记账"))

        let failure = try await InvestmentAgentToolCall.perform(call, book: base.book, update: { updates.append($0) }) {
            throw InvestmentError.invalid("查询未完成")
        }
        precondition(updates.last?.state == .failed && updates.last?.result == failure)
        precondition(updates.last?.outputs.first?.value == "查询未完成")
        precondition(base.book.accounts[0].events.count == 2, "Observing tools cannot write ledger records")
    }

    private static func toolFollowUpsKeepTheOriginalCheck() throws {
        func record(_ action: [String: String], missing: Bool = false) -> InvestmentAgentToolCall {
            let call = LanguageModelCall(id: "same-provider-id", name: "propose_changes", arguments: ["mode": missing ? "inspect" : "preview", "actions": [action]])
            var value = InvestmentAgentToolCall(call: call, book: InvestmentClosingPriceFixtures.book())
            value.finish(result: missing ? #"{"forms":[{"operation":"开空","missing":["成交价"]}]}"#
                         : #"{"status":"pending_user_confirmation","summary":"1 笔交易"}"#, elapsed: 0.1)
            return value
        }
        let action = ["action": "add_event", "account_id": "account-a", "asset_id": "TRXUSD•S•HTX", "date": "2026-11-11", "price": ""]
        let missing = record(action, missing: true)
        var filled = action; filled["price"] = "0.319505"
        let completed = record(filled)
        let records = [missing.id: missing, completed.id: completed]
        let timeline: [AssistantToolFollowUp.Entry] = [.init(id: missing.id), .init(id: completed.id)]
        precondition(AssistantToolFollowUp.resolved(timeline: timeline, records: records) == [missing.id: completed.id])
        precondition(missing.state == .needsClarification && missing.statusTitle == "参数待完善")
        precondition(missing.outputs.first?.value == "成交价", "Follow-up badges must not rewrite the original result")
        filled["account_id"] = "account-b"
        let unrelated = record(filled)
        precondition(AssistantToolFollowUp.resolved(timeline: [.init(id: missing.id), .init(id: unrelated.id)], records: [missing.id: missing, unrelated.id: unrelated]).isEmpty)
        precondition(AssistantToolFollowUp.resolved(timeline: [.init(id: missing.id), .init(id: UUID(), isUser: true), .init(id: completed.id)], records: records).isEmpty)
        let bytes = try PropertyListEncoder().encode([missing, completed])
        let loaded = try PropertyListDecoder().decode([InvestmentAgentToolCall].self, from: bytes)
        precondition(AssistantToolFollowUp.resolved(timeline: timeline, records: Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })) == [missing.id: completed.id])
    }

    @MainActor
    private static func toolCancellationAndMalformedArgumentsRemainVisible() async throws {
        let (base, _) = try stockDraft()
        let client = LanguageModelClient(configuration: .init(model: "fixture", token: "fixture"))
        let malformed = "{\"section\":"
        let response = try JSONSerialization.data(withJSONObject: ["choices": [["message": ["role": "assistant", "content": "", "tool_calls": [
            ["id": "bad-args", "type": "function", "function": ["name": "read_ledger", "arguments": malformed]]
        ]]]]])
        let call = try client.decode(response).calls[0]
        precondition(call.arguments == nil && call.rawArguments == malformed)
        var updates: [InvestmentAgentToolCall] = []
        _ = try await InvestmentAgentToolCall.perform(call, book: base.book, update: { updates.append($0) }) {
            guard call.arguments != nil else { throw InvestmentError.invalid("工具参数无效。") }
            preconditionFailure("Malformed parameters cannot execute a tool")
        }
        precondition(updates.last?.arguments == malformed && updates.last?.state == .failed)
        precondition(InvestmentAgentToolCall.pretty(malformed) == malformed)

        let (ready, continuation) = AsyncStream<Void>.makeStream()
        let task = Task {
            try await InvestmentAgentToolCall.perform(call, book: base.book, update: { updates.append($0) }) {
                continuation.yield(()); continuation.finish()
                try await Task.sleep(for: .seconds(30))
                return "{}"
            }
        }
        for await _ in ready { break }
        task.cancel()
        do { _ = try await task.value; preconditionFailure("Cancellation cannot be reported as success") }
        catch is CancellationError { }
        precondition(updates.last?.state == .cancelled && updates.last?.result == nil)
        precondition(updates.last?.finishedAt != nil)
    }

    private static func savesToolRecordsWithoutChangingConversationFormat() throws {
        let (base, _) = try stockDraft()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = InvestmentAgentConversationFile(url: directory.appendingPathComponent("ledger.plist"))
        let other = InvestmentAgentConversationFile(url: directory.appendingPathComponent("other-ledger.plist"))
        let call = LanguageModelCall(id: "read-1", name: "read_ledger", arguments: ["section": "holdings", "account_id": base.book.accounts[0].id.uuidString])
        var first = InvestmentAgentToolCall(call: call, book: base.book)
        first.finish(result: "{\"rows\":[],\"total\":0}", elapsed: 0.25)
        let second = InvestmentAgentToolCall(call: call, book: base.book)
        let messages: [InvestmentAgentConversation.Message] = [.init(text: "查询账户", isUser: true),
            .init(text: "先核对账本。", isUser: false), first.message, second.message,
            .init(text: "再补充一个问题", isUser: true)]
        try file.save(.init(messages: messages, history: Data("[]".utf8), modelKey: nil, format: .openAI,
                            proposal: nil, canExport: false, commitStarted: false))
        let original = try Data(contentsOf: file.url)
        try file.saveToolCalls([first, second])
        let unchanged = try Data(contentsOf: file.url)
        precondition(original == unchanged, "Tool storage must not rewrite the conversation format")
        let loaded = try file.loadToolCalls()
        let isolated = try other.loadToolCalls()
        precondition(loaded == [first, second] && isolated.isEmpty)
        precondition(loaded[0].inputs.contains { $0.label == "账户" && $0.value == "证券账户" })
        precondition(loaded[0].outputs.first?.value == "0 条记录")
        precondition(loaded[0].restored().state == .succeeded)
        precondition(loaded[1].restored().state == .interrupted && loaded[1].restored().elapsed == nil)
        let conversation = try file.load()!
        precondition(conversation.messages.map(\.id) == messages.map(\.id))
        try file.saveComposerDraft(.init(text: "未发送的补充"))
        try file.remove()
        let clearedConversation = try file.load()
        let clearedTools = try file.loadToolCalls()
        let clearedDraft = try file.loadComposerDraft()
        precondition(clearedConversation == nil && clearedTools.isEmpty && clearedDraft.isEmpty)
    }

    private static func savesConversationAndPendingProposal() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = InvestmentAgentConversationFile(url: directory.appendingPathComponent("account.plist"))
        let other = InvestmentAgentConversationFile(url: directory.appendingPathComponent("other.plist"))
        let empty = try file.load()
        precondition(empty == nil)
        let proposal = try InvestmentAgentProposal(base: snapshot(InvestmentClosingPriceFixtures.book()), actions: [
            .init(kind: .addAccount, values: ["name": "测试账户", "currency": "CNY", "account_type": "securities"])
        ])
        let messages: [InvestmentAgentConversation.Message] = [
            .init(text: "成交截图", isUser: true, images: [Data([1, 2, 3]), Data([4, 5]), Data([6, 7, 8])]),
            .init(text: "", isUser: false, html: AssistantHTML("<p><strong>明细</strong></p>"))
        ]
        let history = Data("[[{\"role\":\"user\",\"content\":\"成交截图\"}]]".utf8)
        try file.save(.init(messages: messages, history: history, modelKey: "test", format: .openAI,
                            proposal: proposal, canExport: false, commitStarted: false))
        do {
            try InvestmentAgentConversation.markCommitStarted(in: file, proposalID: UUID())
            preconditionFailure("A different draft must not be submitted")
        } catch InvestmentAgentCommitError.stale {}
        try InvestmentAgentConversation.markCommitStarted(in: file, proposalID: proposal.id)
        do {
            try InvestmentAgentConversation.markCommitStarted(in: file, proposalID: proposal.id)
            preconditionFailure("Do not submit an interrupted write again")
        } catch InvestmentAgentCommitError.stale {}
        guard let saved = try file.load(), let draft = saved.proposal else { preconditionFailure("Missing saved conversation") }
        precondition(saved.messages.map(\.id) == messages.map(\.id) && saved.messages[0].images == messages[0].images)
        precondition(saved.messages[1].images.isEmpty)
        precondition(saved.messages[1].html?.fragment == "<p><strong>明细</strong></p>")
        precondition(saved.history == history && saved.commitStarted)
        let newSession = UUID()
        let restored = draft.restored(for: newSession)
        precondition(restored.id == proposal.id && restored.session == newSession && restored.generation == proposal.generation)
        precondition(restored.book.accounts.first?.name == "测试账户" && restored.changes.count == 1)
        let isolated = try other.load()
        precondition(isolated == nil)
        try file.remove()
        try file.remove()
        let removed = try file.load()
        precondition(removed == nil)
    }

    private static func sanitizesModelHTML() {
        let response = """
        <!doctype html><!-- comment --><SECTION style="color:red" onclick="attack()"><h2>资产总额</h2><p><strong>125,000.25 CNY</strong></p>
        <dl><dt>净资产</dt><dd>99,999.75 CNY</dd></dl><table><tr><th>账户</th><td>现金</td></tr></table>
        <script>attack()</script><svg><style>hidden</style></svg><img src="https://example.test/image">
        <ul><li><a href="https://example.test">明细</a></li></ul></SECTION>
        """
        let expected = """
        <section><h2>资产总额</h2><p><strong>125,000.25 CNY</strong></p>
        <dl><dt>净资产</dt><dd>99,999.75 CNY</dd></dl><table><tr><th>账户</th><td>现金</td></tr></table>

        <ul><li>明细</li></ul></section>
        """
        precondition(AssistantHTML(response)?.fragment == expected)
        precondition(AssistantHTML("```html\r\n<p>1 < 2 &amp; &lt;img&gt;</p>\r\n```")?.fragment ==
                     "<p>1 &lt; 2 &amp; &lt;img&gt;</p>")
        precondition(AssistantHTML("<script>attack()</script><p> </p>") == nil)
        precondition(AssistantHTML(String(repeating: "a", count: 128_001)) == nil)
    }

    private static func savesConfirmedPreviewWithoutAnActiveDraft() throws {
        let (base, actions) = try stockDraft()
        let proposal = try InvestmentAgentProposal(base: base, actions: actions)
        let receipt = InvestmentAgentConversation.Message.recorded(proposal, at: InvestmentBook.day())
        precondition(receipt.html != nil && receipt.text.contains("已记账：1 笔交易"))
        for value in ["1153", "0.32", "HKO", "确认时间"] {
            precondition(receipt.text.contains(value) && receipt.html!.fragment.contains(value))
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = InvestmentAgentConversationFile(url: directory.appendingPathComponent("confirmed.plist"))
        try file.save(.init(messages: [receipt], history: Data("[]".utf8), modelKey: nil, format: .openAI,
            proposal: nil, canExport: false, commitStarted: false))
        let restored = try file.load()!
        precondition(restored.proposal == nil && !restored.commitStarted)
        precondition(restored.messages.first?.id == receipt.id && restored.messages.first?.text == receipt.text)
        precondition(restored.messages.first?.html?.fragment == receipt.html?.fragment)

        let named = try InvestmentAgentProposal(base: snapshot(InvestmentClosingPriceFixtures.book()), actions: [
            .init(kind: .addAccount, values: ["name": "<script>example</script>&账户", "currency": "CNY", "account_type": "securities"])
        ])
        let escaped = InvestmentAgentConversation.Message.recorded(named)
        precondition(escaped.html!.fragment.contains("&lt;script&gt;example&lt;/script&gt;&amp;账户"))
        precondition(!escaped.html!.fragment.contains("<script>"))
    }

    private static func confirmedTradesKeepIndependentDirections() throws {
        let (base, initial) = try stockDraft()
        let account = base.book.accounts[0]
        let sell = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString,
            "asset_id": "TRX", "date": InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.day()),
            "event_type": "sell", "quantity": "20", "price": "1.5", "fee": "0"])
        let proposal = try InvestmentAgentProposal(base: base, actions: initial + [sell])
        precondition(proposal.preview.items.count == 2)
        let message = InvestmentAgentConversation.Message.recorded(proposal)
        let restored = try JSONDecoder().decode(InvestmentAgentConversation.Message.self, from: JSONEncoder().encode(message))
        let preview = AssistantConfirmedPreview(restored.html!)!
        precondition(preview.items.count == 2 && preview.items.map(\.type.title) == ["买入", "卖出"])
        precondition(preview.items[0].body.fragment.contains("1153") && !preview.items[1].body.fragment.contains("1153"))
        precondition(preview.items[1].body.fragment.contains("20") && base.book.accounts[0].events.count == 2,
                     "Rendering and tab selection must not mutate the ledger")
    }

    private static func confirmedTypesMatchPendingPreview() throws {
        let (base, initial) = try stockDraft()
        let account = base.book.accounts[0]
        let date = InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.day())
        for event in ["deposit", "withdrawal", "dividend", "opening", "adjustment"] {
            var values = ["account_id": account.id.uuidString, "date": date, "event_type": event, "amount": "5"]
            if event == "dividend" { values["asset_id"] = "TRX" }
            if event == "opening" { values["asset_id"] = "HKO" }
            if event == "opening" { values["quantity"] = "1"; values["price"] = "1" }
            if event == "adjustment" { values["direction"] = "increase" }
            let actions: [InvestmentAgentAction] = (event == "opening" ? [initial[0]] : []) + [.init(kind: .addEvent, values: values)]
            let proposal = try InvestmentAgentProposal(base: base, actions: actions)
            let message = InvestmentAgentConversation.Message.recorded(proposal)
            let recorded = AssistantConfirmedPreview(message.html!)!
            precondition(recorded.items.map(\.type.title) == proposal.preview.items.map(\.typeTitle))
            precondition(recorded.items.allSatisfy { $0.type.tone == .neutral })
        }
    }

    private static func savesComposerWithoutChangingTheConversation() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = InvestmentAgentConversationFile(url: directory.appendingPathComponent("ledger-a.plist"))
        let other = InvestmentAgentConversationFile(url: directory.appendingPathComponent("ledger-b.plist"))
        let (base, actions) = try stockDraft()
        let proposal = try InvestmentAgentProposal(base: base, actions: actions)
        try file.save(.init(messages: [.init(text: "仍在核对的交易", isUser: true)], history: Data("[]".utf8),
            modelKey: nil, format: .openAI, proposal: proposal, canExport: false, commitStarted: false))
        let original = try Data(contentsOf: file.url)
        let draft = AssistantComposerDraft(text: "先保留，不发送\n确认到 11 号", attachments: [
            .init(photoIdentifier: "photo-1", data: Data([1, 2, 3])),
            .init(photoIdentifier: nil, data: Data([4, 5, 6]))
        ])
        try file.saveComposerDraft(draft)
        let reopened = try file.loadComposerDraft()
        let isolated = try other.loadComposerDraft()
        precondition(reopened == draft && isolated.isEmpty)
        let unchanged = try Data(contentsOf: file.url)
        let conversation = try file.load()!
        precondition(unchanged == original && conversation.proposal?.id == proposal.id)
        precondition(conversation.messages.first?.text == "仍在核对的交易")
        try file.saveComposerDraft(.init())
        let cleared = try file.loadComposerDraft()
        precondition(cleared.isEmpty && FileManager.default.fileExists(atPath: file.url.path))
        try file.saveComposerDraft(draft)
        try file.remove()
        let removed = try file.loadComposerDraft()
        precondition(removed.isEmpty && !FileManager.default.fileExists(atPath: file.url.path))
    }

    private static func anthropicMessagesUsesVersionAfterGatewayPrefix() throws {
        for suffix in ["/coding/", "/coding/v1", "/coding/v1/messages"] {
            let configuration = LanguageModelConfiguration(format: .anthropic, baseURL: "https://gateway.example" + suffix,
                                                           model: "example", token: "test")
            let endpoint = try configuration.endpoint()
            precondition(endpoint.path == "/coding/v1/messages")
        }
    }

    private final class MemorySecrets: SecretStorage {
        var data: [String: Data] = [:]
        func read(account: String) throws -> Data? { data[account] }
        func save(_ value: Data, account: String, accessibility: SecretAccessibility) throws { data[account] = value }
        func delete(account: String) throws { data.removeValue(forKey: account) }
        func accounts() throws -> [String] { Array(data.keys) }
    }

    @MainActor
    private static func persistsModelSelection() throws {
        let secrets = MemorySecrets()
        let first = LanguageModelProfile(name: "First", configuration: .init(model: "first-model", token: "first-token"))
        let initial = try LanguageModelProfiles.update(using: secrets) { try $0.upsert(first) }
        precondition(initial.active == first)
        try LanguageModelProfiles.update(using: secrets) {
            try $0.setModels("notebook-model", imageModel: nil, for: .notebook, expected: first)
        }
        let scoped = try LanguageModelProfiles.load(using: secrets)
        precondition(scoped.profile(for: .notebook)?.configuration.model == "notebook-model")
        precondition(scoped.active == first && scoped.profile(for: .investment) == first)

        let second = LanguageModelProfile(name: "Second", configuration: .init(format: .anthropic,
            baseURL: "https://api.anthropic.com/v1", model: "second-model", token: "second-token"))
        let added = try LanguageModelProfiles.update(using: secrets) { try $0.upsert(second) }
        precondition(added.entries.count == 2 && added.active == first)
        try LanguageModelProfiles.update(using: secrets) { try $0.select(second.id) }
        let selected = try LanguageModelProfiles.load(using: secrets)
        precondition(selected.active == second)
        let removed = try LanguageModelProfiles.update(using: secrets) { $0.remove(second.id) }
        precondition(removed.active == first)
        try LanguageModelProfiles.update(using: secrets) { $0.remove(first.id) }
        let empty = try LanguageModelProfiles.load(using: secrets)
        precondition(empty.entries.isEmpty && empty.active == nil)
    }

    @MainActor
    private static func progressiveTools() async throws {
        var catalog = InvestmentAgentCatalog()
        let now = ISO8601DateFormatter().date(from: "2026-12-19T01:00:00Z")!
        func harness(_ page: String) throws -> InvestmentAgentHarness {
            try InvestmentAgentConversation.harness(now: now, sharedAt: nil, catalog: catalog,
                pending: nil, stale: false, page: page)
        }
        let first = try harness("支出")
        precondition(first.tools.map(\.name) == ["load_skills"])
        precondition(!first.system.contains("港股通"))
        var samples: [String: Any] = [:]
        func capture(_ key: String, _ app: InvestmentAgentHarness) {
            samples[key] = ["system": app.system, "runtime": app.runtime, "tools": app.tools.map { $0.definition(for: .responses) }] as [String: Any]
        }
        capture("initial", first)
        for (key, modules) in [("expense", ["expenses"]), ("trade", ["ledger", "market", "add_event"]),
                               ("cash", ["ledger", "add_event"]), ("query", ["ledger"])] {
            catalog = .init()
            try catalog.select(["skills": modules])
            let app = try harness(key == "expense" ? "支出" : "投资")
            capture(key, app)
            precondition(app.system == first.system && !app.system.contains("2026-12-19"))
            if key == "trade" { precondition(app.runtime.contains("auto_fund") && !app.system.contains("auto_fund")) }
            if key == "expense" {
                precondition(app.tools.map(\.name) == ["load_skills", "read_expenses", "propose_expenses"])
                precondition(!app.system.contains("港股通"))
            }
        }
        let before = catalog.loaded
        do { try catalog.select(["skills": ["expenses", "commit"]]); preconditionFailure() } catch {}
        precondition(catalog.loaded == before)
        let row = ["action": "add_event", "event_type": "buy"]
        do { _ = try catalog.form(["mode": "preview", "actions": [row]]); preconditionFailure() } catch {}
        try catalog.select(["skills": ["add_event"]])
        precondition(catalog.loaded == ["ledger", "add_event"])
        let inspection = try catalog.form(["mode": "inspect", "actions": [row]])
        let preview = try catalog.form(["mode": "preview", "actions": [row]])
        precondition(inspection.inspect && !preview.inspect && inspection.actions[0].values == preview.actions[0].values)
        let cross = try harness("支出")
        precondition(cross.tools.contains { $0.name == "propose_changes" })
        let load = LanguageModelCall(id: "enable", name: "load_skills", arguments: ["skills": ["expenses"]])
        let query = LanguageModelCall(id: "lookup", name: "read_expenses", arguments: ["month": "2026-12"])
        do { try first.validate([query]); preconditionFailure() } catch LanguageModelError.unreadable {}
        let share = InvestmentAgentHarness.sharedScreenshot(createdAt: now)
        try share.validate([load])
        let invalidLoad = LanguageModelCall(id: "other", name: "load_skills", arguments: ["skills": ["expenses", "add_event"]])
        do { try share.validate([invalidLoad]); preconditionFailure() } catch LanguageModelError.unreadable {}
        let rows = (1...40).map { ["id": "expense-\($0)", "note": "午餐", "day": "2026-12-18", "amount": "18.50"] }
        let text = String(decoding: try JSONSerialization.data(withJSONObject: ["rows": rows, "total": 40], options: [.sortedKeys]), as: UTF8.self)
        for format in LanguageModelFormat.allCases {
            let client = LanguageModelClient(configuration: .init(format: format))
            let result = client.toolMessages([(query, text)])
            let concise = InvestmentAgentHarness.compactHistory(result)
            let wire = String(decoding: try JSONSerialization.data(withJSONObject: concise), as: UTF8.self)
            precondition(wire.contains("lookup") && wire.contains("truncated") && !wire.contains("expense-40"))
            let latest = InvestmentAgentHarness.compactHistory(result, keepLastBatch: true)
            let originalData = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            let latestData = try JSONSerialization.data(withJSONObject: latest, options: [.sortedKeys])
            precondition(originalData == latestData)
            if format == .responses { samples["history"] = ["before": result, "after": concise] }
            var active = first
            var turn = 0
            try await first.run(client: client, prior: result, exchange: [client.userMessage("查支出")], pendingResponse: nil,
                sharedAt: nil, current: { active }, complete: { messages, _ in
                    turn += 1
                    let calls = turn == 1 ? [load] : (turn == 2 ? [query] : [])
                    return LanguageModelReply(message: ["role": "assistant"], text: "ok", calls: calls)
                }, receive: { _ in }, execute: { call in
                    if call.name == load.name {
                        try catalog.select(call.arguments!)
                        active = try harness("投资")
                    } else { precondition(call.name == "read_expenses" && turn == 2) }
                    return "{}"
                }, checkpoint: { _ in false })
            precondition(turn == 3)
        }
        if let path = ProcessInfo.processInfo.environment["HAKO_AGENT_CONTEXT_SAMPLE"] {
            try JSONSerialization.data(withJSONObject: samples, options: [.sortedKeys,.withoutEscapingSlashes])
                .write(to: URL(fileURLWithPath: path))
        }
        print("Progressive tools, cross-tab requests, disclosure boundaries and compact history passed")
    }

    @MainActor
    private static func expenseTurnContext() async throws {
        let now = InvestmentBook.snapshotDateFormatter().date(from: "2026-12-22")!
        let category = ExpenseLabel(name: "居家生活", color: .teal, icon: "cart")
        let tag = ExpenseLabel(name: "家庭", color: .blue, icon: "tag")
        let old = ExpenseEntry(day: "2026-12-22", clock: "09:00:00", cents: 3380, categoryID: category.id,
                               tagIDs: [tag.id], note: "私人备注")
        var fetched: [String] = []
        var version: Int64 = 12
        func newTurn() -> ExpenseAgentTurn {
            ExpenseAgentTurn { month in
                fetched.append(month)
                return ExpenseMonth(month: month, revision: version, categories: [category], tags: [tag],
                                    entries: month == "2026-12" ? [old] : [])
            }
        }
        let turn = newTurn()
        let ledger = try await InvestmentAgentCatalog.selected(["skills": ["ledger"]], expenses: turn, date: now)
        precondition(fetched.isEmpty)
        let catalog = try await InvestmentAgentCatalog.selected(["skills": ["expenses"]], expenses: turn, date: now)
        let directory = try turn.directory()!
        let fields = try JSONSerialization.jsonObject(with: Data(directory.utf8)) as! [String: Any]
        precondition(Set(fields.keys) == ["categories", "tags", "revision"] && fields["revision"] as? String == "12")
        let app = try InvestmentAgentConversation.harness(now: now, sharedAt: nil, catalog: catalog,
            pending: nil, stale: false, page: "支出", expenseDirectory: directory)
        precondition(app.runtime.contains(category.name) && app.runtime.contains(tag.name) && !app.runtime.contains(old.note) && !app.system.contains(category.name))
        let investment = try InvestmentAgentConversation.harness(now: now, sharedAt: nil, catalog: ledger,
            pending: nil, stale: false, expenseDirectory: directory)
        precondition(!investment.runtime.contains(category.name) && investment.system == app.system)
        let args: [String: Any] = ["revision": "12", "changes": [
            ["operation": "add", "day": old.day, "category": category.name, "amount": "33.80"]
        ]]
        let call = LanguageModelCall(id: "water", name: "propose_expenses", arguments: args)
        let client = LanguageModelClient(configuration: .init(format: .openAI))
        var calls = 0
        try await app.run(client: client, prior: [], exchange: [client.userMessage("买桶装水花了 33.8")],
            pendingResponse: nil, sharedAt: nil, complete: { _, _ in
                LanguageModelReply(message: ["role": "assistant"], text: "", calls: [call])
            }, receive: { _ in }, execute: { request in
                calls += 1
                let (revision, inputs) = try ExpenseAgentPlan.parse(request.arguments!)
                let (plan, preview) = try await turn.prepare(inputs, revision: revision, now: now)
                precondition(plan.revision == 12 && plan.changes.first?.entry?.categoryID == category.id)
                precondition(preview[0].fields.contains { $0.id == "duplicate" })
                return "{}"
            }, checkpoint: { _ in true })
        precondition(calls == 1 && fetched == ["2026-12"])
        let data = try await turn.month("2026-12")
        let query = try ExpenseAgentPlan.query(["month": data.month, "day": old.day], data: data)
        precondition(query["total"] as? Int == 1 && fetched.count == 1)
        version = 13
        let move = ExpenseAgentPlan.Input(operation: .edit, id: old.id, month: data.month, day: "2026-11-30")
        let conflict = try? await turn.prepare([move], revision: 12, now: now)
        precondition(conflict == nil && fetched == ["2026-12", "2026-11"])
        let (updated, _) = try await turn.prepare([move], revision: 13, now: now)
        precondition(updated.revision == 13 && fetched.last == "2026-12" && fetched.count == 3)
        let fresh = try await newTurn().month("2026-12")
        precondition(fresh.revision == 13 && fetched.count == 4)
        print("Expense directory, direct preview, local duplicate detection and turn-scoped reads passed")
    }

    @MainActor
    private static func assistedTrade() async throws {
        let account = InvestmentAccount(name: "示例证券", currency: .cny, type: .securities)
        let asset = InvestmentAsset(name: "示例宽基ETF", code: "510300.SH", market: "SH", kind: .etf, currency: .cny)
        let book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let base = snapshot(book)
        let today = InvestmentBook.day()
        let day = InvestmentBook.snapshotDateFormatter().string(from: today)
        let catalog = InvestmentAgentCatalog.initial(page: "投资", pending: nil, continuingTrade: false)
        let app = try InvestmentAgentConversation.harness(now: today, sharedAt: nil, catalog: catalog,
            pending: nil, stale: false, page: "投资", book: book)
        precondition(app.runtime.contains(account.name) && app.runtime.contains(account.id.uuidString) && !app.system.contains(account.id.uuidString))
        precondition(app.tools.map(\.name) == ["load_skills", "read_ledger", "search_instruments", "propose_changes"])
        let other = InvestmentAgentCatalog.initial(page: "支出", pending: nil, continuingTrade: false)
        let hidden = try other.accountDirectory(in: book)
        precondition(hidden == nil)
        let trade = InvestmentAgentTradeContext()
        trade.begin(base)
        let query = ["query": "510300", "asset_type": "etf", "currency": "CNY"]
        var calls = 0
        let result = try await InvestmentAgentTools.search(query, base: base, context: trade) { _, _, _, _ in
            calls += 1
            return [asset]
        }
        let row = try JSONSerialization.jsonObject(with: Data(result.utf8)) as! [String: Any]
        precondition(row["match"] as? String == "unregistered" && row["asset_id"] as? String == asset.code)
        var buy = InvestmentAgentAction(kind: .addEvent, values: [
            "account_id": account.id.uuidString, "asset_id": "510300", "event_type": "buy", "date": day,
            "price": "4.120", "auto_fund": "true"
        ])
        let incomplete = try trade.expanded([buy], in: book)
        let forms = InvestmentAgentAction.inspect(incomplete, in: book)
        precondition(forms.last?["missing_keys"] as? [String] == ["quantity"])
        let first = try trade.feedback(incomplete, forms: forms, inspect: false)!
        let again = try trade.feedback(incomplete, forms: forms, inspect: true)!
        let incompleteTask = InvestmentUnfinishedForm([buy], forms: forms, revision: base.revision)
        precondition(incompleteTask.issues.count == 1 && incompleteTask.issues.first?["missing_keys"] == "quantity")
        precondition(first.contains("quantity") && again.contains("停止重复"))
        for format in LanguageModelFormat.allCases {
            let client = LanguageModelClient(configuration: .init(format: format))
            let searchCall = LanguageModelCall(id: "search", name: "search_instruments", arguments: query)
            let formCall = LanguageModelCall(id: "inspect", name: "propose_changes", arguments: [:])
            let wire = client.toolMessages([(searchCall, result), (formCall, first)])
            let compact = InvestmentAgentHarness.compactHistory(wire)
            let data = String(decoding: try JSONSerialization.data(withJSONObject: compact), as: UTF8.self)
            precondition(data.contains(asset.code) && data.contains("unregistered") && data.contains(account.id.uuidString))
            precondition(data.contains("quantity") && data.contains("4.120") && !data.contains("choices"))
        }
        trade.begin(base)
        var canonical = query
        canonical["query"] = asset.code
        _ = try await InvestmentAgentTools.search(canonical, base: base, context: trade) { _, _, _, _ in
            calls += 1
            return [asset]
        }
        precondition(calls == 1)
        buy.values["quantity"] = "400"
        let actions = try trade.expanded([buy], in: book)
        let checked = InvestmentAgentAction.inspect(actions, in: book)
        let feedback = try trade.feedback(actions, forms: checked, inspect: false)
        precondition(feedback == nil && InvestmentUnfinishedForm([buy], forms: checked, revision: base.revision).issues.isEmpty)
        let proposal = try InvestmentAgentProposal(base: base, actions: actions)
        precondition(actions.map(\.kind) == [.addAsset, .addEvent] && proposal.preview.items.count == 1)
        let groups = proposal.preview.items[0].groups
        precondition(groups.contains { $0.title.contains("将登记标的") && $0.title.contains(account.name) })
        precondition(groups.flatMap(\.fields).contains { $0.id == "fee" && $0.after == "0" })
        let events = proposal.book.accounts[0].events
        precondition(events.count == 2 && events.first { $0.kind == .deposit }?.amount == 1648)
        precondition(events.first { $0.kind == .buy }?.quantity == 400 && book.assets.isEmpty && book.accounts[0].events.isEmpty)
        let batch = try trade.expanded([buy, buy], in: book)
        precondition(batch.map(\.kind) == [.addAsset, .addEvent, .addEvent])
        let explicit = try trade.expanded(actions, in: book)
        precondition(explicit.count == 2)
        let registered = snapshot(proposal.book)
        trade.begin(registered)
        let reused = try await InvestmentAgentTools.search(query, base: registered, context: trade) { _, _, _, _ in [asset] }
        let existing = try trade.expanded([buy], in: registered.book)
        precondition(reused.contains("\"match\":\"registered\"") && existing.count == 1)
        precondition(existing[0].text("asset_id") == registered.book.assets.keys.first?.uuidString)
        trade.begin(base)
        var different = asset
        different.id = UUID()
        different.code = "159900.SZ"
        different.market = "SZ"
        var byName = query
        byName["query"] = asset.name
        let ambiguous = try await InvestmentAgentTools.search(byName, base: base, context: trade) { _, _, _, _ in [asset, different] }
        let unresolved = try trade.expanded([buy], in: book)
        precondition(ambiguous.contains("ambiguous") && unresolved.count == 1)
        precondition(InvestmentAgentAction.inspect(unresolved, in: book)[0]["missing_keys"] as? [String] == ["asset_id"])
        print("Trade directory, verified market identity, preview, fees, repeated feedback and cross-turn references passed")
    }

    @MainActor
    private static func adaptiveMemory() async throws {
        let env = InvestmentAgentHarness(now: .now, sharedAt: nil, tools: [], instructions: "")
        var memory = InvestmentAgentMemory()
        let buy = InvestmentAgentAction(kind: .addEvent, values: ["asset_id": "510300.SH", "price": "4.120"])
        memory.unfinished = .init([buy], forms: [["missing_keys": ["quantity"]]], revision: 10)
        let tool = LanguageModelCall(id: "local", name: "read_ledger", arguments: ["section": "holdings"])
        var record = InvestmentAgentToolCall(call: tool, inputs: [])
        let raw = try InvestmentAgentTools.json(["name": "测试🌟组合", "amount": "1648.00"])
        record.finish(result: raw, elapsed: 0)
        memory.remember(record)
        memory.remember(record)
        let records = [record.id: record]
        let list = try memory.read([:], records: records, pageBytes: 7)
        precondition(memory.references.count == 1 && list.contains("read_ledger"))
        var recovered = "", offset = 0
        repeat {
            let response = try memory.read(["id": 1, "offset": offset], records: records, pageBytes: 7)
            let page = AssistantToolJSON.decode(response) as! [String: Any]
            recovered += page["content"] as! String
            offset = page["next_offset"] as? Int ?? 0
        } while offset > 0
        precondition(raw == recovered)
        for args in [["id": 2], ["id": 0], ["id": 1, "offset": Int.max], ["offset": -1]] {
            do {
                _ = try memory.read(args, records: records, pageBytes: 4)
                preconditionFailure("Invalid historical lookup")
            } catch LanguageModelError.invalid {}
        }
        let empty = InvestmentAgentMemory()
        precondition(empty.tools.isEmpty && memory.tools.count == 2)
        let original = InvestmentAgentConversation(messages: [.init(text: "首条", isUser: true)], history: Data("[]".utf8),
            modelKey: "test", format: .openAI, proposal: nil, canExport: false, commitStarted: false, memory: memory)
        let restored = try PropertyListDecoder().decode(InvestmentAgentConversation.self, from: PropertyListEncoder().encode(original))
        let notes = try restored.memory!.notes(summary: "前文", revision: 11)
        precondition(notes.contains("4.120") && notes.contains("quantity") && notes.contains("510300.SH") && notes.contains("true"))
        precondition(restored.memory?.references == [record.id] && restored.messages.first?.text == "首条")
        for format in LanguageModelFormat.allCases {
            let client = LanguageModelClient(configuration: .init(format: format))
            let prior = (0..<14).map { i in
                [client.userMessage("第\(i)轮" + String(repeating: "内容", count: 225), images: i == 0 ? [Data([1, 2, 3])] : []),
                 ["role": "assistant", "content": "已了解"]]
            }
            let current = [client.userMessage("400份")]
            let roomy = try await AssistantWindow(64_000).prepare(prior: prior, current: current, memory: memory,
                revision: 10, environment: env, client: client) { _, _, _ in preconditionFailure("Early compaction") }
            precondition(roomy.folded == 0 && roomy.messages.count == 2 + 2 * prior.count)
            let window = AssistantWindow(12000)
            var batches = 0, pictures = 0
            var material = ""
            let result = try await window.prepare(prior: prior, current: current, memory: memory,
                revision: 10, environment: env, client: client) { previous, text, images in
                precondition(previous == (batches == 0 ? "" : "摘要\(batches)"))
                precondition(!text.contains("base64") && !text.contains("AQID"))
                batches += 1
                material += text
                pictures += images.count
                return "摘要\(batches)"
            }
            precondition(result.folded > 4 && result.folded < prior.count && pictures == 1 && batches > 1)
            let body = AssistantToolJSON.encode(result.messages)!
            precondition(body.contains("400份") && body.contains("4.120") && body.contains("quantity") && body.contains("摘要"))
            for i in prior.indices {
                precondition(material.contains("第\(i)轮") == (i < result.folded))
                precondition(body.contains("第\(i)轮") == (i >= result.folded))
            }
            var next = memory
            next.summary = result.summary
            let suffix = Array(prior.dropFirst(result.folded))
            let stable = try await window.prepare(prior: suffix, current: current, memory: next, revision: 10,
                environment: env, client: client) { _, _, _ in preconditionFailure("Repeated summary") }
            precondition(stable.folded == 0)
            next.usage = .init(estimated: roomy.estimated, reported: 18_500)
            let calibrated = try await AssistantWindow(20_000).prepare(prior: prior, current: current, memory: next,
                revision: 10, environment: env, client: client) { _, _, _ in "新摘要" }
            precondition(calibrated.folded > 0)
            do {
                _ = try await window.prepare(prior: prior, current: current, memory: memory, revision: 10,
                    environment: env, client: client) { _, _, _ in " " }
                preconditionFailure("Invalid summary")
            } catch LanguageModelError.unreadable {}
            precondition(memory.summary.isEmpty && prior.count == 14)
        }
        print("Adaptive window, usage calibration, image-aware compaction, task restoration and scoped tool recall passed")
    }

    private static func expenseAgentPreviews() throws {
        let date = InvestmentBook.snapshotDateFormatter().date(from: "2025-05-03")!
        let food = ExpenseLabel(name: "餐饮", color: .blue, icon: "meal")
        let tag = ExpenseLabel(name: "日常", color: .teal, icon: "tag")
        let old = ExpenseEntry(day: "2025-05-01", clock: "12:00:00", cents: 650, categoryID: food.id, tagIDs: [tag.id], note: "午饭")
        let data = ExpenseMonth(month: "2025-05", revision: 3, categories: [food], tags: [tag], entries: [old], budget: ExpenseBudget(total: 1500, categories: [food.id: 1000]))
        let april = ExpenseMonth(month: "2025-04", revision: 3, categories: [food], tags: [tag], entries: [])
        let months = [data.month: data, april.month: april]
        let read = try ExpenseAgentPlan.query(["month": data.month, "tag": tag.name, "query": "午饭"], data: data)
        precondition(read["amount"] as? String == "6.50" && read["total"] as? Int == 1 && read["revision"] as? String == "3")
        let args: [String: Any] = ["revision": "3", "changes": [
            ["operation": "add", "day": old.day, "amount": "6.50", "category": "餐饮", "tags": ["日常", "外卖", "外卖"]],
            ["operation": "add", "day": "2025-04-30", "amount": "12.12", "tags": ["外卖"]]
        ]]
        let (revision, inputs) = try ExpenseAgentPlan.parse(args)
        let (plan, preview) = try ExpenseAgentPlan.prepare(inputs, revision: revision, months: months, now: date)
        precondition(plan.createTags.map(\.name) == ["外卖"] && plan.changes[0].entry?.tagIDs == [tag.id, plan.createTags[0].id])
        precondition(plan.changes[1].entry?.tagIDs == [plan.createTags[0].id] && plan.changes[1].entry?.cents == 1212)
        precondition(preview[0].fields.contains { $0.id == "duplicate" })
        precondition(preview[0].fields.contains { $0.id == "category_budget" && $0.after == "本批记账后超支 ¥3.00" })
        let (_, pair) = try ExpenseAgentPlan.prepare([inputs[0], inputs[0]], revision: 3, months: months, now: date)
        precondition(pair.flatMap(\.fields).filter { $0.id == "month_budget" }.map(\.after) == ["本批记账后超支 ¥4.50"])
        let base = snapshot(InvestmentBook())
        let proposal = InvestmentAgentProposal(base: base, expenses: plan, preview: preview)
        let restored = try JSONDecoder().decode(InvestmentAgentProposal.self, from: JSONEncoder().encode(proposal))
        precondition(restored.restorable && !restored.destructive && restored.preview.items.count == 2)
        let recorded = InvestmentAgentConversation.Message.recorded(restored)
        precondition(recorded.receipt != nil && recorded.text.contains("外卖"))
        let payload = try plan.payload()
        precondition((payload["createTags"] as? [[String: Any]])?.first?["color"] as? String == "#30B0C7")
        precondition(payload["action"] as? String == "applyEntries" && payload["revision"] as? Int64 == 3)
        let changed = ExpenseAgentPlan.Input(operation: .edit, id: old.id, month: data.month, day: "2025-04-30", amount: "8.90")
        let (edit, fields) = try ExpenseAgentPlan.prepare([changed], revision: 3, months: months, now: date)
        precondition(edit.changes[0].entry?.note == old.note && edit.changes[0].entry?.clock == old.clock)
        precondition(edit.changes[0].entry?.cents == 890 && fields[0].operation == .edit)
        let deletion = ExpenseAgentPlan.Input(operation: .delete, id: old.id, month: data.month)
        let (remove, removed) = try ExpenseAgentPlan.prepare([deletion], revision: 3, months: months, now: date)
        let destructive = InvestmentAgentProposal(base: base, expenses: remove, preview: removed)
        precondition(destructive.destructive && destructive.deletesOnly && remove.changes[0].entry == nil)
        for invalid in [[deletion, changed], [.init(operation: .delete, id: "missing", month: data.month)],
                        [.init(operation: .add, day: old.day, amount: "-3")],
                        [.init(operation: .add, day: "2025-05-04", amount: "12")],
                        [.init(operation: .add, day: old.day, amount: "12", category: "不存在")]] {
            let result = try? ExpenseAgentPlan.prepare(invalid, revision: 3, months: months, now: date)
            precondition(result == nil)
        }
        let conflict = try? ExpenseAgentPlan.prepare(inputs, revision: 2, months: months, now: date)
        precondition(conflict == nil)
        var catalog = InvestmentAgentCatalog()
        try catalog.select(["skills": ["expenses"]])
        let prompt = try InvestmentAgentConversation.harness(now: date, sharedAt: nil, catalog: catalog,
            pending: proposal, stale: false, page: "支出").runtime
        precondition(prompt.contains("支出") && prompt.contains("外卖") && prompt.contains("propose_expenses"))
        print("Expense assistant: query, category and tag matching, multi-month batch, corrections, deletion, receipt and conflict checks passed")
    }

    private static func snapshot(_ book: InvestmentBook) -> InvestmentAgentSnapshot {
        .init(book: book, session: UUID(), generation: 7, revision: 3, dirtyFrom: nil, tables: [:])
    }

    private static func currentAndHistoricalValuations() throws {
        let today = InvestmentBook.day(), yesterday = InvestmentBook.addDays(-1, to: today)
        let formatter = InvestmentBook.snapshotDateFormatter()
        let account = InvestmentAccount(name: "现货", currency: .usd, type: .crypto)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let coin = try book.register(.init(name: "TRON", code: "TRX", market: "", kind: .crypto, currency: .usd))
        let balance = try book.register(.init(name: "余额", code: "BAL", market: "", kind: .generic, currency: .usd))
        try book.post(.init(day: yesterday, kind: .opening, assetID: coin, quantity: 10, price: 2), accountID: account.id)
        try book.post(.init(day: yesterday, kind: .opening, assetID: balance, quantity: 1, price: 40), accountID: account.id)
        book.fx[.usd] = [.init(day: yesterday, price: 7, isDailyClose: true), .init(day: today, price: 8, isDailyClose: false)]
        book.addQuotes([.init(day: yesterday, price: 2, isDailyClose: true),
                        .init(day: today, price: 3, isDailyClose: false)], assetID: coin)
        book.dailySnapshots = book.makeDailySnapshots(through: yesterday, rebuild: true)
        try book.adjustSpotBalance(assetID: coin, accountID: account.id, balance: 12, on: today)
        try book.adjustAssetBalance(assetID: balance, accountID: account.id, balance: 50, on: today)
        func query(_ section: String, through: Date? = nil) throws -> [InvestmentServerRow] {
            var args = ["section": section]
            args["through"] = through.map { formatter.string(from: $0) }
            let json = try InvestmentAgentTools.rows(args, base: snapshot(book))
            let response = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
            return response["rows"] as! [InvestmentServerRow]
        }
        let now = try query("overview")[0]
        let sheet = try query("balance")[0]
        let positions = try query("holdings", through: today)
        let spot = positions.first { $0["id"] == coin.uuidString }!
        let other = positions.first { $0["id"] == balance.uuidString }!
        precondition(now["date"] == formatter.string(from: today) && now["value_USD"] == "86" && now["value_CNY"] == "688")
        precondition(now["gain_USD"] == "26" && sheet["assets"] == now["value_CNY"])
        precondition(spot["latest_quote"] == "3" && spot["quote_date"] == now["date"])
        precondition(spot["quantity"] == "12" && spot["market_value"] == "36" && spot["value_currency"] == "USD")
        precondition(other["balance"] == "50" && other["market_value"] == "50" && other["quantity"] == nil)
        let prior = try query("overview", through: yesterday)[0]
        let priorSpot = try query("holdings", through: yesterday).first { $0["id"] == coin.uuidString }!
        precondition(prior["value_USD"] == "60" && prior["value_CNY"] == "420")
        precondition(priorSpot["quantity"] == "10" && priorSpot["market_value"] == "20" && priorSpot["latest_quote"] == "2")
        book.quotes[coin] = nil
        let missing = try query("overview")[0]
        precondition(missing["status"] == "missing_valuation" && missing["value_CNY"] == nil)
        print("Assistant valuation: current holdings, balances, FX, historical closes and missing quotes passed")
    }

    private static func proposedTransferIncludesBothSidesWithoutChangingBook() throws {
        var book = InvestmentClosingPriceFixtures.book()
        let source = InvestmentAccount(name: "美元账户", currency: .usd, type: .securities)
        let target = InvestmentAccount(name: "人民币账户", currency: .cny, type: .securities)
        book.accounts = [source, target]
        let day = InvestmentBook.day()
        try book.post(.init(day: day, kind: .deposit, amount: 100), accountID: source.id)
        let date = InvestmentBook.snapshotDateFormatter().string(from: day)
        var action = InvestmentAgentAction(kind: .transfer, values: [
            "account_id": source.id.uuidString, "target_id": target.id.uuidString,
            "date": date, "amount": "20.125", "received": "141.25"
        ])
        let base = snapshot(book)
        do { _ = try InvestmentAgentProposal(base: base, actions: [action]); preconditionFailure("Excess cash precision must require corrected input") }
        catch InvestmentError.invalid {}
        action.values["amount"] = "20.12"
        let preview = try InvestmentAgentProposal(base: base, actions: [action])
        precondition(preview.generation == base.generation && preview.session == base.session)
        precondition(preview.changes.count == 2 && preview.changes.allSatisfy { $0.operation == .add })
        precondition(preview.changes.flatMap(\.fields).contains { $0.id == "cash_change" && $0.after == "USD -20.12" })
        precondition(preview.changes.flatMap(\.fields).contains { $0.id == "cash_change" && $0.after == "CNY 141.25" })
        precondition(book.account(source.id)?.events.count == 1 && book.account(target.id)?.events.isEmpty == true)
        precondition(preview.book.account(target.id)?.events.first?.transferID == preview.book.account(source.id)?.events.last?.transferID)
        precondition(preview.preview.summary == "1 笔交易" && preview.preview.items[0].sourceIDs.count == 2)
    }

    private static func fractionalCryptoQuantityKeepsUserInput() throws {
        let account = InvestmentAccount(name: "Crypto", currency: .usd, type: .crypto)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let btc = try book.register(.init(name: "Bitcoin", code: "BTC", market: "", kind: .crypto, currency: .usd))
        let action = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString,
            "asset_id": btc.uuidString, "date": InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.day()),
            "event_type": "buy", "quantity": "0.058", "price": "71504", "auto_fund": "true"])
        try action.apply(to: &book)
        precondition(book.accounts[0].events.last?.quantity == Decimal(string: "0.058"))
        for eventType in ["buy", "staking_reward", "spot_adjustment"] {
            var excess = action
            excess.values["event_type"] = eventType
            excess.values["quantity"] = "0.0581"
            let previous = book.accounts[0].events
            do { try excess.apply(to: &book); preconditionFailure("Assistant quantity input must reject a fourth decimal") }
            catch InvestmentError.invalid(let message) { precondition(message.contains("3 位小数")) }
            precondition(book.accounts[0].events == previous)
        }
        let ledger = try book.ledger(book.accounts[0], validatingBalances: true)
        precondition(ledger.cash == 0)
        var invalid = action
        invalid.values["price"] = "71504.12345"
        let count = book.accounts[0].events.count
        do { try invalid.apply(to: &book); preconditionFailure("Excess input precision cannot be silently rounded") }
        catch InvestmentError.invalid {}
        precondition(book.accounts[0].events.count == count)
    }

    @MainActor
    private static func nativeEditorOnlyRevisesThePendingDraft() async throws {
        let (base, actions) = try stockDraft()
        let proposal = try InvestmentAgentProposal(base: base, actions: actions)
        let originalAsset = try actions[1].asset(in: proposal.book)
        var submitted: [InvestmentAgentAction]?
        let editor = InvestmentEditorDraft(proposal: proposal, index: 1, base: base.book) { submitted = $0 }
        precondition(proposal.entryEditorIndices == [1])
        let initial = try editor.editingBook()
        precondition(initial.asset(originalAsset.id) == nil && submitted == nil)
        try await editor.submit(["quantity": "10", "price": "12", "fee": "", "account_id": base.book.accounts[0].id.uuidString], asset: originalAsset)
        let revised = try InvestmentAgentProposal(base: base, actions: submitted!)
        let event = revised.book.accounts[0].events.last!
        precondition(event.quantity == 10 && event.price == 12 && event.fee == nil)
        precondition(revised.preview.summary == "1 笔交易" && revised.entryEditorIndices == [1])
        precondition(proposal.book.accounts[0].events.last?.quantity == 1153)
        precondition(base.book.accounts[0].events.count == 2 && base.book.asset(originalAsset.id) == nil)
    }

    private static func nativeEditorKeepsSharedRegistrationsAndOtherEntries() throws {
        let (base, initial) = try stockDraft()
        var second = initial[1]
        second.values["quantity"] = "2"
        let proposal = try InvestmentAgentProposal(base: base, actions: initial + [second])
        let shared = try second.asset(in: proposal.book)
        precondition(proposal.entryEditorIndices == [1, 2])
        let later = InvestmentEditorDraft(proposal: proposal, index: 2, base: base.book) { _ in }
        let context = try later.editingBook()
        precondition(context.asset(shared.id) != nil)
        precondition(context.accounts[0].events.last?.assetID == shared.id)
        precondition(context.accounts[0].events.last?.quantity == 1153)
        let revised = try later.replacing(values: ["quantity": "3"], selectedAsset: shared)
        precondition(revised.filter { $0.kind == .addAsset }.count == 1)
        let laterPreview = try InvestmentAgentProposal(base: base, actions: revised)
        precondition(laterPreview.book.accounts[0].events.suffix(2).map(\.quantity) == [1153, 3])

        var another = shared
        another.id = UUID()
        another.code = "ALT"
        another.market = "XNAS"
        let first = InvestmentEditorDraft(proposal: proposal, index: 1, base: base.book) { _ in }
        let split = try first.replacing(values: ["quantity": "1"], selectedAsset: another)
        precondition(split.filter { $0.kind == .addAsset }.count == 2)
        let splitPreview = try InvestmentAgentProposal(base: base, actions: split)
        let events = Array(splitPreview.book.accounts[0].events.suffix(2))
        precondition(events.map(\.quantity) == [1, 2])
        precondition(splitPreview.book.asset(events[0].assetID)?.code == "ALT")
        precondition(splitPreview.book.asset(events[1].assetID)?.code == "HKO")
    }

    private static func nativeEditorUsesTheBalanceBeforeItsEntry() throws {
        let account = InvestmentAccount(name: "余额测试", currency: .usd, type: .securities)
        let target = InvestmentAccount(name: "划转目标", currency: .usd, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account, target])
        let date = InvestmentEditorDraft.day.string(from: InvestmentBook.day())
        try book.post(.init(day: InvestmentBook.day(), kind: .deposit, amount: 100), accountID: account.id)
        let actions: [InvestmentAgentAction] = [
            .init(kind: .addEvent, values: ["account_id": account.id.uuidString, "event_type": "deposit", "amount": "50", "date": date]),
            .init(kind: .transfer, values: ["account_id": account.id.uuidString, "target_id": target.id.uuidString, "amount": "20", "date": date])
        ]
        let base = snapshot(book)
        let proposal = try InvestmentAgentProposal(base: base, actions: actions)
        let editor = InvestmentEditorDraft(proposal: proposal, index: 1, base: book) { _ in }
        let context = try editor.editingBook()
        let cash = try context.ledger(context.account(account.id)!).cash
        precondition(cash == 150)
        let revised = try editor.replacing(values: ["amount": "30", "remaining": "120", "received": ""])
        precondition(revised[1].values["remaining"] == nil)
        let preview = try InvestmentAgentProposal(base: base, actions: revised)
        let after = try preview.book.ledger(preview.book.account(account.id)!).cash
        precondition(after == 120 && book.accounts[0].events.count == 1)
    }

    private static func planActionsSupportEveryPeriod() throws {
        let account = InvestmentAccount(name: "定投周期", currency: .cny, type: .securities)
        let first = InvestmentBook.calendar.date(from: DateComponents(year: 2026, month: 11, day: 1))!
        for frequency in InvestmentPlanFrequency.allCases {
            var book = InvestmentClosingPriceFixtures.book(accounts: [account])
            var values = ["account_id": account.id.uuidString, "plan_type": "deposit", "amount": "100",
                          "frequency": frequency.rawValue, "enabled": "true"]
            if frequency != .daily { values["schedule_day"] = frequency == .monthly ? "31" : "1" }
            let action = InvestmentAgentAction(kind: .plan, values: values)
            precondition(action.form(in: book).missing.isEmpty)
            try action.apply(to: &book, today: first)
            let plan = book.plans[0]
            precondition(plan.schedule.frequency == frequency && plan.nextDay > first)
            let update = InvestmentAgentAction(kind: .plan, values: ["plan_id": plan.id.uuidString, "amount": "200"])
            try update.apply(to: &book, today: first)
            precondition(book.plans[0].schedule == plan.schedule && book.plans[0].nextDay == plan.nextDay)
            precondition(book.plans[0].amount == 200 && book.plans.count == 1)
        }
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        try InvestmentAgentAction(kind: .plan, values: ["account_id": account.id.uuidString, "plan_type": "deposit", "amount": "100",
            "frequency": "monthly", "schedule_day": "8", "enabled": "true"]).apply(to: &book, today: first)
        let changed = InvestmentAgentAction(kind: .plan, values: ["plan_id": book.plans[0].id.uuidString, "frequency": "biweekly"])
        precondition(changed.form(in: book).missing == ["执行日"])
        do { try changed.apply(to: &book, today: first); preconditionFailure("missing weekday") }
        catch is InvestmentError { }
        for day in ["1", "invalid"] {
            let invalid = InvestmentAgentAction(kind: .plan, values: ["account_id": account.id.uuidString, "plan_type": "deposit", "amount": "100",
                "frequency": "daily", "schedule_day": day, "enabled": "true"])
            do { try invalid.apply(to: &book, today: first); preconditionFailure("invalid daily schedule") }
            catch is InvestmentError { }
        }
    }

    private static func nativeEditorPreservesPlanIdentityAndCanClearItsAsset() throws {
        let account = InvestmentAccount(name: "定投测试", currency: .usd, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let asset = InvestmentAsset(name: "Example", code: "TEST", market: "US", kind: .stock, currency: .usd)
        _ = try book.register(asset)
        let plan = InvestmentAgentAction(kind: .plan, values: ["account_id": account.id.uuidString,
            "asset_id": asset.id.uuidString, "plan_type": "buy", "amount": "10", "frequency": "monthly", "schedule_day": "8", "enabled": "true"])
        try plan.apply(to: &book)
        let id = book.plans[0].id
        let proposal = try InvestmentAgentProposal(base: snapshot(book), actions: [.init(kind: .plan, values: ["plan_id": id.uuidString, "amount": "20"])])
        let editor = InvestmentEditorDraft(proposal: proposal, index: 0, base: book) { _ in }
        let actions = try editor.replacing(values: ["plan_type": "deposit", "asset_id": "", "amount": "30"])
        let revised = try InvestmentAgentProposal(base: snapshot(book), actions: actions)
        precondition(revised.book.plans.count == 1 && revised.book.plans[0].id == id)
        precondition(revised.book.plans[0].assetID == nil && revised.book.plans[0].amount == 30)
        precondition(revised.book.plans[0].schedule.day == 8 && book.plans[0].amount == 10)
    }

    private static func deletionPreviewsHaveNoEntryEditor() throws {
        let (base, actions) = try stockDraft()
        let committed = try InvestmentAgentProposal(base: base, actions: actions).book
        let entry = committed.accounts[0].events.last!
        let removal = InvestmentAgentAction(kind: .deleteEvent, values: ["account_id": committed.accounts[0].id.uuidString, "event_id": entry.id.uuidString])
        let proposal = try InvestmentAgentProposal(base: snapshot(committed), actions: [removal])
        precondition(!proposal.editable && proposal.entryEditorIndices.isEmpty)
        precondition(proposal.preview.items.count == 1 && proposal.preview.items[0].operation == .remove)
        let editor = InvestmentEditorDraft(proposal: proposal, index: 0, base: committed) { _ in }
        do {
            _ = try editor.replacing(values: ["quantity": "1"])
            preconditionFailure("Deletion must not open a data entry form")
        } catch is InvestmentError { }
        precondition(committed.accounts[0].events.last?.id == entry.id)
    }

    private static func nativeEditorKeepsOptionalValuationInTheSamePreview() throws {
        let account = InvestmentAccount(name: "保险", currency: .hkd, type: .insurance)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let date = InvestmentEditorDraft.day.string(from: InvestmentBook.day())
        try book.post(.init(day: InvestmentBook.day(), kind: .deposit, amount: 100), accountID: account.id)
        let actions: [InvestmentAgentAction] = [
            .init(kind: .addAsset, values: ["name": "保险产品", "symbol": "PRODUCT", "currency": "HKD", "asset_type": "insurance"]),
            .init(kind: .addEvent, values: ["account_id": account.id.uuidString, "asset_id": "PRODUCT", "date": date,
                "event_type": "buy", "quantity": "10", "price": "1"])
        ]
        let base = snapshot(book)
        let proposal = try InvestmentAgentProposal(base: base, actions: actions)
        let asset = try actions[1].asset(in: proposal.book)
        let editor = InvestmentEditorDraft(proposal: proposal, index: 1, base: book) { _ in }
        let revised = try InvestmentAgentProposal(base: base, actions: editor.replacing(values: [:], selectedAsset: asset, quote: 2))
        precondition(revised.entryEditorIndices == [1] && revised.preview.summary == "1 笔交易")
        precondition(revised.preview.items[0].groups.contains { $0.title == "估值信息" })
        let editing = InvestmentEditorDraft(proposal: revised, index: 1, base: book) { _ in }
        let selected = try revised.actions[1].asset(in: revised.book)
        let next = try editing.replacing(values: ["price": "12"], selectedAsset: selected, quote: 3)
        precondition(next.filter { $0.kind == .quote }.count == 1)
        let preview = try InvestmentAgentProposal(base: base, actions: next)
        let target = try next[1].asset(in: preview.book)
        precondition(preview.book.quote(target.id)?.price == 3)
        let cleared = try editing.replacing(values: [:], selectedAsset: selected)
        precondition(!cleared.contains { $0.kind == .quote })
    }

    private static func proposalRetainsCashImpactAndAutomaticallyAddedDeposit() throws {
        var book = InvestmentClosingPriceFixtures.book()
        let account = InvestmentAccount(name: "测试证券", currency: .usd, type: .securities)
        book.accounts = [account]
        let asset = InvestmentAsset(name: "Example", code: "TEST", market: "US", kind: .stock, currency: .usd)
        let assetID = try book.register(asset)
        let date = InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.day())
        let action = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString, "asset_id": assetID.uuidString,
            "date": date, "event_type": "buy", "quantity": "5", "price": "220.50", "fee": "1.25", "auto_fund": "true"])
        let preview = try InvestmentAgentProposal(base: snapshot(book), actions: [action])
        precondition(preview.changes.count == 2 && book.accounts[0].events.isEmpty)
        precondition(Set(preview.changes.flatMap(\.fields).filter { $0.id == "cash_change" }.compactMap(\.after)) == ["USD 1103.75", "USD -1103.75"])
        precondition(preview.preview.summary == "1 笔交易")
        precondition(preview.preview.items[0].groups.contains { $0.title.hasPrefix("同时记入") })
        try book.post(.init(day: InvestmentBook.day(), kind: .deposit, amount: 2_000), accountID: account.id)
        let funded = try InvestmentAgentProposal(base: snapshot(book), actions: [action])
        let ledger = try funded.book.ledger(funded.book.accounts[0])
        precondition(ledger.cash == 2_000 && funded.changes.count == 2,
                     "Assistant preview must add the full purchase debit even when existing cash covers it")
    }

    private static func rejectsMalformedModelArguments() throws {
        let malformed: [[String: Any]] = [
            ["actions": [["action": "commit"]]],
            ["actions": [["action": "refresh_market", "unexpected": "1"]]],
            ["actions": [["action": "add_event", "date": "2026-11-10", "event_type": "buy"]]]
        ]
        for input in malformed {
            do { _ = try InvestmentAgentAction.parse(input); preconditionFailure("Invalid model operation was accepted") }
            catch is InvestmentError { continue }
        }
    }

    private static func insuranceWithdrawalsUseOptionalCashValue() throws {
        for currency in [InvestmentCurrency.cny, .hkd] {
            let owner = InvestmentAccount(name: "保险", currency: currency, type: .insurance)
            var book = InvestmentClosingPriceFixtures.book(accounts: [owner])
            let id = try book.register(.init(name: "保单", code: "POLICY", market: "", kind: .insurance, currency: currency))
            let day = InvestmentBook.day()
            try book.post(.init(day: day, kind: .opening, assetID: id, quantity: 1, price: 10_000), accountID: owner.id)
            book.addQuotes([.init(day: day, price: 8_000)], assetID: id)
            let action = InvestmentAgentAction(kind: .addEvent, values: ["account_id": owner.id.uuidString,
                "asset_id": id.uuidString, "date": InvestmentBook.snapshotDateFormatter().string(from: day),
                "event_type": "insurance_withdrawal", "amount": "2000"])
            let form = action.form(in: book)
            precondition(form.fields.contains { $0.key == "settled_amount" && !$0.required && $0.label.contains("选填") })
            precondition(form.fields.contains { $0.key == "amount" && $0.required && $0.label.contains(currency.rawValue) })
            let proposal = try InvestmentAgentProposal(base: snapshot(book), actions: [action])
            precondition(book.accounts[0].events.count == 1, "Preview must not change the live ledger")
            precondition(proposal.preview.items.flatMap(\.groups).flatMap(\.fields).contains { $0.label == "提取后现金价值（\(currency.rawValue)，选填）" })
            book = proposal.book
            let ledger = try book.ledger(book.accounts[0])
            precondition(ledger.cash == 2_000 && ledger.positions[id]?.quantity == 1)
            precondition(book.value(book.accounts[0])?.gain == -2_000)
            let entry = book.accounts[0].events.last!
            let edit = InvestmentAgentAction(kind: .editEvent, values: ["account_id": owner.id.uuidString,
                "event_id": entry.id.uuidString, "settled_amount": "5900"])
            try edit.apply(to: &book)
            precondition(book.value(book.accounts[0])?.gain == -2_100)
            var clear = edit
            clear.values["settled_amount"] = ""
            try clear.apply(to: &book)
            precondition(book.accounts[0].events.last?.settledAmount == nil)
            precondition(book.value(book.accounts[0])?.gain == -2_000)
        }
    }

    private static func premiumEditUsesBackfilledSameDayCash() throws {
        let owner = InvestmentAccount(name: "保险", currency: .cny, type: .insurance)
        var book = InvestmentClosingPriceFixtures.book(accounts: [owner])
        let id = try book.register(.init(name: "保单", code: "POLICY", market: "", kind: .insurance, currency: .cny))
        let day = InvestmentBook.day()
        try book.post(.init(day: day, kind: .deposit, amount: 110_000), accountID: owner.id)
        try book.post(.init(day: day, kind: .buy, assetID: id, quantity: 1, price: 110_000), accountID: owner.id)
        let entry = book.accounts[0].events.last!
        try book.post(.init(day: day, kind: .deposit, amount: 110_000), accountID: owner.id)
        let edit = InvestmentAgentAction(kind: .editEvent, values: ["account_id": owner.id.uuidString,
            "event_id": entry.id.uuidString, "price": "220000"])
        let form = edit.form(in: book)
        precondition(form.fields.first { $0.key == "event_type" }?.value == "首期保费")
        let proposal = try InvestmentAgentProposal(base: snapshot(book), actions: [edit])
        let ledger = try proposal.book.ledger(proposal.book.accounts[0])
        precondition(ledger.cash == 0 && ledger.positions[id]?.netCost == 220_000)
        precondition(proposal.book.accounts[0].events.count == 3)
        precondition(proposal.preview.items.contains { $0.title.contains("首期保费") })
    }

    private static func insuranceFormsAndPreviewsFollowPolicyCurrency() throws {
        for currency in [InvestmentCurrency.cny, .hkd] {
            let owner = InvestmentAccount(name: "保险账户", currency: currency, type: .insurance)
            var book = InvestmentClosingPriceFixtures.book(accounts: [owner])
            let id = try book.register(.init(name: "保单", code: "POLICY", market: "", kind: .insurance, currency: currency))
            let date = InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.day())
            let opening = InvestmentAgentAction(kind: .addEvent, values: ["account_id": owner.id.uuidString, "asset_id": id.uuidString,
                "date": date, "event_type": "opening", "quantity": "1", "price": "10000"])
            precondition(opening.form(in: book).fields.first { $0.key == "price" }?.label == "保费金额（\(currency.rawValue)）")
            let proposal = try InvestmentAgentProposal(base: snapshot(book), actions: [opening])
            precondition(proposal.preview.items.flatMap(\.groups).flatMap(\.fields).contains { $0.label == "保费金额（\(currency.rawValue)）" })
            book = proposal.book
            let quote = InvestmentAgentAction(kind: .quote, values: ["asset_id": id.uuidString, "date": date, "price": "8000"])
            precondition(quote.form(in: book).fields.first { $0.key == "price" }?.label == "现金价值（\(currency.rawValue)）")
            try quote.apply(to: &book)
            precondition(book.value(book.accounts[0])?.value == 8000)
            let sale = InvestmentAgentAction(kind: .addEvent, values: ["account_id": owner.id.uuidString, "asset_id": id.uuidString,
                "date": date, "event_type": "sell", "quantity": "1", "price": "8000"])
            precondition(sale.form(in: book).fields.first { $0.key == "price" }?.label == "退保到账金额（\(currency.rawValue)）")
        }
    }

    private static func genericDraftsUseBalanceFormsAndRejectContracts() throws {
        let account = InvestmentAccount(name: "Binance", currency: .usd, type: .crypto)
        let base = snapshot(.init(accounts: [account]))
        let date = InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.day())
        let actions: [InvestmentAgentAction] = [
            .init(kind: .addAsset, values: ["name": "策略账户", "currency": "USD", "asset_type": "generic"]),
            .init(kind: .addEvent, values: ["account_id": account.id.uuidString, "asset_id": "策略账户", "event_type": "buy",
                "date": date, "price": "10000", "settled_amount": "10400", "auto_fund": "true"])
        ]
        let proposal = try InvestmentAgentProposal(base: base, actions: actions)
        precondition(proposal.book.value(proposal.book.accounts[0])?.gain == 400)
        precondition(proposal.entryEditorIndices == [1])
        precondition(proposal.preview.items.contains { $0.groups.flatMap(\.fields).contains { $0.label == "投入金额（USD）" } })
        let edit = InvestmentEditorDraft(proposal: proposal, index: 1, base: base.book) { _ in }
        let revised = try edit.replacing(values: ["settled_amount": "10800"])
        let replacement = try InvestmentAgentProposal(base: base, actions: revised)
        precondition(replacement.book.value(replacement.book.accounts[0])?.gain == 800)
        var book = replacement.book
        let adjustment = InvestmentAgentAction(kind: .assetBalance, values: ["account_id": account.id.uuidString, "asset_id": "策略账户", "date": date, "amount": "11200"])
        precondition(adjustment.form(in: book).missing.isEmpty)
        try adjustment.apply(to: &book)
        precondition(book.value(book.accounts[0])?.gain == 1200)
        let adjustPreview = try InvestmentAgentProposal(base: snapshot(replacement.book), actions: [adjustment])
        precondition(adjustPreview.preview.summary == "1 笔交易")
        for args: [String: String] in [
            ["action": "add_asset", "name": "已移除", "symbol": "BTCUSDT", "currency": "USD", "asset_type": "crypto_contract"],
            ["action": "funding_balance", "amount": "1"]
        ] {
            do { _ = try InvestmentAgentAction.parse(["actions": [args]]); preconditionFailure("removed crypto contract accepted") }
            catch is InvestmentError { }
        }
    }

    private static func stockDraft() throws -> (InvestmentAgentSnapshot, [InvestmentAgentAction]) {
        let account = InvestmentAccount(name: "证券账户", currency: .usd, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let token = try book.register(.init(name: "已有持仓", code: "TRX", market: "XNAS", kind: .stock, currency: .usd))
        let day = InvestmentBook.day()
        try book.post(.init(day: day, kind: .deposit, amount: 10000), accountID: account.id)
        try book.post(.init(day: day, kind: .buy, assetID: token, quantity: 1000, price: 1), accountID: account.id)
        return (snapshot(book), [
            .init(kind: .addAsset, values: ["name": "示例股票", "symbol": "HKO", "currency": "USD", "asset_type": "stock", "market": "XNAS"]),
            .init(kind: .addEvent, values: ["account_id": account.id.uuidString, "asset_id": "HKO",
                "date": InvestmentBook.snapshotDateFormatter().string(from: day), "event_type": "buy", "quantity": "1153", "price": "0.32", "fee": "0"])
        ])
    }







    private static func followUpReplacesUncommittedDraft() throws {
        let (base, actions) = try stockDraft()
        let original = try InvestmentAgentProposal(base: base, actions: actions)
        var corrected = original.actions
        corrected[1].values["quantity"] = "1100"
        let replacement = try InvestmentAgentProposal(base: base, actions: corrected)
        precondition(original.id != replacement.id && replacement.book.accounts[0].events.count == 3)
        precondition(original.book.accounts[0].events.last?.quantity == 1153)
        precondition(replacement.book.accounts[0].events.last?.quantity == 1100)
        let restored = replacement.restored(for: UUID())
        let context = try InvestmentAgentConversation.draftContext(restored, stale: true)
        let json = String(context[context.firstIndex(of: "{")!...])
        let object = try JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
        let parsed = try InvestmentAgentAction.parse(object)
        precondition(parsed.map(\.values) == corrected.map(\.values))
        precondition(context.contains("账本已变化") && context.contains("尚未写入"))
        precondition(!context.contains(original.id.uuidString) && !context.contains("1153"))
        let emptyContext = try InvestmentAgentConversation.draftContext(nil, stale: false)
        precondition(emptyContext.contains("当前没有待确认草稿"))
    }



    private static func formInspectionCollectsMissingFieldsWithoutWriting() throws {
        let (base, actions) = try stockDraft()
        let partial = try InvestmentAgentAction.parse(["actions": [
            ["action": "add_asset", "asset_type": "stock", "name": "示例股票"],
            ["action": "add_event", "event_type": "buy"]
        ]], requireComplete: false)
        let inspection = InvestmentAgentAction.inspect(partial, in: base.book)
        let instrumentMissing = inspection[0]["missing"] as! [String]
        precondition(Set(["报价币种", "代码"]).isSubset(of: Set(instrumentMissing)))
        let tradeMissing = inspection[1]["missing"] as! [String]
        precondition(Set(["所属账户", "已选标的", "成交日期"]).isSubset(of: Set(tradeMissing)))
        precondition(base.book.assets.count == 1 && base.book.accounts[0].events.count == 2)
        let ready = InvestmentAgentAction.inspect(actions, in: base.book)
        precondition(ready.allSatisfy { ($0["missing"] as? [String])?.isEmpty == true && $0["validation_error"] == nil })
        let form = InvestmentAgentAction(kind: .cashBalance, values: [:]).form(in: base.book)
        precondition(form.fields.first { $0.key == "account_id" }?.value == nil, "Even one account is not evidence of the user's intended account")
        precondition(form.fields.first { $0.key == "account_id" }?.choices.first?.title == "证券账户 · USD")
    }



    private static func unitPricePrecisionMatchesEntryForms() throws {
        let day = InvestmentBook.day()
        let date = InvestmentBook.snapshotDateFormatter().string(from: day)
        let examples: [(InvestmentKind, InvestmentCurrency, String, String)] = [
            (.stock, .cny, "600036.SH", "XSHG"), (.etf, .cny, "159941.SZ", "XSHE"),
            (.stock, .usd, "AAPL", "XNAS"), (.etf, .usd, "QQQM", "XNAS"),
            (.stock, .hkd, "00700.HK", InvestmentAsset.stockConnectMarket),
            (.etf, .hkd, "02800.HK", InvestmentAsset.stockConnectMarket),
            (.fund, .cny, "017356.OF", ""), (.crypto, .usd, "BTC", "")
        ]
        for (kind, currency, code, market) in examples {
            let account = InvestmentAccount(name: "单价校验", currency: currency == .hkd ? .cny : currency,
                                            type: kind == .crypto ? .crypto : kind == .fund ? .fundWealth : .securities)
            var book = InvestmentClosingPriceFixtures.book(accounts: [account])
            let id = try book.register(.init(name: code, code: code, market: market, kind: kind, currency: currency))
            try book.post(.init(day: day, kind: .deposit, amount: 10000), accountID: account.id)
            var buy = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString,
                "asset_id": id.uuidString, "date": date, "event_type": "buy", "quantity": "1", "price": "12.3456", "fee": "0.01"])
            if currency == .hkd {
                buy.values["settled_amount"] = "12.35"
                buy.values.removeValue(forKey: "fee")
            }
            let checked = InvestmentAgentAction.inspect([buy], in: book)
            precondition(checked[0]["validation_error"] == nil && (checked[0]["missing"] as? [String])?.isEmpty == true,
                         "\(code): \(checked[0])")
            let proposal = try InvestmentAgentProposal(base: snapshot(book), actions: [buy])
            let original = proposal.book.accounts[0].events.last!
            precondition(original.price == Decimal(string: "12.3456"))
            precondition(book.accounts[0].events.count == 1, "Inspection and preview must not write the input book")
            let edit = InvestmentAgentAction(kind: .editEvent, values: ["account_id": account.id.uuidString,
                "event_id": original.id.uuidString, "price": "13.4567"])
            precondition(InvestmentAgentAction.inspect([edit], in: proposal.book)[0]["validation_error"] == nil,
                         "Editing resolves the existing asset without requiring asset_id again")
            let edited = try InvestmentAgentProposal(base: snapshot(proposal.book), actions: [edit])
            precondition(edited.book.accounts[0].events.last?.price == Decimal(string: "13.4567"))
            var invalidBuy = buy
            invalidBuy.values["price"] = "12.34567"
            var invalidEdit = edit
            invalidEdit.values["price"] = "13.45678"
            for (action, context) in [(invalidBuy, book), (invalidEdit, proposal.book)] {
                precondition((InvestmentAgentAction.inspect([action], in: context)[0]["validation_error"] as? String)?.contains("4 位小数") == true)
                do {
                    _ = try InvestmentAgentProposal(base: snapshot(context), actions: [action])
                    preconditionFailure("AI unit prices must reject more than four decimal places")
                } catch is InvestmentError { }
            }
            for key in ["amount", "fee", "settled_amount"] {
                var invalidMoney = buy
                invalidMoney.values[key] = "1.234"
                precondition((InvestmentAgentAction.inspect([invalidMoney], in: book)[0]["validation_error"] as? String)?.contains("通常最多 2 位小数") == true,
                             "Allowing four-place unit prices must not relax monetary fields")
            }
            var opening = buy
            opening.values["event_type"] = "opening"
            opening.values.removeValue(forKey: "fee")
            precondition(InvestmentAgentAction.inspect([opening], in: book)[0]["validation_error"] == nil,
                         "Initial positions use the same unit-price rule")
        }
        for kind in [InvestmentKind.wealth, .insurance] {
            let account = InvestmentAccount(name: "金额校验", currency: .cny, type: kind == .insurance ? .insurance : .fundWealth)
            var book = InvestmentClosingPriceFixtures.book(accounts: [account])
            let id = try book.register(.init(name: "金额产品", code: "PRODUCT", market: "", kind: kind, currency: .cny))
            try book.post(.init(day: day, kind: .deposit, amount: 100), accountID: account.id)
            let buy = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString,
                "asset_id": id.uuidString, "date": date, "event_type": "buy", "price": "1.234", "settled_amount": "1.23"])
            precondition((InvestmentAgentAction.inspect([buy], in: book)[0]["validation_error"] as? String)?.contains("通常最多 2 位小数") == true,
                         "Premiums and wealth purchases are amounts, even though their action key is price")
        }
    }

    private static func businessActionsGroupLinkedRecords() throws {
        let day = InvestmentBook.day()
        let date = InvestmentBook.snapshotDateFormatter().string(from: day)
        let account = InvestmentAccount(name: "证券", currency: .usd, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let asset = try book.register(.init(name: "Example", code: "EX", market: "US", kind: .stock, currency: .usd))
        try book.post(.init(day: day, kind: .deposit, amount: 1000), accountID: account.id)
        try book.post(.init(day: day, kind: .buy, assetID: asset, quantity: 10, price: 10), accountID: account.id)
        let distribution = InvestmentAgentAction(kind: .distribution, values: ["account_id": account.id.uuidString,
            "asset_id": asset.uuidString, "date": date, "amount": "4", "quantity": "2"])
        let dividend = try InvestmentAgentProposal(base: snapshot(book), actions: [distribution])
        precondition(dividend.changes.count == 2 && dividend.preview.summary == "1 笔交易")
        precondition(dividend.preview.items[0].sourceIDs.count == 2)
        let buy = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString,
            "asset_id": asset.uuidString, "date": date, "event_type": "buy", "quantity": "1", "price": "10"])
        let identical = try InvestmentAgentProposal(base: snapshot(book), actions: [buy, buy])
        precondition(identical.preview.summary == "2 笔交易")
        precondition(identical.preview.items.allSatisfy { $0.sourceIDs.count == 1 })
        precondition(identical.preview.items[0].sourceIDs.isDisjoint(with: identical.preview.items[1].sourceIDs))
        let balance = try InvestmentAgentProposal(base: snapshot(book), actions: [
            .init(kind: .balanceAccount, values: ["name": "储蓄", "category": "cash", "amount": "500", "date": date])])
        precondition(balance.changes.count == 2 && balance.preview.summary == "1 项操作")
        precondition(balance.preview.items[0].sourceIDs == Set(balance.changes.map(\.id)))
    }

    private static func cashBalanceUsesAdjustment() throws {
        for type in [InvestmentAccountType.securities, .crypto] {
            let account = InvestmentAccount(name: "余额核对", currency: .usd, type: type)
            var book = InvestmentClosingPriceFixtures.book(accounts: [account])
            let day = InvestmentBook.day()
            try book.post(.init(day: day, kind: .deposit, amount: 100), accountID: account.id)
            let action = InvestmentAgentAction(kind: .cashBalance, values: ["account_id": account.id.uuidString,
                "date": InvestmentBook.snapshotDateFormatter().string(from: day), "amount": "80"])
            try action.apply(to: &book)
            precondition(book.accounts[0].events.last?.kind == .adjustment && book.accounts[0].events.last?.amount == -20)
            let ledger = try book.ledger(book.accounts[0])
            precondition(ledger.cash == 80)
        }
    }

    private static func termDepositsAndPlansFollowPageForms() throws {
        let account = InvestmentAccount(name: "存款", currency: .cny, type: .deposits)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let day = InvestmentBook.day()
        let date = InvestmentBook.snapshotDateFormatter().string(from: day)
        let maturity = InvestmentBook.snapshotDateFormatter().string(from: InvestmentBook.addDays(365, to: day))
        try book.post(.init(day: day, kind: .deposit, amount: 1000), accountID: account.id)
        let setup = InvestmentAgentAction(kind: .addAsset, values: ["name": "一年定存", "currency": "CNY", "asset_type": "deposit",
            "annual_rate": "2", "maturity_date": maturity])
        precondition(setup.form(in: book).missing.isEmpty && !setup.form(in: book).fields.contains { $0.key == "symbol" })
        let entry = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString,
            "asset_id": "一年定存", "event_type": "buy", "date": date, "price": "1000", "settled_amount": "1000"])
        let proposal = try InvestmentAgentProposal(base: snapshot(book), actions: [setup, entry])
        precondition(proposal.preview.summary == "1 笔交易" && proposal.book.accounts[0].events.last?.quantity == 1)
        let stored = proposal.book.assets.values.first!
        precondition(!proposal.preview.items.flatMap(\.groups).flatMap(\.fields).contains { ($0.after ?? "").contains(stored.code) })
        let context = InvestmentAgentAction.inspect([setup, entry], in: book)
        precondition(context.allSatisfy { ($0["missing"] as? [String])?.isEmpty == true && $0["validation_error"] == nil })
        let unclear = InvestmentAgentAction(kind: .plan, values: ["account_id": account.id.uuidString, "amount": "100", "frequency": "monthly", "schedule_day": "5", "enabled": "true"])
        precondition(unclear.form(in: book).missing == ["任务类型"])
        let plan = InvestmentAgentAction(kind: .plan, values: ["plan_type": "deposit", "account_id": account.id.uuidString, "amount": "100", "frequency": "monthly", "schedule_day": "5", "enabled": "true"])
        try plan.apply(to: &book)
        let paused = InvestmentAgentAction(kind: .plan, values: ["plan_id": book.plans[0].id.uuidString, "enabled": "false"])
        precondition(paused.form(in: book).missing.isEmpty)
        try paused.apply(to: &book)
        precondition(!book.plans[0].enabled && book.plans[0].amount == 100)
        let deleted = try InvestmentAgentProposal(base: snapshot(book), actions: [.init(kind: .removePlan, values: ["plan_id": book.plans[0].id.uuidString])])
        precondition(deleted.preview.summary == "1 项操作" && deleted.destructive)
        precondition(!deleted.preview.items.flatMap(\.groups).flatMap(\.fields).contains { ($0.before ?? "").contains("未找到") })
    }

    private static func editingEntriesKeepsPageSignAndClearingRules() throws {
        let day = InvestmentBook.day()
        let source = InvestmentAccount(name: "美元", currency: .usd, type: .crypto)
        let target = InvestmentAccount(name: "人民币", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [source, target])
        try book.post(.init(day: day, kind: .deposit, amount: 1000), accountID: source.id)
        try book.transfer(from: source.id, to: target.id, amount: 20, remaining: 980, received: 140, on: day)
        let outgoing = book.accounts[0].events.last!
        let edit = InvestmentAgentAction(kind: .editEvent, values: ["account_id": source.id.uuidString,
            "event_id": outgoing.id.uuidString, "amount": "25", "counterpart_amount": "170"])
        precondition(edit.form(in: book).fields.contains { $0.key == "counterpart_amount" && $0.label == "对方到账金额（CNY）" })
        let transfer = try InvestmentAgentProposal(base: snapshot(book), actions: [edit])
        precondition(transfer.book.accounts[0].events.last?.amount == -25 && transfer.book.accounts[1].events.last?.amount == 170)
        precondition(transfer.preview.summary == "1 笔交易" && transfer.preview.items[0].sourceIDs.count == 2)
        let token = try book.register(.init(name: "TRON", code: "TRX", market: "", kind: .crypto, currency: .usd))
        try book.post(.init(day: day, kind: .buy, assetID: token, quantity: 10, price: 1, fee: 2), accountID: source.id)
        let purchase = book.accounts[0].events.last!
        let clearFee = InvestmentAgentAction(kind: .editEvent, values: ["account_id": source.id.uuidString,
            "event_id": purchase.id.uuidString, "fee": ""])
        let cleared = try InvestmentAgentProposal(base: snapshot(book), actions: [clearFee])
        precondition(cleared.book.accounts[0].events.last?.fee == nil)
        precondition(cleared.preview.items[0].groups.flatMap(\.fields).contains { $0.id == "fee" && $0.before == "2" && $0.after == "未填写" })
        try book.adjustSpotBalance(assetID: token, accountID: source.id, balance: 8, on: day)
        let adjustment = book.accounts[0].events.last!
        let reduce = InvestmentAgentAction(kind: .editEvent, values: ["account_id": source.id.uuidString,
            "event_id": adjustment.id.uuidString, "quantity": "1"])
        try reduce.apply(to: &book)
        precondition(book.accounts[0].events.last?.quantity == -1)
        precondition(reduce.form(in: book).fields.contains { $0.key == "quantity" && $0.label == "减少数量" && $0.value == "1" })
    }

    private static func wealthActionsUseAmountsAndBalances() throws {
        let account = InvestmentAccount(name: "理财余额", currency: .cny, type: .fundWealth)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let day = InvestmentBook.day()
        let date = InvestmentEditorDraft.day.string(from: day)
        let id = try book.register(.init(name: "理财产品", code: "PRODUCT", market: "", kind: .wealth, currency: .cny))
        try book.post(.init(day: day, kind: .deposit, amount: 1000), accountID: account.id)
        let buy = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString,
            "asset_id": id.uuidString, "event_type": "buy", "date": date, "price": "500", "settled_amount": "510"])
        let form = buy.form(in: book)
        precondition(!form.fields.contains { $0.key == "quantity" })
        precondition(form.fields.first { $0.key == "price" }?.label == "申购金额（CNY）")
        precondition(form.fields.first { $0.key == "settled_amount" }?.required == true)
        try buy.apply(to: &book)
        let ledger = try book.ledger(book.accounts[0])
        precondition(ledger.positions[id]?.depositBalance == 510)
        let balance = InvestmentAgentAction(kind: .assetBalance, values: ["account_id": account.id.uuidString,
            "asset_id": id.uuidString, "date": date, "amount": "520"])
        try balance.apply(to: &book)
        precondition(book.value(book.accounts[0])?.gain == 20 && book.quotes[id]?.isEmpty != false)
        let manual = InvestmentAgentAction(kind: .quote, values: ["asset_id": id.uuidString, "date": date, "price": "1.1"])
        do {
            try manual.apply(to: &book)
            preconditionFailure("Wealth products no longer use unit NAV quotes")
        } catch is InvestmentError { }
        let encoded = try InvestmentServerRecords().encode(book, revision: 1)
        precondition(encoded["investment_manual_prices"]?.isEmpty == true)
        let missing = InvestmentAgentAction(kind: .addEvent, values: ["account_id": account.id.uuidString,
            "asset_id": id.uuidString, "event_type": "income", "date": date, "amount": "10"])
        do {
            try missing.apply(to: &book)
            preconditionFailure("An income payment requires the updated wealth balance")
        } catch is InvestmentError { }
    }

    private static func cryptoSpotQuotesRequireMarketData() throws {
        var book = InvestmentClosingPriceFixtures.book()
        let day = InvestmentBook.day()
        let date = InvestmentEditorDraft.day.string(from: day)
        let spot = try book.register(.init(name: "TRON", code: "TRX", market: "", kind: .crypto, currency: .usd))
        let stock = try book.register(.init(name: "Example", code: "TEST", market: "US", kind: .stock, currency: .usd))
        book.addQuotes([.init(day: day, price: 1, source: "Binance 现货")], assetID: spot)
        let manual = InvestmentAgentAction(kind: .quote, values: ["asset_id": spot.uuidString, "date": date, "price": "99"])
        do {
            try manual.apply(to: &book)
            preconditionFailure("Crypto spot prices must not be overwritten by manual quotes")
        } catch let error as InvestmentError {
            precondition(error.localizedDescription.contains("不支持手动报价"))
        }
        precondition(book.quote(spot)?.price == 1 && book.quote(spot)?.source == "Binance 现货")
        let inspection = InvestmentAgentAction.inspect([manual], in: book)
        precondition((inspection[0]["validation_error"] as? String)?.contains("不支持手动报价") == true)

        book.addQuotes([.init(day: day, price: 2, source: "Binance 现货")], assetID: spot)
        precondition(book.quote(spot)?.price == 2, "Market refresh must still update crypto spot quotes")
        let stockQuote = InvestmentAgentAction(kind: .quote, values: ["asset_id": stock.uuidString, "date": date, "price": "20"])
        do {
            try stockQuote.apply(to: &book)
            preconditionFailure("Stocks must use market data")
        } catch let error as InvestmentError { precondition(error.localizedDescription.contains("不支持手动报价")) }
        precondition(stockQuote.form(in: book).fields.contains { $0.key == "price" } == false)
        precondition(book.quote(stock) == nil)
    }

    private static func requirePreview(_ value: Bool, _ message: String = "") { precondition(value, message) }

    private static func previewChecksOnlyRelatedSourcesAndMergesSafely() throws {
        let day = InvestmentBook.day()
        let first = InvestmentAccount(name: "相关账户", currency: .cny, type: .securities)
        let second = InvestmentAccount(name: "其他账户", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [first, second])
        try book.post(.init(day: day, kind: .deposit, amount: 1000), accountID: first.id)
        try book.post(.init(day: day, kind: .deposit, amount: 2000), accountID: second.id)
        let asset = try book.register(.init(name: "测试股票", code: "600000.SH", market: "SH", kind: .stock, currency: .cny))
        let base = snapshot(book)
        func live(_ book: InvestmentBook) -> InvestmentAgentSnapshot {
            .init(book: book, session: base.session, generation: 100, revision: 40, dirtyFrom: nil, tables: [:])
        }
        let action = InvestmentAgentAction(kind: .addEvent, values: ["account_id": first.id.uuidString,
            "event_type": "buy", "asset_id": asset.uuidString, "date": InvestmentBook.snapshotDateFormatter().string(from: day),
            "quantity": "10", "price": "1"])
        let proposal = try InvestmentAgentProposal(base: base, actions: [action])
        try requirePreview(!proposal.isStale(comparedTo: live(book)), "Global generation alone must not expire a preview")
        var concurrent = book
        concurrent.accounts[1].name = "其他账户已更新"
        try concurrent.post(.init(day: day, kind: .deposit, amount: 20), accountID: second.id)
        concurrent.accounts.append(.init(name: "新账户", currency: .cny, type: .securities))
        concurrent.dailySnapshots = .init(through: day, values: [:], accountValues: [:])
        concurrent.addQuotes([.init(day: day, price: 2, source: "test", isDailyClose: true)], assetID: asset)
        concurrent.addExchangeRates([.init(day: day, price: 7)], for: .usd)
        try requirePreview(!proposal.isStale(comparedTo: live(concurrent)), "Other accounts, market observations and snapshot checkpoints must not expire a trade")
        let merged = try proposal.merging(into: live(concurrent))
        precondition(merged.account(first.id)?.events.count == 2)
        precondition(merged.account(second.id)?.name == "其他账户已更新" && merged.account(second.id)?.events.count == 2)
        precondition(merged.accounts.count == 3 && merged.dailySnapshots?.through == concurrent.dailySnapshots?.through,
                     "Merging must preserve the latest checkpoint, including any market-driven invalidation")
        precondition(merged.quote(asset)?.price == 2 && merged.fx[.usd]?.last?.price == 7)
        precondition(merged.tradingCalendars == concurrent.tradingCalendars)
        precondition(merged.account(first.id)?.events.last?.id == proposal.book.account(first.id)?.events.last?.id,
                     "Merging must preserve approved event identities and never replay an action with new IDs")

        var related = book
        try related.post(.init(day: day, kind: .deposit, amount: 1), accountID: first.id)
        try requirePreview(proposal.isStale(comparedTo: live(related)))
        do { _ = try proposal.merging(into: live(related)); preconditionFailure("Changed related account was accepted") }
        catch InvestmentAgentCommitError.stale {}
        related = book; related.accounts[0].name = "相关账户已修改"
        try requirePreview(proposal.isStale(comparedTo: live(related)))
        related = book; related.accounts[0].events[0].note = "修改相关流水"
        try requirePreview(proposal.isStale(comparedTo: live(related)))
        related = book; related.accounts[0].events.removeAll()
        try requirePreview(proposal.isStale(comparedTo: live(related)))
        related = book; related.accounts.removeFirst()
        try requirePreview(proposal.isStale(comparedTo: live(related)))
        related = book; related.assets[asset]?.name = "标的资料已变化"
        try requirePreview(proposal.isStale(comparedTo: live(related)))

        // Two independently prepared screenshots may both commit when their
        // accounts are independent; neither is allowed to erase the other's row.
        let other = InvestmentAgentAction(kind: .addEvent, values: ["account_id": second.id.uuidString,
            "event_type": "buy", "asset_id": asset.uuidString, "quantity": "5", "price": "2",
            "date": InvestmentBook.snapshotDateFormatter().string(from: day)])
        let otherProposal = try InvestmentAgentProposal(base: base, actions: [other])
        let afterFirst = try proposal.merging(into: live(book))
        try requirePreview(!otherProposal.isStale(comparedTo: live(afterFirst)))
        let afterBoth = try otherProposal.merging(into: live(afterFirst))
        precondition(afterBoth.account(first.id)?.events.count == 2 && afterBoth.account(second.id)?.events.count == 2)

        let newAccount = try InvestmentAgentProposal(base: base, actions: [.init(kind: .addAccount,
            values: ["name": "待新增", "currency": "CNY", "account_type": "securities"])])
        let appended = try newAccount.merging(into: live(concurrent))
        precondition(appended.accounts.map(\.name).suffix(2) == ["新账户", "待新增"], "New rows append without changing concurrent account order")
        let additions = try InvestmentAgentProposal(base: base, actions: [
            .init(kind: .addAccount, values: ["name": "先新增", "currency": "CNY", "account_type": "securities"]),
            .init(kind: .addAccount, values: ["name": "后新增", "currency": "CNY", "account_type": "securities"])
        ])
        let ordered = try additions.merging(into: live(concurrent))
        precondition(ordered.accounts.map(\.name).suffix(3) == ["新账户", "先新增", "后新增"], "Multiple additions retain their approved order after concurrent accounts")
        var duplicate = concurrent
        duplicate.accounts.append(.init(name: "待新增", currency: .cny, type: .securities))
        try requirePreview(newAccount.isStale(comparedTo: live(duplicate)), "A newly created matching account must be treated as a related change")
    }

    private static func transferPreviewChecksBothAccounts() throws {
        let first = InvestmentAccount(name: "转出", currency: .cny, type: .securities)
        let second = InvestmentAccount(name: "转入", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [first, second])
        let day = InvestmentBook.day()
        try book.post(.init(day: day, kind: .deposit, amount: 100), accountID: first.id)
        let base = snapshot(book)
        let proposal = try InvestmentAgentProposal(base: base, actions: [.init(kind: .transfer,
            values: ["account_id": first.id.uuidString, "target_id": second.id.uuidString, "amount": "10",
                     "date": InvestmentBook.snapshotDateFormatter().string(from: day)])])
        try book.post(.init(day: day, kind: .deposit, amount: 1), accountID: second.id)
        let current = InvestmentAgentSnapshot(book: book, session: base.session, generation: 8, revision: 4, dirtyFrom: nil, tables: [:])
        try requirePreview(proposal.isStale(comparedTo: current), "The receiving account is part of a transfer preview")
    }

    private static func persistedPreviewRetainsItsSourceAndOldPreviewIsDiscardable() throws {
        let base = snapshot(InvestmentClosingPriceFixtures.book())
        let proposal = try InvestmentAgentProposal(base: base, actions: [.init(kind: .addAccount,
            values: ["name": "新账户", "currency": "CNY", "account_type": "securities"])])
        let encoder = JSONEncoder()
        let data = try encoder.encode(proposal)
        let decoded = try JSONDecoder().decode(InvestmentAgentProposal.self, from: data)
        let restored = decoded.restored(for: UUID())
        let current = InvestmentAgentSnapshot(book: base.book, session: restored.session, generation: 99, revision: 5, dirtyFrom: nil, tables: [:])
        try requirePreview(restored.source != nil && !restored.isStale(comparedTo: current))
        var old = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        old.removeValue(forKey: "source")
        let unsupported = try JSONDecoder().decode(InvestmentAgentProposal.self, from: JSONSerialization.data(withJSONObject: old))
        try requirePreview(unsupported.source == nil && unsupported.isStale(comparedTo: current),
                     "Old previews must be identifiable for clearing rather than silently accepting an unverifiable baseline")
    }

    private static func snapshotPreviewIgnoresCheckpointsAndKeepsLatestMarketInputs() throws {
        let account = InvestmentAccount(name: "快照账户", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let day = InvestmentBook.addDays(-1, to: InvestmentBook.day())
        let asset = try book.register(.init(name: "测试股票", code: "600000.SH", market: "SH", kind: .stock, currency: .cny))
        try book.post(.init(day: day, kind: .opening, assetID: asset, quantity: 10, price: 1), accountID: account.id)
        book.addQuotes([.init(day: day, price: 1, source: "test", isDailyClose: true)], assetID: asset)
        let base = snapshot(book)
        var prepared = book
        prepared.addQuotes([.init(day: day, price: 2, source: "test", isDailyClose: true)], assetID: asset)
        prepared.dailySnapshots = prepared.makeDailySnapshots(through: day, rebuild: true)
        let proposal = try InvestmentAgentProposal(base: base, actions: [.init(kind: .rebuildSnapshots, values: [:])], prepared: prepared)
        var current = book
        current.dailySnapshots = .init(through: day, values: [:], accountValues: [:])
        current.addQuotes([.init(day: day, price: 3, source: "test", isDailyClose: true)], assetID: asset)
        let live = InvestmentAgentSnapshot(book: current, session: base.session, generation: 100, revision: 40, dirtyFrom: nil, tables: [:])
        try requirePreview(!proposal.isStale(comparedTo: live))
        let merged = try proposal.merging(into: live)
        precondition(merged.quote(asset)?.price == 3, "Approved older market observations must not overwrite a concurrent price update")
        precondition(merged.dailySnapshots?.values.isEmpty == true, "Snapshot confirmation recalculates from current inputs rather than restoring old output rows")
    }

    private static func deletingPositionDetectsNewReferencesInOtherAccounts() throws {
        let first = InvestmentAccount(name: "删除持仓", currency: .cny, type: .securities)
        let second = InvestmentAccount(name: "新引用", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [first, second])
        let day = InvestmentBook.day()
        let asset = try book.register(.init(name: "测试股票", code: "600000.SH", market: "SH", kind: .stock, currency: .cny))
        try book.post(.init(day: day, kind: .opening, assetID: asset, quantity: 10, price: 1), accountID: first.id)
        let base = snapshot(book)
        let proposal = try InvestmentAgentProposal(base: base, actions: [.init(kind: .removePosition,
            values: ["account_id": first.id.uuidString, "asset_id": asset.uuidString])])
        try book.post(.init(day: day, kind: .opening, assetID: asset, quantity: 1, price: 1), accountID: second.id)
        let live = InvestmentAgentSnapshot(book: book, session: base.session, generation: 100, revision: 40, dirtyFrom: nil, tables: [:])
        try requirePreview(proposal.isStale(comparedTo: live), "A new reference to a registration being removed changes the approved deletion scope")
    }

    private static func snapshotPreviewIncludesFetchedInputs() throws {
        let account = InvestmentAccount(name: "快照", currency: .cny, type: .securities)
        var book = InvestmentClosingPriceFixtures.book(accounts: [account])
        let day = InvestmentBook.addDays(-1, to: InvestmentBook.day())
        let asset = try book.register(.init(name: "Example", code: "600000.SH", market: "SH", kind: .stock, currency: .cny))
        try book.post(.init(day: day, kind: .deposit, amount: 1000), accountID: account.id)
        try book.post(.init(day: day, kind: .buy, assetID: asset, quantity: 10, price: 10), accountID: account.id)
        var prepared = book
        prepared.addQuotes([.init(day: day, price: 12, source: "东方财富")], assetID: asset)
        prepared.dailySnapshots = prepared.makeDailySnapshots(through: day, rebuild: true)
        let proposal = try InvestmentAgentProposal(base: snapshot(book), actions: [.init(kind: .rebuildSnapshots, values: [:])], prepared: prepared)
        precondition(proposal.snapshotsOnly, "The approved snapshot preview must use the separate-inputs/monthly-output confirmation path")
        precondition(proposal.changes.contains { $0.id.hasPrefix("market_daily_prices:") })
        precondition(!proposal.changes.contains { $0.id.hasPrefix("investment_manual_prices:") })
        precondition(proposal.changes.contains { $0.id.hasPrefix("investment_daily_snapshots:") })
        precondition(proposal.preview.summary == "1 项操作")
        precondition(proposal.preview.items[0].groups.first?.fields.contains { $0.label == "数据完整性" } == true)
        precondition(book.dailySnapshots == nil && book.quotes[asset]?.isEmpty != false)
    }





    private static func lifecycleActionsUseOneBusinessPreview() throws {
        let (base, actions) = try stockDraft()
        var committed = try InvestmentAgentProposal(base: base, actions: actions).book
        let owner = committed.accounts[0]
        let contract = committed.assets.values.first { $0.code == "HKO" }!
        committed.addQuotes([.init(day: InvestmentBook.day(), price: 1, source: "测试行情")], assetID: contract.id)
        precondition(committed.deletionMessage(accountID: owner.id, assetID: contract.id).contains("示例股票"))
        let deletion = try InvestmentAgentProposal(base: snapshot(committed), actions: [
            .init(kind: .removePosition, values: ["account_id": owner.id.uuidString, "asset_id": contract.id.uuidString])
        ])
        precondition(deletion.destructive && deletion.preview.items.count == 1)
        precondition(deletion.preview.items[0].title == "删除持仓")
        precondition(deletion.preview.items[0].groups.flatMap(\.fields).contains { $0.id == "records" && $0.before == "1 条" })
        precondition(deletion.book.accounts[0].events.count == 2 && deletion.book.asset(contract.id) == nil)
        precondition(deletion.preview.items[0].groups.flatMap(\.fields).contains { $0.id == "removed_assets" && $0.before == contract.displayName })
        precondition(!deletion.preview.items[0].groups.flatMap(\.fields).contains { $0.id == "retained_assets" })
        precondition(deletion.preview.items[0].sourceIDs.isSuperset(of: Set(deletion.changes.map(\.id))))
        let aliasDeletion = try InvestmentAgentProposal(base: snapshot(committed), actions: [
            .init(kind: .removePosition, values: ["account_id": owner.id.uuidString, "asset_id": contract.displayCode])
        ])
        precondition(aliasDeletion.preview.items[0].groups.flatMap(\.fields).contains { $0.id == "asset" && $0.before?.contains(contract.displayCode) == true })
        var shared = committed
        let anotherOwner = InvestmentAccount(name: "另一账户", currency: owner.currency, type: owner.type)
        shared.accounts.append(anotherOwner)
        shared.plans = [.init(accountID: anotherOwner.id, assetID: contract.id, amount: 10,
                              schedule: try .init(frequency: .monthly, day: 1), nextDay: InvestmentBook.day())]
        let retained = try InvestmentAgentProposal(base: snapshot(shared), actions: deletion.actions)
        precondition(retained.book.asset(contract.id) != nil && retained.book.quotes[contract.id] != nil)
        precondition(retained.preview.items[0].groups.flatMap(\.fields).contains { $0.id == "retained_assets" && $0.before?.contains(contract.displayName) == true })
        let rows = try InvestmentServerRecords().encode(deletion.book, revision: 1)
        precondition(rows["investment_derivative_event_details"]?.isEmpty == true)
        let deleteAccount = try InvestmentAgentProposal(base: snapshot(committed), actions: [
            .init(kind: .removeAccount, values: ["account_id": owner.id.uuidString])
        ])
        precondition(deleteAccount.book.accounts.isEmpty && deleteAccount.preview.items.count == 1)
        precondition(deleteAccount.book.assets.isEmpty)
        let fields = deleteAccount.preview.items[0].groups.flatMap(\.fields)
        precondition(fields.contains { $0.id == "records" && $0.before == "3 条" })
        precondition(fields.contains { $0.id == "consequence" && $0.before?.contains("无法撤销") == true })
        let invalid = InvestmentAgentAction(kind: .archiveAccount, values: ["account_id": owner.id.uuidString])
        precondition(InvestmentAgentAction.inspect([invalid], in: committed)[0]["validation_error"] != nil)
        let empty = InvestmentAccount(name: "空账户", currency: .usd, type: .crypto)
        let archived = try InvestmentAgentProposal(base: snapshot(.init(accounts: [empty])), actions: [
            .init(kind: .archiveAccount, values: ["account_id": empty.id.uuidString])
        ])
        precondition(archived.book.accounts[0].isArchived && archived.preview.items.count == 1)
        let restored = try InvestmentAgentProposal(base: snapshot(archived.book), actions: [
            .init(kind: .restoreAccount, values: ["account_id": empty.id.uuidString])
        ])
        precondition(!restored.book.accounts[0].isArchived && restored.preview.items.count == 1)
    }

    @MainActor
    private static func modelRetriesOnlyTheFailedRequest() async throws {
        let previousLogs = Set(HakoLogStore.shared.snapshot().entries.map(\.id))
        var sent: [Data] = []
        var waits: [Int] = []
        var notices: [Int] = []
        let client = LanguageModelClient(configuration: .init(baseURL: "https://privacy.example/private-path", model: "private-model", token: "private-token"),
            transport: { request in
                precondition(request.timeoutInterval == 600)
                sent.append(request.httpBody!)
                if sent.count < 3 { throw URLError(.networkConnectionLost) }
                return mockStream(request, events: openAIStream("private-reply"))
            }, retryDelay: { waits.append($0) })
        let input: [[String: Any]] = [["role": "user", "content": "private-question"],
            ["role": "assistant", "tool_calls": [["id": "call", "type": "function", "function": ["name": "read_ledger", "arguments": "{}"]]]],
            ["role": "tool", "tool_call_id": "call", "content": "private-tool-data"]]
        let reply = try await client.complete(system: "private-prompt", messages: input, onProgress: {
            if case .retrying(let attempt) = $0 { notices.append(attempt) }
        })
        precondition(reply.text == "private-reply" && sent.count == 3 && sent.allSatisfy { $0 == sent[0] })
        precondition(waits == [1, 2] && notices == [1, 2])
        let logs = HakoLogStore.shared.snapshot().entries.filter { !previousLogs.contains($0.id) && $0.message == "模型请求" && $0.detail.contains("privacy.example") }
        precondition(logs.count == 3 && logs.contains { $0.detail.contains("NSURLErrorDomain -1005") })
        for secret in ["private-path", "private-model", "private-token", "private-question", "private-tool-data", "private-reply", "private-prompt"] {
            precondition(!logs.contains { $0.detail.contains(secret) })
        }
    }

    private static func modelRetriesAreBoundedAndCancellable() async throws {
        let configuration = LanguageModelConfiguration(model: "test", token: "fixture")
        var attempts = 0
        let failing = LanguageModelClient(configuration: configuration, transport: { _ in
            attempts += 1
            throw URLError(.networkConnectionLost)
        }, retryDelay: { _ in })
        do {
            _ = try await failing.complete(system: "", messages: [])
            preconditionFailure("Repeated disconnects must terminate")
        } catch LanguageModelError.connection(let code, let retries) { precondition(code == .networkConnectionLost && retries == 2) }
        precondition(attempts == 3)
        for code in [URLError.Code.notConnectedToInternet, .cancelled, .secureConnectionFailed] {
            attempts = 0
            let permanent = LanguageModelClient(configuration: configuration, transport: { _ in
                attempts += 1
                throw URLError(code)
            }, retryDelay: { _ in preconditionFailure("Do not retry offline, cancellation, or TLS failures") })
            do { _ = try await permanent.complete(system: "", messages: []); preconditionFailure("Must report failure") }
            catch { precondition(attempts == 1) }
        }
        attempts = 0
        let cancelled = LanguageModelClient(configuration: configuration, transport: { _ in
            attempts += 1
            throw URLError(.networkConnectionLost)
        }, retryDelay: { _ in throw CancellationError() })
        do { _ = try await cancelled.complete(system: "", messages: []); preconditionFailure("Cancelled backoff must stop") }
        catch is CancellationError { precondition(attempts == 1) }
        for status in [401, 429, 503] {
            attempts = 0
            let rejected = LanguageModelClient(configuration: configuration, transport: { request in
                attempts += 1
                return mockStream(request, events: [], status: status)
            }, retryDelay: { _ in preconditionFailure("HTTP errors should retain their own handling") })
            do { _ = try await rejected.complete(system: "", messages: []); preconditionFailure("Must report HTTP error") }
            catch LanguageModelError.response(let received) { precondition(received == status && attempts == 1) }
        }
    }

    private static func modelWireFormatsRoundTripToolCallsAndImages() throws {
        for format in LanguageModelFormat.allCases {
            let client = LanguageModelClient(configuration: .init(format: format, baseURL: "https://gateway.example/v1", model: "example", token: "test"))
            let tool = LanguageModelTool(name: "probe", description: "Probe",
                                         properties: ["value": ["type": "string"]], required: ["value"])
            let images = [Data([0xFF, 0xD8, 0xFF]), Data([1, 2, 3]), Data([4, 5, 6])]
            let request = try client.request(system: "system", messages: [client.userMessage("images", images: images)], tools: [tool])
            guard let payload = request.httpBody,
                  let body = try JSONSerialization.jsonObject(with: payload) as? [String: Any],
                  let messages = body[format == .responses ? "input" : "messages"] as? [[String: Any]],
                  let parts = messages.last?["content"] as? [[String: Any]] else {
                preconditionFailure("Missing image in request")
            }
            // A shared screenshot's earlier tool-free reply is historical data.
            // Continuing in the app must send its current environment and real tools.
            let staleReply = "分享阶段仅能识别截图，不能访问账本。"
            var catalog = InvestmentAgentCatalog()
            try catalog.select(["skills": ["add_event", "ledger"]])
            let activeTools = catalog.tools
            let context = try InvestmentAgentConversation.harness(now: .now, sharedAt: nil, catalog: catalog, pending: nil, stale: false).system
            let oldContent: Any = format == .anthropic ? [["type": "text", "text": staleReply]] : staleReply
            let continued = try client.request(system: context,
                messages: [["role": "assistant", "content": oldContent], client.userMessage("继续生成入账草稿")], tools: activeTools)
            let continuedBody = try JSONSerialization.jsonObject(with: continued.httpBody!) as! [String: Any]
            let definitions = continuedBody["tools"] as! [[String: Any]]
            let names = definitions.compactMap { ($0["function"] as? [String: Any])?["name"] as? String ?? $0["name"] as? String }
            precondition(Set(names) == Set(activeTools.map(\.name)), "Sharing history must not remove the app's tools")
            let continuedMessages = continuedBody[format == .responses ? "input" : "messages"] as! [[String: Any]]
            let system: String?
            switch format {
            case .openAI: system = continuedMessages.first?["content"] as? String
            case .responses: system = continuedBody["instructions"] as? String
            case .anthropic: system = continuedBody["system"] as? String
            }
            precondition(system == context && context.contains("主应用") && context.contains("propose_changes"))
            precondition(continuedMessages.contains { $0["role"] as? String == "assistant" }, "Keep the recognized result when continuing a share")
            precondition(body["tool_choice"] == nil, "Tool calling should use the provider's default selection mode")
            precondition(body["stream"] as? Bool == true && request.value(forHTTPHeaderField: "Accept") == "text/event-stream")
            precondition(parts.count == images.count + 1 && parts.first?["text"] as? String == "images")
            let response: [String: Any]
            switch format {
            case .responses:
                precondition(request.url?.path == "/v1/responses" && request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
                let urls = parts.dropFirst().compactMap { $0["image_url"] as? String }
                precondition(urls == images.map { "data:image/jpeg;base64," + $0.base64EncodedString() })
                response = ["output": [["type": "function_call", "id": "fc_1", "call_id": "call", "name": "probe", "arguments": #"{"value":"ping"}"#]]]
            case .openAI:
                precondition(request.url?.path == "/v1/chat/completions" && request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
                let urls = parts.dropFirst().compactMap { ($0["image_url"] as? [String: String])?["url"] }
                precondition(urls == images.map { "data:image/jpeg;base64," + $0.base64EncodedString() })
                response = ["choices": [["message": ["role": "assistant", "content": NSNull(), "annotations": [],
                    "tool_calls": [["id": "call", "type": "function", "function": ["name": "probe", "arguments": #"{"value":"ping"}"#]]]]]]]
            case .anthropic:
                precondition(request.url?.path == "/v1/messages" && request.value(forHTTPHeaderField: "x-api-key") == "test")
                let sources = parts.dropFirst().compactMap { $0["source"] as? [String: String] }
                precondition(sources.allSatisfy { $0["media_type"] == "image/jpeg" })
                precondition(sources.compactMap { $0["data"] } == images.map { $0.base64EncodedString() })
                response = ["content": [["type": "tool_use", "name": "probe", "id": "call", "input": ["value": "ping"]]]]
            }
            let reply = try client.decode(JSONSerialization.data(withJSONObject: response))
            precondition(reply.calls.count == 1 && reply.calls[0].arguments?["value"] as? String == "ping")
            precondition(reply.message["annotations"] == nil)
            let result = client.toolMessages([(reply.calls[0], "ok")])
            if format == .responses { precondition(result[0]["call_id"] as? String == "call") }
            else if format == .openAI { precondition(result[0]["tool_call_id"] as? String == "call") }
            else { precondition((result[0]["content"] as? [[String: String]])?.first?["tool_use_id"] == "call") }
            let imageOnly = client.userMessage("", images: images)["content"] as? [[String: Any]]
            precondition(imageOnly?.count == images.count && imageOnly?.first?["type"] as? String != "text")
            let textOnly = client.userMessage("文字记账")
            if format == .openAI { precondition(textOnly["content"] as? String == "文字记账") }
            else { precondition((textOnly["content"] as? [[String: String]])?.first?["text"] == "文字记账") }
        }
    }

    private static func wire(_ value: [String: Any]) -> String {
        String(decoding: try! JSONSerialization.data(withJSONObject: value), as: UTF8.self)
    }

    private static func openAIStream(_ text: String) -> [String] {
        [wire(["choices": [["index": 0, "delta": ["content": text]]]]),
         wire(["choices": [["index": 0, "delta": [:], "finish_reason": "stop"]]]), "[DONE]"]
    }

    private static func mockStream(_ request: URLRequest, events: [String], status: Int = 200) -> LanguageModelHTTPStream {
        .init(events: AsyncThrowingStream { continuation in
            continuation.yield(.sent)
            continuation.yield(.response(HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"])!))
            for event in events { continuation.yield(.data(Data(("data: " + event + "\n\n").utf8))) }
            continuation.finish()
        })
    }

    private static func streamingFramesAndToolsAreCompleteBeforeUse() throws {
        var decoder = LanguageModelSSEDecoder()
        var accumulator = LanguageModelStreamAccumulator(format: .openAI)
        let chunks: [[String: Any]] = [
            ["choices": [["index": 0, "delta": ["reasoning_content": "核对账本"]]]],
            ["choices": [["index": 0, "delta": ["content": "你好🤖"]]]],
            ["choices": [["index": 0, "delta": ["tool_calls": [["index": 0, "id": "call_1", "function": ["name": "read_", "arguments": "{\"scope\":"]]]]]]],
            ["choices": [["index": 0, "delta": ["tool_calls": [["index": 0, "function": ["name": "ledger", "arguments": "\"accounts\"}"]]]]]]],
            ["choices": [["index": 0, "delta": [:], "finish_reason": "tool_calls"]]]
        ]
        let frames = ": heartbeat\r\n\r\n" + chunks.map { "event: message\r\ndata: " + wire($0) + "\r\n\r\n" }.joined()
        for byte in frames.utf8 {
            for event in try decoder.append(Data([byte])) { try accumulator.append(event) }
        }
        precondition(accumulator.content == .init(text: "你好🤖", thinking: "核对账本"))
        do { _ = try accumulator.response(); preconditionFailure("An unterminated stream cannot execute a tool") }
        catch LanguageModelError.incompleteResponse(let retries) { precondition(retries == 0) }
        try accumulator.append("[DONE]")
        let client = LanguageModelClient(configuration: .init(model: "fixture", token: "fixture"))
        let reply = try client.decode(accumulator.response())
        precondition(reply.calls.count == 1 && reply.calls[0].name == "read_ledger")
        precondition(reply.calls[0].arguments?["scope"] as? String == "accounts")
        precondition(reply.message["reasoning_content"] as? String == "核对账本")

        var anthropic = LanguageModelStreamAccumulator(format: .anthropic)
        let events: [[String: Any]] = [
            ["type": "message_start", "message": ["content": []]],
            ["type": "content_block_start", "index": 0, "content_block": ["type": "thinking", "thinking": ""]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "thinking_delta", "thinking": "先确认账户"]],
            ["type": "content_block_delta", "index": 0, "delta": ["type": "signature_delta", "signature": "fixture-signature"]],
            ["type": "content_block_stop", "index": 0],
            ["type": "content_block_start", "index": 1, "content_block": ["type": "tool_use", "id": "tool_1", "name": "read_ledger", "input": [:]]],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "{\"scope\":"]],
            ["type": "ping"],
            ["type": "content_block_delta", "index": 1, "delta": ["type": "input_json_delta", "partial_json": "\"accounts\"}"]],
            ["type": "content_block_stop", "index": 1],
            ["type": "message_delta", "delta": ["stop_reason": "tool_use"]],
            ["type": "message_stop"]
        ]
        for event in events { try anthropic.append(wire(event)) }
        let claude = LanguageModelClient(configuration: .init(format: .anthropic, model: "fixture", token: "fixture"))
        let result = try claude.decode(anthropic.response())
        precondition(result.calls.first?.arguments?["scope"] as? String == "accounts")
        precondition(anthropic.content.thinking == "先确认账户")
        let blocks = result.message["content"] as! [[String: Any]]
        precondition(blocks[0]["signature"] as? String == "fixture-signature")
        precondition(AssistantHTML.streamingText("<p>你好 &amp; &#128512;</p><stro") == "你好 & 😀")
        precondition(AssistantHTML.streamingText("<script>hidden</script><p>可见</p>") == "可见")
    }

    @MainActor
    private static func streamingProgressArrivesBeforeCompletion() async throws {
        let (events, continuation) = AsyncThrowingStream<LanguageModelHTTPEvent, Error>.makeStream()
        var progress: [LanguageModelRequestProgress] = []
        var updates: [LanguageModelStreamContent] = []
        var released = false
        let client = LanguageModelClient(configuration: .init(model: "fixture", token: "fixture"), transport: { request in
            continuation.yield(.sent)
            continuation.yield(.response(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"])!))
            continuation.yield(.data(Data(("data: " + openAIStream("第一段")[0] + "\n\n").utf8)))
            return .init(events: events)
        })
        let reply = try await client.complete(system: "", messages: [], onProgress: { progress.append($0) }, onContent: { content in
            updates.append(content)
            if content.text == "第一段" && !released {
                released = true
                for event in openAIStream("第二段") { continuation.yield(.data(Data(("data: " + event + "\n\n").utf8))) }
                continuation.finish()
            }
        })
        precondition(released && reply.text == "第一段第二段")
        precondition(progress == [.sending, .waitingForResponse, .receiving, .receivedResponse])
        precondition(updates.first == .init() && updates.last?.text == reply.text)
    }

    private static func streamingPresentationSurvivesToolsAndRetries() {
        var stream = InvestmentAgentStream()
        let replyID = stream.id
        stream.beginResponse(continuing: false)
        precondition(stream.progressTitle(.waitingForResponse) == LanguageModelRequestProgress.waitingForResponse.title)
        stream.receive(.init(text: "先查合约", thinking: "识别截图"))

        // A completed tool round remains visible while the next model request is waiting.
        stream.finishResponse("先查合约")
        stream.beginResponse(continuing: true)
        stream.receive(.init())
        precondition(stream.id == replyID && stream.hasContent)
        precondition(stream.thinking == "识别截图" && stream.text == "先查合约")
        precondition(stream.progressTitle(.waitingForResponse).contains("查询结果已发送"))
        stream.receive(.init(thinking: "核对交易所"))
        precondition(stream.thinking == "识别截图\n\n核对交易所")
        precondition(stream.text == "先查合约")

        // An incomplete attempt is kept and labelled, but its answer body cannot leak into the retry.
        _ = stream.progressTitle(.retrying(1))
        stream.receive(.init())
        precondition(stream.id == replyID && stream.hasContent)
        precondition(stream.thinking.contains("中断的响应：\n核对交易所"))
        precondition(stream.progressTitle(.waitingForResponse).contains("重试请求已发送"))
        stream.receive(.init(text: "请确认账户", thinking: "重新核对账户"))
        precondition(stream.text == "先查合约\n\n请确认账户" && stream.thinking.hasSuffix("重新核对账户"))
        precondition(stream.thinking.components(separatedBy: "识别截图").count == 2)

        // Explicit retry also keeps the same visible reply; a genuinely new turn starts empty.
        stream.interruptResponse()
        stream.beginResponse(continuing: true)
        stream.receive(.init())
        precondition(stream.id == replyID && stream.thinking.contains("重新核对账户"))
        let next = InvestmentAgentStream()
        precondition(next.id != replyID && !next.hasContent)
    }

    private static func savesToolRepliesAndInterruptedReplies() throws {
        var stream = InvestmentAgentStream()
        stream.beginResponse(continuing: false)
        stream.receive(.init(text: "<p>先核对已有登记。</p>"))
        let id = stream.id
        stream.finishResponse("<p>先核对已有登记。</p>")
        stream.beginResponse(continuing: true)
        stream.receive(.init(text: "<p>这条登记可以复用。</p>"))
        let interrupted = stream.message(incomplete: true)!
        precondition(interrupted.id == id && interrupted.text.contains("先核对已有登记") && interrupted.text.contains("尚未完成"))
        stream.interruptResponse()
        stream.receive(.init(text: "<p>继续录入这笔流水。</p>"))
        stream.finishResponse("<p>继续录入这笔流水。</p>")
        let finished = stream.message(incomplete: false, outcome: "请核对草稿。")!
        precondition(finished.id == id && !finished.text.contains("尚未完成"))
        precondition(finished.text.contains("先核对已有登记") && finished.text.contains("继续录入这笔流水"))
        precondition(!finished.text.contains("这条登记可以复用"), "An interrupted attempt must not leak into its replacement")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = InvestmentAgentConversationFile(url: directory.appendingPathComponent("replies.plist"))
        var later = InvestmentAgentStream()
        precondition(later.id != id && !later.hasContent)
        try file.save(.init(messages: [interrupted], history: Data("[]".utf8), modelKey: nil, format: .openAI,
            proposal: nil, canExport: false, commitStarted: false))
        let restoredPartial = try file.load()!
        precondition(restoredPartial.messages[0].text.contains("尚未完成"))
        later.receive(.init(text: "<p>正在处理下一条问题。</p>"))
        try file.save(.init(messages: [finished, .init(text: "继续提问", isUser: true), later.message(incomplete: true)!], history: Data("[]".utf8),
            modelKey: "another-model", format: .anthropic, proposal: nil, canExport: false, commitStarted: false))
        let restored = try file.load()!
        precondition(restored.messages.count == 3 && restored.messages[0].html?.fragment == finished.html?.fragment)
        precondition(restored.messages[2].text.contains("尚未完成"))
    }

    @MainActor
    private static func truncatedStreamsRetryWithoutMixingContent() async throws {
        var attempts = 0
        var updates: [LanguageModelStreamContent] = []
        var presentation = InvestmentAgentStream()
        presentation.beginResponse(continuing: false)
        let client = LanguageModelClient(configuration: .init(model: "fixture", token: "fixture"), transport: { request in
            attempts += 1
            return mockStream(request, events: attempts == 1 ? Array(openAIStream("未完成").prefix(1)) : openAIStream("完整回复"))
        }, retryDelay: { _ in })
        let reply = try await client.complete(system: "", messages: [], onProgress: { _ = presentation.progressTitle($0) }, onContent: { content in
            updates.append(content)
            presentation.receive(content)
            if content == .init(), attempts == 1 {
                precondition(presentation.hasContent && presentation.text == "未完成", "Retry must not remove the visible response")
            }
        })
        precondition(attempts == 2 && reply.text == "完整回复")
        precondition(updates.filter { $0 == .init() }.count == 2 && updates.last?.text == "完整回复")
        precondition(!updates.contains { $0.text == "未完成完整回复" })
        precondition(presentation.text == "完整回复")

        attempts = 0
        let truncated = LanguageModelClient(configuration: .init(model: "fixture", token: "fixture"), transport: { request in
            attempts += 1
            return mockStream(request, events: Array(openAIStream("只返回一部分").prefix(1)))
        }, retryDelay: { _ in })
        do { _ = try await truncated.complete(system: "", messages: []); preconditionFailure("An incomplete response must not be accepted") }
        catch LanguageModelError.incompleteResponse(let retries) { precondition(retries == 2 && attempts == 3) }
        let timeout = LanguageModelError.connection(.timedOut, retries: 2).localizedDescription
        let disconnected = LanguageModelError.connection(.networkConnectionLost, retries: 2).localizedDescription
        let incomplete = LanguageModelError.incompleteResponse(retries: 2).localizedDescription
        precondition(timeout.contains("超时") && disconnected.contains("中途断开") && incomplete.contains("内容未收全"))
    }

    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        func set() { lock.withLock { cancelled = true } }
        var value: Bool { lock.withLock { cancelled } }
    }

    @MainActor
    private static func cancellingAStreamClosesItsTransport() async throws {
        let (ready, started) = AsyncStream<Void>.makeStream()
        let (events, continuation) = AsyncThrowingStream<LanguageModelHTTPEvent, Error>.makeStream()
        let cancelled = CancellationFlag()
        let client = LanguageModelClient(configuration: .init(model: "fixture", token: "fixture"), transport: { request in
            continuation.yield(.sent)
            continuation.yield(.response(HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                headerFields: ["Content-Type": "text/event-stream"])!))
            return .init(events: events, cancel: { cancelled.set(); continuation.finish() })
        }, retryDelay: { _ in preconditionFailure("Cancelled streams must not retry") })
        let request = Task {
            try await client.complete(system: "", messages: [], onProgress: { phase in
                if phase == .waitingForResponse { started.yield(()); started.finish() }
            })
        }
        for await _ in ready { break }
        request.cancel()
        do { _ = try await request.value; preconditionFailure("Cancellation must discard incomplete output") }
        catch is CancellationError { }
        precondition(cancelled.value)
    }
}
