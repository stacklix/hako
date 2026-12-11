import Combine

@MainActor
final class HakoApplicationBadges: ObservableObject {
    static let shared = HakoApplicationBadges()
    @Published private(set) var counts: [String: Int] = [:]

    func set(_ count: Int, for application: String) {
        if counts[application] != count { counts[application] = count }
    }
}
