extension GitHubTarget {
    static let sports = GitHubTarget(key: "sports", title: "运动记录")
}

extension GitHubSelection {
    static let sports = GitHubSelection(target: .sports) { repositories in
        repositories
    }
}
