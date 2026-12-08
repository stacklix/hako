import Foundation
import JavaScriptCore

enum MihomoGroupEngine {
    private static func run(_ input: MihomoJSON) throws -> MihomoJSON {
        guard let path = Bundle.main.url(forResource: "mihomo-config-engine", withExtension: "js"),
              let source = try? String(contentsOf: path, encoding: .utf8), let context = JSContext() else {
            throw MihomoFailure(message: "配置解析资源不可用，请重新安装应用。")
        }
        // No browser, network bridge, or application objects are exposed to this context.
        context.evaluateScript(source)
        guard context.exception == nil,
              let function = context.objectForKeyedSubscript("HakoMihomoConfig")?.objectForKeyedSubscript("dispatch"),
              let value = function.call(withArguments: [String(decoding: try JSONEncoder().encode(input), as: UTF8.self)])?.toString(),
              context.exception == nil,
              let result = try? JSONDecoder().decode(MihomoJSON.self, from: Data(value.utf8)), result["ok"].flag else {
            // Parser errors can contain a YAML line with credentials. Never expose them.
            throw MihomoFailure(message: "无法解析配置，或配置包含无效 / 重复字段。原配置未改动。")
        }
        return result
    }
    static func document(_ yaml: String, revision: String? = nil) throws -> MihomoGroupDocument {
        let result = try run(.fields(["command": "parse", "source": yaml]))
        guard case .object = result["data"], revision == nil || result["revision"].text == revision else {
            throw MihomoFailure(message: "配置版本校验不匹配，请刷新；未提交修改。")
        }
        return MihomoGroupDocument(data: result["data"])
    }
    static func patch(_ draft: MihomoGroupDraft) throws -> MihomoJSON {
        let result = try run(.object(["command": .string("patch"), "source": .string(draft.source), "data": draft.document.data]))
        guard result["patch"]["baseRevision"].text == draft.revision,
              result["patch"]["operations"].array != nil else { throw MihomoFailure(message: "草稿版本无效，请重新读取配置。") }
        return result["patch"]
    }
    static func revision(_ source: String) throws -> String {
        try run(.fields(["command": "parse", "source": source]))["revision"].text
    }
    static func listenerFile(_ source: String, listeners: [MihomoJSON]) throws -> String {
        try run(.object(["command": .string("section"), "source": .string(source), "key": .string("listeners"), "value": .array(listeners)]))["source"].text
    }

    static func yaml(_ data: MihomoJSON) throws -> String {
        try run(.object(["command": .string("format"), "data": data]))["source"].text
    }
}
