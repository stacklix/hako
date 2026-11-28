import Foundation

actor InvestmentBenchmarkCache {
    static let shared = InvestmentBenchmarkCache()
    private struct Entry {
        let checkedDay: Date
        let checkedAt: Date
        let start: Date
        let end: Date
        let quotes: [InvestmentQuote]
        let credential: String
    }
    private var entries: [InvestmentBenchmark: Entry] = [:]
    private let provider: InvestmentQuoteProvider

    init(provider: InvestmentQuoteProvider = InvestmentQuoteProvider()) {
        self.provider = provider
    }

    func history(_ benchmark: InvestmentBenchmark, from start: Date, through end: Date,
                 key: String, refresh: Bool = false) async throws -> [InvestmentQuote] {
        let today = InvestmentBook.day()
        // Include preceding sessions to establish a real closing-price baseline on holidays.
        let first = InvestmentBook.addDays(-10, to: start)
        if !refresh, let cached = entries[benchmark], cached.credential == key, cached.checkedDay == today,
           Date.now.timeIntervalSince(cached.checkedAt) < 300, cached.start <= first, cached.end >= end {
            return cached.quotes
        }
        let quotes = try await MarketAPIRequestContext.$reason.withValue("比较基准 · " + benchmark.rawValue) {
            try await provider.tushareBenchmarkHistory(benchmark, from: first, through: end, key: key)
        }
        try Task.checkCancellation()
        entries[benchmark] = .init(checkedDay: today, checkedAt: .now, start: first, end: end, quotes: quotes, credential: key)
        return quotes
    }
}
