import Foundation

extension GitHubSelection {
    @MainActor func save(_ id: String?, for options: GitHubCatalog.Options,
                         defaults: UserDefaults = .standard) throws {
        guard target == options.target else {
            throw HakoError(message: "应用与仓库设置不匹配，请重新打开设置。")
        }
        if let id, !selectableRepositories(options.repositories).contains(where: { $0.id == id }) {
            throw HakoError(message: "\(target.title) 无法使用所选仓库，请重新选择。")
        }
        try GitHubCatalog.saveSelection(id, for: options, defaults: defaults)
    }
}
