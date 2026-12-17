extension GitHubTarget {
    static let usage = GitHubTarget(key: "usage", title: "使用时间")
}

extension GitHubSelection {
    static let usage = GitHubSelection(target: .usage) { repositories in
        repositories
    }
}
