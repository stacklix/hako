import Foundation

@main struct WorkshopMessageTests {
    static func main() {
        let selectionText = "中文 👨‍👩‍👧‍👦 e\u{301}\r\n`code` العربية"
        for part in ["中文", "👨‍👩‍👧‍👦", "e\u{301}", "\r\n`code`", "العربية", selectionText] {
            precondition(WorkshopSelectionCopy.text(selectionText, range: (selectionText as NSString).range(of: part)) == part,
                "Native UTF-16 selection must preserve Chinese, emoji, combining marks, newlines and RTL text")
        }
        for range in [NSRange(location: NSNotFound, length: 1), NSRange(location: -1, length: 1),
                      NSRange(location: 0, length: 0), NSRange(location: 999, length: 1),
                      NSRange(location: 0, length: Int.max), NSRange(location: 3, length: 1), NSRange(location: 4, length: 1)] {
            precondition(WorkshopSelectionCopy.text(selectionText, range: range) == nil, "Invalid/stale selections must never write unrelated or broken text")
        }
        precondition(WorkshopSelectionCopy.text("😀", range: NSRange(location: 0, length: 2)) == "😀")
        precondition(WorkshopSelectionCopy.text("A😀B", range: NSRange(location: 0, length: 2)) == nil,
            "A valid start does not make an end inside a surrogate pair valid")
        precondition(WorkshopSelectionCopy.text("A😀B", range: NSRange(location: 2, length: 2)) == nil,
            "A valid end does not make a start inside a surrogate pair valid")
        precondition(WorkshopSelectionCopy.text("A�B", range: NSRange(location: 1, length: 1)) == "�",
            "An actual replacement character in the source is valid; only decoding repairs are rejected")
        let table = """
            | 依赖方向 | 实际引用 |
            |---|---|
            | 青龙 → 投资记账 | `InvestmentAgentHTML`、`InvestmentAgentReplyView`，用于助手回复解析与展示 |
            | 青龙 → 代码工坊 | `WorkshopScrollFollowing`，用于对话滚动跟随 |
            | 青龙 → 容器管理 | `ArcaneCodeEditor`，用于文件编辑 |
            """
        let expectedTable = WorkshopMarkdownTable(headers: ["依赖方向", "实际引用"], alignments: [.leading, .leading], rows: [
            ["青龙 → 投资记账", "`InvestmentAgentHTML`、`InvestmentAgentReplyView`，用于助手回复解析与展示"],
            ["青龙 → 代码工坊", "`WorkshopScrollFollowing`，用于对话滚动跟随"],
            ["青龙 → 容器管理", "`ArcaneCodeEditor`，用于文件编辑"]])
        precondition(WorkshopMessage.parts(table) == [.table(expectedTable)], "The reported Markdown table must render as a table instead of raw pipes")
        precondition(WorkshopMessage.parts("前文\n\n" + table + "\n\n后文") == [.text("前文\n\n"), .table(expectedTable), .text("\n后文")])
        precondition(WorkshopMessage.parts(table.replacingOccurrences(of: "\n", with: "\r\n")) == [.table(expectedTable)])
        precondition(WorkshopMessage.parts("```markdown\n" + table + "\n```") == [.code(table, language: "markdown")],
            "Literal table examples in code fences must remain code")
        precondition(WorkshopMessage.parts("A | B | C\n:--- | :---: | ---:\nleft | center\nx | y | z | ignored") == [.table(
            WorkshopMarkdownTable(headers: ["A", "B", "C"], alignments: [.leading, .center, .trailing], rows: [["left", "center", ""], ["x", "y", "z"]]))])
        precondition(WorkshopMessage.parts(#"| A | B |"# + "\n|---|---|\n" + #"| a\|b | `x\|y` |"#) == [.table(
            WorkshopMarkdownTable(headers: ["A", "B"], alignments: [.leading, .leading], rows: [["a|b", "`x|y`"]]))])
        for incomplete in ["| A | B |", "| A | B |\n|--|---|", "| A | B |\n|---|"] {
            precondition(WorkshopMessage.parts(incomplete) == [.text(incomplete)], "Incomplete streamed table syntax must not drop text")
        }
        let diff = "C:\\Code\\项目.swift\r\n--- a/file\r\n+++ b/file\r\n@@ -1,2 +1,2 @@\r\n 保留中文 😀\r\n-old\r\n+new\r\n--- deleted content\r\n+++ added content\r\n"
        let colored = WorkshopDiff.lines(diff)
        precondition(colored.map(\.text).joined() == diff, "Diff highlighting must preserve whitespace, Unicode, CRLF and trailing newlines")
        precondition(colored.map(\.kind) == [.context, .metadata, .metadata, .hunk, .context, .removal, .addition, .removal, .addition, .context],
            "File headers must remain distinct from added/deleted content inside a hunk")
        let multipleFiles = WorkshopDiff.lines("@@ -1 +1 @@\n-old\n+new\n\n/another.swift\n--- a/another\n+++ b/another\n@@ -1 +1 @@\n+x")
        precondition(multipleFiles[5].kind == .metadata && multipleFiles[6].kind == .metadata && multipleFiles[8].kind == .addition)
        let pictureURL = URL(string: "https://example.com/cat.png")!
        precondition(WorkshopMessage.parts("![小猫](https://example.com/cat.png)") == [.image("小猫", pictureURL)])
        precondition(WorkshopMessage.parts("看图\n![小猫](https://example.com/cat.png)\n结束") == [.text("看图\n"), .image("小猫", pictureURL), .text("\n结束")])
        for text in ["`![小猫](https://example.com/cat.png)`", "```text\n![小猫](https://example.com/cat.png)\n```", "\\![小猫](https://example.com/cat.png)", "![未完成](https://example.com", "![脚本](javascript:alert(1))", "![凭据](https://user:pass@example.com/cat.png)"] {
            precondition(!WorkshopMessage.parts(text).contains { if case .image = $0 { return true }; return false })
        }
        for address in ["work/preview.png", "/C:/Projects/Sample/work/preview.png", "file:///C:/Projects/Sample/preview.png", "work/hello%20world.jpg"] {
            precondition(WorkshopMessage.parts("![原型](\(address))") == [.image("原型", URL(string: address)!)],
                "Local Markdown images must reach the project-scoped preview rather than become prose")
        }
        let nestedImage = "https://example.com/cat_(1).png"
        precondition(WorkshopMessage.parts("![](\(nestedImage))") == [.image("", URL(string: nestedImage)!)])
        let linkedPicture = "[![小猫](https://example.com/cat.png)](https://example.com/cat.png)"
        precondition(WorkshopMessage.parts(linkedPicture) == [.image("小猫", pictureURL)],
            "A linked image must consume its outer brackets and destination instead of displaying them as text")
        precondition(WorkshopMessage.parts("看图\n" + linkedPicture + "\n结束") == [
            .text("看图\n"), .image("小猫", pictureURL), .text("\n结束")])
        precondition(WorkshopMessage.parts(linkedPicture + "\n" + linkedPicture) == [
            .image("小猫", pictureURL), .image("小猫", pictureURL)])
        precondition(WorkshopMessage.parts("[![](\(nestedImage))](https://example.com/gallery_(1)) 后文") == [
            .image("", URL(string: nestedImage)!), .text(" 后文")],
            "Both image and enclosing link destinations can contain balanced parentheses")
        let adjacentLink = " [查看说明](https://example.com/help)"
        precondition(WorkshopMessage.parts(linkedPicture + adjacentLink) == [.image("小猫", pictureURL), .text(adjacentLink)],
            "Only the image's own wrapper may be consumed; adjacent links must remain intact")
        precondition(WorkshopMessage.parts("`" + linkedPicture + "`") == [.text("`" + linkedPicture + "`")])
        precondition(WorkshopMessage.parts("```markdown\n" + linkedPicture + "\n```") == [.code(linkedPicture, language: "markdown")])
        precondition(WorkshopMessage.parts("\\" + linkedPicture) == [
            .text("\\["), .image("小猫", pictureURL), .text("](https://example.com/cat.png)")],
            "An escaped opening bracket must not become a linked image")
        for suffix in ["", "]", "](", "](https://example.com", "](not a link)", "](file:///private/cat.png)"] {
            var expected: [WorkshopMessagePart] = [.text("["), .image("小猫", pictureURL)]
            if !suffix.isEmpty { expected.append(.text(suffix)) }
            precondition(WorkshopMessage.parts("[![小猫](https://example.com/cat.png)" + suffix) == expected,
                "Incomplete or unsupported wrappers must not discard surrounding text")
        }
        let command = "builder tasks status 0123456789abcdef0123456789abcdef --details"
        let windows = #"Get-Item "C:\Projects\Sample""#
        let cases: [(String, [WorkshopMessagePart])] = [
            ("查询： `\(command)`", [.text("查询： `\(command)`")]),
            ("`\(windows)`", [.text("`\(windows)`")]),
            ("前文 `first` 和 `second`。", [.text("前文 `first` 和 `second`。")]),
            ("`` echo `tick` ``", [.text("`` echo `tick` ``")]),
            ("`one\ntwo`", [.text("`one\ntwo`")]),
            ("`  `", [.text("`  `")]),
            (#"转义 \`原文\`"#, [.text(#"转义 \`原文\`"#)]),
            ("普通文本与 `未闭合", [.text("普通文本与 `未闭合")]),
            ("```powershell\n\(windows) `\n  -Force\n```", [.code(windows + " `\n  -Force", language: "powershell")]),
            ("```sh\r\necho first\r\necho second\r\n```", [.code("echo first\necho second", language: "sh")]),
            ("````text\n```\ninside\n```\n````", [.code("```\ninside\n```", language: "text")]),
            ("~~~swift\nlet value = 1\n~~~~", [.code("let value = 1", language: "swift")]),
            ("```sh\necho streaming", [.code("echo streaming", language: "sh")]),
            ("```\n  keep spaces  \n\n```\nafter", [.code("  keep spaces  \n", language: nil), .text("after")]),
            ("\n\n", [])
        ]
        for (index, example) in cases.enumerated() {
            precondition(WorkshopMessage.parts(example.0) == example.1, "Message rendering case \(index) failed")
        }
        let summary = """
            已完成替换和推送：

            - Agent 已更新至 `1.0.11`，认证连接、指标采样正常。
            - 全部代码已推送到 `origin/master`，提交 `1a26249`，工作区干净。
            """
        precondition(WorkshopMessage.parts(summary) == [.text(summary)],
            "Inline versions, branches and commits must stay inside their sentences without code cards")
        precondition(WorkshopMessage.parts("版本 `1.0.11`\n```sh\necho ready\n```\n分支 `origin/master`") == [
            .text("版本 `1.0.11`\n"), .code("echo ready", language: "sh"), .text("分支 `origin/master`")
        ], "Only fenced code should interrupt the surrounding paragraphs")
        let reference = "\u{E200}visualize\u{E202}" + #"{"path":"C:/Projects/Sample/preview.html","mode":"wide"}"# + "\u{E201}"
        precondition(WorkshopMessage.parts("左滑归档。\n\n" + reference) == [.text("左滑归档。\n\n")],
            "Host references must not appear as missing-glyph boxes and JSON in native replies")
        precondition(WorkshopMessage.parts(reference + "\n" + reference).isEmpty)
        precondition(WorkshopMessage.parts("前文" + reference + "后文") == [.text("前文后文")])
        for length in 1...reference.count {
            precondition(WorkshopMessage.parts("正文\n" + reference.prefix(length)) == [.text("正文\n")],
                "Streaming host references must stay hidden, including a partial opening marker")
        }
        precondition(WorkshopMessage.parts("`" + reference + "`") == [.text("`" + reference + "`")],
            "Literal inline code examples must remain inside their paragraph and unchanged")
        precondition(WorkshopMessage.parts("```text\n" + reference + "\n```") == [.code(reference, language: "text")])
        precondition(WorkshopMessage.parts("普通 visualize 文本") == [.text("普通 visualize 文本")])
        checkBlockMarkdown()
        print("PASS: inline Markdown paragraphs, versions, branches, commits, fenced snippets and streaming content")
    }

