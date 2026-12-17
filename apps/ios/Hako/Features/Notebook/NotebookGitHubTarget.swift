extension GitHubTarget {
    static let notebook = GitHubTarget(key: "notebook", title: "AI 笔记本")
}

extension GitHubSelection {
    static let notebook = GitHubSelection(
        target: .notebook,
        emptyMessage: "可先在本机记录，或到主应用的 GitHub 配置中添加私有仓库。",
        notice: "仅同步到私有仓库。对话和修改历史保存在本机。"
    ) { $0.filter(\.isPrivate) }
}
