import Foundation

/// Only built-in entries can be selected. Data, tool results and model output never define a skill.
struct AssistantSkill {
    let name: String
    let purpose: String
    let instructions: String
    let tools: [String]
    let requires: [String]

    init(_ name: String, _ purpose: String, _ instructions: String, tools: [String] = [], requires: [String] = []) {
        self.name = name
        self.purpose = purpose
        self.instructions = instructions
        self.tools = tools
        self.requires = requires
    }
}

struct AssistantSkills {
    let entries: [AssistantSkill]
    init(_ entries: [AssistantSkill]) { self.entries = entries }

    var names: [String] { entries.map(\.name) }
    var directory: String { entries.map { "\($0.name) · \($0.purpose)" }.joined(separator: "\n") }
    var instructions: String {
        "常用工具可直接调用。按任务用 load_skills 一次选齐所需技能，本轮累加，先加载再调用新增工具。技能不改变权限。\n" + directory
    }

    struct InvalidSelection: LocalizedError {
        var errorDescription: String? { "请用 skills 指定当前助手允许的技能名称。" }
    }

    /// Validate the complete selection, including transitive dependencies, before exposing any new tools.
    func adding(_ arguments: [String: Any], to loaded: Set<String>, allowed: Set<String>? = nil) throws -> Set<String> {
        guard arguments.count == 1, var pending = arguments["skills"] as? [String],
              !pending.isEmpty, pending.count <= entries.count else { throw InvalidSelection() }
        var result = loaded
        while let name = pending.popLast() {
            guard let entry = entries.first(where: { $0.name == name }) else { throw InvalidSelection() }
            if !result.insert(name).inserted { continue }
            guard allowed?.contains(name) != false else { throw InvalidSelection() }
            pending += entry.requires
        }
        return result
    }

    func guide(_ loaded: Set<String>) -> String {
        entries.filter { loaded.contains($0.name) && !$0.instructions.isEmpty }
            .map { "[\($0.name)]\n\($0.instructions)" }.joined(separator: "\n")
    }
}