    private static func checkBlockMarkdown() {
        func item(_ text: String, checked: Bool? = nil) -> WorkshopProse.Item {
            .init(checked: checked, blocks: [.paragraph(text)])
        }
        let reported = "### 1. 在 ECS 上启动私有仓库\n\n可以通过终端执行，使用 `deploy` 用户。"
        precondition(WorkshopProse.blocks(reported) == [
            .heading(3, "1. 在 ECS 上启动私有仓库"), .paragraph("可以通过终端执行，使用 `deploy` 用户。")
        ], "The reported heading must render as a heading without showing its Markdown marker")
        for level in 1...6 {
            precondition(WorkshopProse.blocks(String(repeating: "#", count: level) + " **标题** `code` ###") == [.heading(level, "**标题** `code`")])
        }
        precondition(WorkshopProse.blocks("#\n##\t标题\r\n\r\nSetext 标题\r\n===\r\n\r\n副标题\r\n---") == [
            .heading(1, ""), .heading(2, "标题"), .heading(1, "Setext 标题"), .heading(2, "副标题")])
        for literal in ["#不是标题", "####### 标题", "\\### 转义标题", "标题结尾#", "1.0.11", "3.14159", "C:/Projects/Sample"] {
            precondition(WorkshopProse.blocks(literal) == [.paragraph(literal)], "Plain text must not be misclassified as a block: \(literal)")
        }
        precondition(WorkshopProse.blocks("### 保留结尾##") == [.heading(3, "保留结尾##")])
        precondition(WorkshopProse.blocks("段落\n2. 仍是段落") == [.paragraph("段落\n2. 仍是段落")])
        precondition(WorkshopProse.blocks("- 第一项\n  续行\n  - 子项\n\n- 第二项\n\n后文") == [
            .list(ordered: false, start: 1, items: [
                .init(checked: nil, blocks: [.paragraph("第一项\n续行"), .list(ordered: false, start: 1, items: [item("子项")])]),
                item("第二项")]), .paragraph("后文")])
        precondition(WorkshopProse.blocks("3. 第三步\n4. 第四步\n\n- [x] **完成**\n- [ ] 待处理\n- [X] 完成") == [
            .list(ordered: true, start: 3, items: [item("第三步"), item("第四步")]),
            .list(ordered: false, start: 1, items: [item("**完成**", checked: true), item("待处理", checked: false), item("完成", checked: true)])])
        precondition(WorkshopProse.blocks("> ### 引用标题\n> 正文\n>\n> - 引用列表\n\n后文\n\n---\n\n* * *\n\n___") == [
            .quote([.heading(3, "引用标题"), .paragraph("正文"), .list(ordered: false, start: 1, items: [item("引用列表")])]),
            .paragraph("后文"), .rule, .rule, .rule])
        precondition(WorkshopProse.blocks("- 步骤\n    ```sh\n    # literal\n    - literal\n    ```") == [
            .list(ordered: false, start: 1, items: [.init(checked: nil, blocks: [
                .paragraph("步骤"), .code("# literal\n- literal", language: "sh")])])])
        precondition(WorkshopProse.blocks("> ~~~text\n> ### literal\n> ~~~") == [.quote([.code("### literal", language: "text")])])
        precondition(WorkshopProse.blocks("```text\n### literal\n- literal\n```\n\n### streaming") == [
            .code("### literal\n- literal", language: "text"), .heading(3, "streaming")])
        precondition(WorkshopProse.blocks("### stream").first == .heading(3, "stream"))
        precondition(WorkshopProse.blocks("- [ ] stream").first == .list(ordered: false, start: 1, items: [item("stream", checked: false)]))
        precondition(WorkshopProse.blocks(String(repeating: "> ", count: 40) + "bounded").count == 1, "Nested blocks must have a bounded recursion depth")
        precondition(WorkshopProse.blocks("").isEmpty)
        let mixed = WorkshopMessage.parts(reported + "\n\n```bash\necho ready\n```\n\n### 2. 下一步")
        precondition(mixed.count == 3 && mixed[1] == .code("echo ready", language: "bash"), "Block rendering must preserve fenced snippets and their copy content")
        if case .text(let text) = mixed[0] { precondition(WorkshopProse.blocks(text).first == .heading(3, "1. 在 ECS 上启动私有仓库")) }
        else { preconditionFailure("Expected the original prose/code message boundary") }
        print("PASS: native Markdown headings, nested/ordered/task lists, quotes, rules, literal fences and streaming boundaries")
    }
}
