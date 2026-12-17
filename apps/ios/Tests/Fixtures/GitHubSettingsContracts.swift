@MainActor final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ title: String, detail: String = "") {}
}
