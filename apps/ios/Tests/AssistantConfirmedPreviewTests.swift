import Foundation

@main struct AssistantConfirmedPreviewTests {
    static func main() throws {
        let fields = "<p><small>流水类型</small><br>买入</p><p><small>数量</small><br>1000</p>"
        let html = AssistantHTML("<section><h2>已记账</h2><p>2 笔交易</p><p><small>确认时间：2026-12-01</small></p>"
            + "<h3>新增 · 买入 &lt;HKO&gt;</h3>" + fields
            + "<h3>新增 · 卖出 TRX</h3><p><small>流水类型</small><br>卖出</p><p><small>数量</small><br>20</p></section>")!
        let preview = AssistantConfirmedPreview(html)!
        precondition(preview.items.count == 2 && preview.items.map(\.id) == [0, 1])
        precondition(preview.items.map(\.type.title) == ["买入", "卖出"])
        precondition(preview.items[0].title == "新增 · 买入 <HKO>")
        precondition(preview.header.fragment.contains("2 笔交易") && !preview.header.fragment.contains("<h3>"))
        precondition(preview.items[0].body.fragment == fields)
        precondition(!preview.items[1].body.fragment.contains("1000") && preview.items[1].body.fragment.contains("20"))
        let restored = try JSONDecoder().decode(AssistantHTML.self, from: JSONEncoder().encode(html))
        precondition(AssistantConfirmedPreview(restored)!.items.map(\.type.title) == ["买入", "卖出"])
        let many = AssistantHTML("<section><h2>已记账</h2>" + (0..<12).map {
            "<h3>第 \($0) 笔</h3><p><small>流水类型</small><br>买入</p>"
        }.joined() + "</section>")!
        precondition(AssistantConfirmedPreview(many)!.items.allSatisfy { $0.type.title == "买入" && $0.type.tone == .buy })
        precondition(AssistantConfirmedPreview(many)!.items.count == 12, "No eight-item pagination may hide transactions")
        let edited = AssistantHTML("<section><h2>已记账</h2><h3>修改交易</h3>"
            + "<p><small>流水类型</small><br>原值：买入<br>改为：卖出</p></section>")!
        precondition(AssistantConfirmedPreview(edited)!.items[0].type.title == "卖出" && AssistantConfirmedPreview(edited)!.items[0].type.tone == .sell)
        precondition(AssistantConfirmedPreview(AssistantHTML("<section><h2>说明</h2></section>")!) == nil)
        for title in ["转入", "提取", "现金分红", "余额调整", "首次录入", "开多", "开空", "平多", "平空", "质押奖励"] {
            let document = AssistantHTML("<section><h2>已记账</h2><h3>新增 · \(title)</h3><p><small>流水类型</small><br>\(title)</p></section>")!
            let type = AssistantConfirmedPreview(document)!.items[0].type
            precondition(type.title == title && type.tone == .neutral && type.symbol == nil)
        }
        let operation = AssistantHTML("<section><h2>已记账</h2><h3>新增 · 登记标的</h3><p><small>名称</small><br>示例</p></section>")!
        precondition(AssistantConfirmedPreview(operation)!.items[0].type.title == "登记标的")
        let maintenance = AssistantHTML("<section><h2>已记账</h2><h3>修改 · 重算快照</h3><p><small>计算至</small><br>2026-12-01</p>"
            + "<p><strong>同时记入 · 买入</strong></p><p><small>流水类型</small><br>买入</p></section>")!
        precondition(AssistantConfirmedPreview(maintenance)!.items[0].type == AssistantPreviewType("重算快照"),
                     "An associated trade must not become the primary operation type")
        precondition(AssistantPreviewType("买入").tone == .buy && AssistantPreviewType("卖出").tone == .sell)
        print("Confirmed preview: isolated tabs, both direction markers, 12 entries, edits and saved round-trip passed")
    }
}
