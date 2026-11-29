import Foundation

extension InvestmentClosingPriceFixtures {
    static func state(calendars: [InvestmentTradingCalendar]? = calendars, generation: Int64, revision: Int64,
                      dirtyFrom: String? = nil, through: String? = nil, tables: InvestmentServerTables) -> InvestmentServerState {
        InvestmentServerState(calendars: calendars, generation: generation, revision: revision,
            dirtyFrom: dirtyFrom, through: through, tables: tables)
    }
}
