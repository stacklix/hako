import Foundation
import Combine
import CryptoKit

@MainActor final class WorkshopPromptLibrary: ObservableObject {
    let agent: WorkshopAgent
    let application: WorkshopApplication
    private let file: URL
    @Published private(set) var prompts: [WorkshopQuickPrompt] = []
    @Published private(set) var loadError: String?

    init(store: WorkshopStore, agent: WorkshopAgent, application: WorkshopApplication) {
        self.agent = agent; self.application = application
        let key = SHA256.hash(data: Data((store.networkNamespace + "\n" + agent.id + "\n" + application.id).utf8))
            .map { String(format: "%02x", $0) }.joined()
        // Keep the existing prompt file and backup scope; script task files are no longer read.
        file = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("WorkshopCommands", isDirectory: true).appendingPathComponent(key + ".prompts.json")
        // Import the current device's previous prompt file without deleting or overwriting it.
        if !FileManager.default.fileExists(atPath: file.path) {
            let previousKey = SHA256.hash(data: Data((store.authentication.serverURL + "\n" + agent.id + "\n" + application.id).utf8))
                .map { String(format: "%02x", $0) }.joined()
            let previous = file.deletingLastPathComponent().appendingPathComponent(previousKey + ".prompts.json")
            if FileManager.default.fileExists(atPath: previous.path) {
                do { try FileManager.default.copyItem(at: previous, to: file) }
                catch { loadError = "旧快捷提示词仍保留，暂未导入。" }
            }
        }
        let migrationIssue = loadError
        reload()
        if loadError == nil { loadError = migrationIssue }
    }

    func reload() {
        do {
            prompts = FileManager.default.fileExists(atPath: file.path)
                ? try JSONDecoder().decode([WorkshopQuickPrompt].self, from: Data(contentsOf: file)) : []
            loadError = nil
        } catch { loadError = "手机保存的快捷提示词暂时无法读取。" }
    }

    func save(_ prompt: WorkshopQuickPrompt) throws {
        guard prompt.valid else { throw HakoError(message: "请填写名称和提示词内容，内容最多 4,000 个字符。") }
        var values = prompts
        if let index = values.firstIndex(where: { $0.id == prompt.id }) { values[index] = prompt }
        else { values.append(prompt) }
        try write(values)
    }

    func delete(_ id: UUID) throws { try write(prompts.filter { $0.id != id }) }

    private func write(_ values: [WorkshopQuickPrompt]) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(values).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        prompts = values; loadError = nil
    }
}
