import Foundation
import Combine

@MainActor final class VLogsAnalysisStore: ObservableObject {
    @Published var request = VLogsAnalysisRequest()
    @Published var presentation = VLogsAnalysisPresentation()
    @Published private(set) var result: VLogsAnalysisResult?
    @Published private(set) var loading = false
    @Published private(set) var favorites: [VLogsAnalysisFavorite] = []
    @Published private(set) var configurationError: String?
    @Published var error: String?
    private var task: Task<Void, Never>?
    private var requestID = UUID()
    private var loaded = false
    var isStale: Bool { result.map { $0.request != request } ?? false }
    var displayTitle: String { presentation.displayTitle }
    deinit { task?.cancel() }
    func load() {
        guard !loaded else { return }
        do { favorites = try VLogsAnalysisVault.load(); loaded = true; configurationError = nil }
        catch { configurationError = "无法读取分析收藏，请解锁钥匙串后重试。原收藏未改动。" }
    }
    func run(connection: VLogsConnection) {
        cancel(); error = nil
        let selected = request
        do { _ = try selected.validatedQueries(); _ = try selected.queryWindow() }
        catch { self.error = error.localizedDescription; return }
        let token = requestID
        loading = true
        task = Task { [weak self] in
            do {
                let operation = try await VLogsStore.client(connection).operation()
                let result = try await operation.analysis(selected)
                try Task.checkCancellation()
                guard let self, requestID == token else { return }
                self.result = result
                presentation = result.inferredPresentation(preserving: presentation)
                loading = false; task = nil
            } catch {
                guard let self, requestID == token else { return }
                if !HTTPTransport.isTaskCancellation(error) { self.error = error.localizedDescription }
                loading = false; task = nil
            }
        }
    }
    func cancel() { task?.cancel(); task = nil; requestID = UUID(); loading = false }
    func connectionChanged() { cancel(); result = nil; error = nil }
    func show(_ result: VLogsAnalysisResult, presentation: VLogsAnalysisPresentation) {
        cancel(); request = result.request; self.result = result; self.presentation = presentation; error = nil
    }
    func saveFavorite(name: String) throws {
        try saveFavorite(name: name, request: request, presentation: presentation)
    }
    func saveFavorite(name: String, request: VLogsAnalysisRequest, presentation: VLogsAnalysisPresentation) throws {
        guard loaded, configurationError == nil else { throw VLogsFailure(message: "请先成功读取分析收藏，避免覆盖。") }
        _ = try request.validatedQueries(); _ = try request.queryWindow()
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= 100 else { throw VLogsFailure(message: "请填写 1–100 字的收藏名称。") }
        var next = favorites
        next.append(VLogsAnalysisFavorite(name: name, request: request, presentation: presentation))
        try VLogsAnalysisVault.save(next); favorites = next
    }
    func removeFavorite(_ id: String) throws {
        guard loaded, configurationError == nil else { throw VLogsFailure(message: "请先成功读取分析收藏，避免覆盖。") }
        let next = favorites.filter { $0.id != id }
        try VLogsAnalysisVault.save(next); favorites = next
    }
    func open(_ favorite: VLogsAnalysisFavorite) {
        cancel(); request = favorite.request; presentation = favorite.presentation; result = nil; error = nil
    }
}
