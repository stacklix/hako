// Stand in for SwiftUI module composition in the Foundation-only catalog tests.
enum HakoApplications {
    static let example = GitHubTarget(key: "example", title: "测试应用")
    static let gitHubTargets: [GitHubTarget] = [.sports, .crypto, .usage, .notebook, example]
}
