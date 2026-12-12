import Foundation

@main struct WorkshopSidechatTests {
    static func main() throws {
        conclusionDrafts()
        try messageDeliveryRules()
        let parent = UUID().uuidString.lowercased()
        let child = UUID().uuidString.lowercased()
        var receipt = WorkshopReceipt(id: UUID().uuidString.lowercased(), agentId: "computer", applicationId: "project",
            originalThreadId: nil, threadId: nil, title: "Side question", message: "Why this design?", createdAt: .now,
            state: "pending", parentThreadId: parent)
        precondition(receipt.parameters["parentThreadId"] as? String == parent)
        precondition(receipt.parameters["systemPrompt"] == nil, "Sidechat must inherit the parent's instructions")
        receipt.threadId = child
        let restored = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(receipt))
        precondition(restored.parameters["threadId"] == nil && restored.parameters["parentThreadId"] as? String == parent,
            "Retry after receiving the child id must retain the original fork request")
        let next = WorkshopReceipt(id: UUID().uuidString.lowercased(), agentId: "computer", applicationId: "project",
            originalThreadId: child, threadId: child, title: "Side question", message: "Continue", createdAt: .now,
            state: "pending", parentThreadId: parent)
        precondition(next.parameters["threadId"] as? String == child && next.parameters["parentThreadId"] == nil,
            "A subsequent turn must resume the child, never fork the parent again")
        let data = Data("{\"sessions\":[{\"id\":\"\(child)\",\"title\":\"Question\",\"applicationId\":\"p\",\"cwd\":\"/p\",\"preview\":\"Reply\",\"updatedAt\":1,\"lastSentAt\":1,\"state\":\"completed\",\"parentThreadId\":\"\(parent)\"}]}".utf8)
        struct List: Decodable { let sessions: [WorkshopSession] }
        let sessions = try JSONDecoder().decode(List.self, from: data).sessions
        precondition(sessions[0].parentThreadId == parent && sessions[0].id == child)
        print("PASS: sidechat durable request identity, parent inheritance and independent continuation")
    }

    static func messageDeliveryRules() throws {
        var preferences = WorkshopPreferences()
        var parent = WorkshopChoice()
        var child = WorkshopChoice(model: "sidechat-model")
        let computer = "computer", application = "project", parentID = "parent", childID = "child"
        func delivery(_ preferences: WorkshopPreferences) -> WorkshopMessageDelivery {
            preferences.messageDelivery(
                for: preferences.choice(agentID: computer, thread: childID, applicationID: application),
                inheriting: preferences.choice(agentID: computer, thread: parentID, applicationID: application))
        }

        precondition(delivery(preferences) == .queue)
        preferences.messageDelivery = .steer
        let savedChoices: [WorkshopMessageDelivery?] = [nil, .queue, .steer]
        for savedChoice in savedChoices {
            child.messageDelivery = savedChoice
            preferences.recordChoice(child, agentID: computer, thread: childID, applicationID: application)
            let reopened = try JSONDecoder().decode(WorkshopPreferences.self, from: JSONEncoder().encode(preferences))
            precondition(delivery(reopened) == .steer,
                "Both new and reopened sidechats must follow the parent instead of a copied delivery setting")
        }
        parent.messageDelivery = .queue
        preferences.recordChoice(parent, agentID: computer, thread: parentID, applicationID: application)
        precondition(delivery(preferences) == .queue, "The parent's explicit queue setting overrides global Steer")
        parent.messageDelivery = .steer
        preferences.recordChoice(parent, agentID: computer, thread: parentID, applicationID: application)
        preferences.messageDelivery = .queue
        precondition(delivery(preferences) == .steer, "Parent changes must take effect without recreating the sidechat")
        parent.messageDelivery = nil
        preferences.recordChoice(parent, agentID: computer, thread: parentID, applicationID: application)
        precondition(delivery(preferences) == .queue, "Returning the parent to global must update the sidechat too")
        preferences.messageDelivery = .steer
        precondition(delivery(preferences) == .steer)
        let sidechat = preferences.choice(agentID: computer, thread: childID, applicationID: application)
        precondition(sidechat == child && sidechat.model == "sidechat-model",
            "Resolving delivery must preserve the sidechat's independent generation settings")
        var unrelated = WorkshopChoice(); unrelated.messageDelivery = .queue
        preferences.recordChoice(unrelated, agentID: "other-computer", thread: parentID, applicationID: application)
        precondition(delivery(preferences) == .steer, "Another computer must not change this sidechat's parent policy")
        print("PASS: new/reopened sidechats follow live parent and global delivery rules while keeping independent settings")
    }

    static func conclusionDrafts() {
        let instruction = "请补齐重新部署入口。\n\n默认不拉取新镜像，执行前确认影响范围。"
        let reply = "这里是设计分析和解释。\n\n可发回主会话：\n\n> 请补齐重新部署入口。\n>\n> 默认不拉取新镜像，执行前确认影响范围。\n\n这段是额外说明。"
        precondition(WorkshopSidechatConclusion.draft(from: reply) == instruction)
        precondition(WorkshopSidechatConclusion.draft(from: "分析\r\n\r\n### **可发回主会话：**\r\n\r\n> 只发送指令") == "只发送指令")
        precondition(WorkshopSidechatConclusion.draft(from: "解释\n\n**给主会话的指令**\n\n第一项\n- 第二项") == "第一项\n- 第二项")
        precondition(WorkshopSidechatConclusion.draft(from: "可发送到主会话:\n\n> 第一段\n\n> 第二段") == "第一段\n\n第二段")
        precondition(WorkshopSidechatConclusion.draft(from: "发回主会话：\n> > 保留内层引用\n> `命令` 和 **强调**") == "> 保留内层引用\n`命令` 和 **强调**")
        for unchanged in ["普通回复\n\n> 这是一条普通引用", "这里提到可发回主会话：但不是独立标题", "可发回主会话：\n\n", "可发回主会话：\n> ", "可发回主会话：\n第一项\n发送到主会话：\n第二项", "```text\n可发回主会话：\n> 示例\n```", "~~~~\n可发回主会话：\n> 示例\n~~~~"] {
            precondition(WorkshopSidechatConclusion.draft(from: unchanged) == unchanged)
        }
        precondition(WorkshopSidechatConclusion.draft(from: "```\n可发回主会话：\n```\n\n可发回主会话：\n> 真正指令") == "真正指令")
        print("PASS: sidechat handoff extracts explicit instructions, preserves formatting and ignores ambiguous text/code")
    }
}
