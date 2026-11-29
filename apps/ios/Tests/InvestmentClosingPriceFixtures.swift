import Foundation

enum InvestmentClosingPriceFixtures {
    // Synthetic daily sessions for ledger tests whose dates represent successive
    // observations. Real weekends/holidays are tested separately in ClosingPriceTests.
    static let calendars: [InvestmentTradingCalendar] = (2024...2028).flatMap { year in
        ["CN_A", "HK", "US"].map { market in
            InvestmentTradingCalendar(market: market, year: year,
                tradingDays: String(repeating: "1", count: year % 4 == 0 ? 366 : 365), sessionOverrides: [:])
        }
    }
    static func book(accounts: [InvestmentAccount] = [], assets: [UUID: InvestmentAsset] = [:],
                     quotes: [UUID: [InvestmentQuote]] = [:], fx: [InvestmentCurrency: [InvestmentQuote]] = [:],
                     watched: [UUID] = [], plans: [InvestmentPlan] = [], planRuns: [InvestmentPlanRun] = [],
                     balanceSheet: InvestmentBalanceLedger? = nil, dailySnapshots: InvestmentDailySnapshots? = nil,
                     usesServerSnapshots: Bool = false) -> InvestmentBook {
        InvestmentBook(accounts: accounts, assets: assets, quotes: quotes, fx: fx, watched: watched,
            plans: plans, planRuns: planRuns, balanceSheet: balanceSheet, dailySnapshots: dailySnapshots,
            usesServerSnapshots: usesServerSnapshots, tradingCalendars: calendars)
    }
}
