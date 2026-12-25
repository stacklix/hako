import Foundation

/// Models decide which tools to call. The feature owns permissions, streaming,
/// checkpoints, and the point at which a proposal ends a turn.
enum AssistantHarness {
    typealias Row = [String: Any]
    static func json(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys, .withoutEscapingSlashes])
        return String(decoding: data, as: UTF8.self)
    }

    @MainActor static func drive<Output>(limit: Int, ready: () -> Bool = { true },
        request: (Int) async throws -> LanguageModelReply,
        consume: (LanguageModelReply) async throws -> Output?) async throws -> Output? {
        for round in 0..<limit {
            try Task.checkCancellation()
            guard ready() else { return nil }
            let reply = try await request(round)
            try Task.checkCancellation()
            var ids = Set<String>()
            guard reply.calls.allSatisfy({ !$0.id.isEmpty && ids.insert($0.id).inserted }) else {
                throw LanguageModelError.unreadable
            }
            if let outcome = try await consume(reply) { return outcome }
        }
        return nil
    }

    /// Commit complete protocol batches only, including all results for parallel calls.
    @MainActor static func run(client: LanguageModelClient, exchange initial: [Row], limit: Int,
        request: (Int, [Row]) async throws -> LanguageModelReply,
        receive: (LanguageModelReply) throws -> [Row],
        execute: (LanguageModelCall) async throws -> String,
        checkpoint: ([Row]) throws -> Bool) async throws {
        var exchange = initial
        let done: Bool? = try await drive(limit: limit, request: { round in
            try await request(round, exchange)
        }, consume: { reply in
            exchange.append(contentsOf: try receive(reply))
            var outputs: [(LanguageModelCall, String)] = []
            for call in reply.calls {
                try Task.checkCancellation()
                outputs.append((call, try await execute(call)))
            }
            try Task.checkCancellation()
            if !outputs.isEmpty { exchange.append(contentsOf: client.toolMessages(outputs)) }
            let stop = try checkpoint(exchange)
            return stop || reply.calls.isEmpty ? true : nil
        })
        if done == nil { throw LanguageModelError.invalid("本轮工具查询次数已达上限，请缩小查询范围后重试。") }
    }
}
