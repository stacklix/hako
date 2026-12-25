import Foundation

@main struct WorkshopSidechatTests {
    static func main() throws {
        try messageDeliveryRules()
        try fullReplyDelivery()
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

    static func fullReplyDelivery() throws {
        let reply = """
        分类方案与说明。

        | 分类 | 图标 |
        | --- | --- |
        | 旅行度假 | 🏖️ |

        可发回主会话：
        > 按以上方案实现，保留已有数据。

        附加说明与 `代码` 均保留。
        """
        let receipt = WorkshopReceipt(id: "request", agentId: "computer", applicationId: "project",
            originalThreadId: "main-thread", threadId: "main-thread", title: "Main", message: reply,
            createdAt: .now, state: "pending")
        let restored = try JSONDecoder().decode(WorkshopReceipt.self, from: JSONEncoder().encode(receipt))
        precondition(restored.parameters["threadId"] as? String == "main-thread")
        precondition(restored.parameters["parentThreadId"] == nil)
        precondition(restored.parameters["message"] as? String == reply && restored.entry.text == reply)
        let queued = WorkshopQueuedSend(id: "queued", operationId: "main-operation", message: reply, imageIds: [],
                                       automaticSteer: WorkshopQueuedSteer(requestId: "steer"))
        let restoredQueue = try JSONDecoder().decode(WorkshopQueuedSend.self, from: JSONEncoder().encode(queued))
        precondition(restoredQueue.parameters["operationId"] as? String == "main-operation")
        precondition(restoredQueue.parameters["message"] as? String == reply && restoredQueue.entry.text == reply)
        precondition(restoredQueue.id == queued.id && restoredQueue.automaticSteer?.requestId == "steer")
        print("PASS: full sidechat replies retain tables, quotes and explanations in durable main-thread and queued requests")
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
}
