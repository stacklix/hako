extension GitHubTarget {
    static let crypto = GitHubTarget(key: "crypto", title: "加密资产")
}

extension GitHubSelection {
    static let crypto = GitHubSelection(
        target: .crypto,
        emptyMessage: "请先在主应用的 GitHub 配置中添加私有仓库。",
        notice: "仅可使用私有仓库。同步前会核实 GitHub 上的实际可见性。"
    ) { repositories in
        repositories.filter(\.isPrivate)
    }
}
