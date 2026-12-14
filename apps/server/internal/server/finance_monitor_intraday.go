package server

import (
	"database/sql"
	"time"
)

const financeCheckInterval = 5 * time.Minute

func financeClosingOnly(instrument financeInstrument) bool {
	return instrument.Market == "CN_A" && instrument.AssetType == "etf"
}

func financeClosingWindow(calendars []tradingCalendar, now time.Time) (time.Time, time.Time, bool) {
	local := now.In(calendarLocation("CN_A"))
	sessions, known := calendarSessions(calendars, "CN_A", local)
	if !known || len(sessions) == 0 {
		return time.Time{}, time.Time{}, known
	}
	closed := calendarTime(local, sessions[len(sessions)-1].Close)
	available := closed.Add(time.Hour)
	if now.Before(available) {
		return time.Time{}, time.Time{}, true
	}
	return available, time.Date(local.Year(), local.Month(), local.Day()+1, 0, 0, 0, 0, local.Location()), true
}

// Each exchange session has its own slots; lunch breaks and early closes are
// taken from the shared calendar instead of treating the whole day as open.
func financeCheckWindow(calendars []tradingCalendar, market string, now time.Time) (time.Time, time.Time, bool) {
	local := now.In(calendarLocation(market))
	sessions, known := calendarSessions(calendars, market, local)
	if !known {
		return time.Time{}, time.Time{}, false
	}
	for _, session := range sessions {
		first := calendarTime(local, session.Open).Add(financeCheckInterval)
		closed := calendarTime(local, session.Close)
		if now.Before(first) || !now.Before(closed) {
			continue
		}
		slot := first.Add(now.Sub(first) / financeCheckInterval * financeCheckInterval)
		expires := slot.Add(financeCheckInterval)
		if expires.After(closed) {
			expires = closed
		}
		return slot, expires, true
	}
	return time.Time{}, time.Time{}, true
}

// Threshold identities are independent of mutable rule IDs and revisions.
// Covered shallower thresholds are also recorded, so recovering and crossing
// the same level again cannot produce another notification that day.
func (f *financeMonitorStore) freshHits(tx *sql.Tx, check financeCheck, price, previous int64) ([]financeHit, error) {
	rows, err := tx.Query(`SELECT condition,threshold FROM finance_monitor_thresholds WHERE instrument_id=? AND trade_date=?`, check.Instrument.ID, check.TradeDate)
	if err != nil {
		return nil, err
	}
	seen := map[string]map[int64]bool{}
	for rows.Next() {
		var condition string
		var threshold int64
		if err = rows.Scan(&condition, &threshold); err != nil {
			break
		}
		if seen[condition] == nil {
			seen[condition] = map[int64]bool{}
		}
		seen[condition][threshold] = true
	}
	rowErr := rows.Err()
	rows.Close()
	if err != nil {
		return nil, err
	}
	if rowErr != nil {
		return nil, rowErr
	}
	result := []financeHit{}
	for _, hit := range financeSelect(check.Rules, price, previous) {
		threshold, _ := financePrice(hit.Rule.Price)
		allowed := true
		for prior := range seen[hit.Rule.Condition] {
			if !financeDeeper(hit.Rule.Condition, threshold, prior) {
				allowed = false
				break
			}
		}
		if !allowed {
			continue
		}
		covered := []financeRule{}
		for _, rule := range hit.Covered {
			value, _ := financePrice(rule.Price)
			if !seen[rule.Condition][value] {
				covered = append(covered, rule)
			}
		}
		hit.Covered = covered
		result = append(result, hit)
	}
	return result, nil
}
