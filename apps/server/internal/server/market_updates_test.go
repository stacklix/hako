package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http/httptest"
	"testing"
	"time"
)

func marketCall(f *fixture, c AuthClientConfig, secret, method, path string, body any) *httptest.ResponseRecorder {
	data, _ := json.Marshal(body)
	r := httptest.NewRequest(method, f.s.config.PublicURL+path, bytes.NewReader(data))
	r.Header.Set("X-Hako-Client", c.ID)
	r.Header.Set("Authorization", "Bearer "+secret)
	r.Header.Set("Content-Type", "application/json")
	w := httptest.NewRecorder()
	f.s.ServeHTTP(w, r)
	return w
}

func setupMarketBook(t *testing.T, f *fixture) investmentState {
	t.Helper()
	day := time.Now().UTC().AddDate(0, 0, -2).Format(time.DateOnly)
	state, err := f.s.persistInvestment(context.Background(), f.s.investmentSubject(), investmentWrite{Tables: investmentRows{
		"market_instruments":       {{"id": "CRYPTO:CRYPTO:BTC:USD", "asset_type": "crypto", "symbol": "BTCUSDT", "exchange": "BINANCE", "name": "BTC", "quote_currency": "USD", "price_type": "close"}},
		"investment_assets":        {{"id": "asset", "instrument_id": "CRYPTO:CRYPTO:BTC:USD", "asset_type": "crypto", "symbol": "BTCUSDT", "name": "BTC", "quote_currency": "USD", "settlement_unit": "USD"}},
		"investment_accounts":      {{"id": "account", "name": "Private Account", "account_type": "crypto", "currency": "USD", "sort_order": "0"}},
		"investment_events":        {{"id": "buy", "account_id": "account", "asset_id": "asset", "event_type": "opening", "effective_date": day, "quantity": "0.058", "sequence": "0"}},
		"investment_manual_prices": {{"asset_id": "asset", "valuation_date": day, "value": "90", "source": "manual", "is_final": "1"}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	return state
}

func TestCryptoMarketTargetsUseBeijingDays(t *testing.T) {
	f := newFixture(t, true)
	instrument := investmentRow{"id": "crypto", "asset_type": "crypto", "symbol": "BTC", "exchange": "BINANCE", "quote_currency": "USD", "price_type": "close"}
	book := investmentState{Tables: investmentRows{
		"market_instruments":  {instrument},
		"investment_assets":   {{"id": "asset", "instrument_id": "crypto", "quote_currency": "USD"}},
		"investment_accounts": {{"id": "account", "currency": "USD"}},
		"investment_events":   {{"account_id": "account", "asset_id": "asset", "effective_date": "2026-01-01"}},
	}}
	for _, test := range []struct {
		now, today, closed string
	}{
		{"2026-12-03T15:59:59Z", "2026-12-03", "2026-12-02"},
		{"2026-12-03T16:00:00Z", "2026-12-04", "2026-12-03"},
		{"2026-12-03T16:30:00Z", "2026-12-04", "2026-12-03"},
		{"2026-12-05T16:00:00Z", "2026-12-06", "2026-12-05"},
		{"2026-12-31T16:00:00Z", "2027-01-01", "2026-12-31"},
	} {
		t.Run(test.now, func(t *testing.T) {
			now, err := time.Parse(time.RFC3339, test.now)
			if err != nil {
				t.Fatal(err)
			}
			if got := marketLastClose(now, instrument); got != test.closed {
				t.Fatalf("closed day = %s, want %s", got, test.closed)
			}
			targets := f.s.marketTargets(AuthClientConfig{}, "owner", book, now)
			var history, latest bool
			for _, target := range targets {
				if target.InstrumentID != "crypto" {
					continue
				}
				switch target.Kind {
				case "daily_close":
					history = true
					if target.Through != test.closed {
						t.Fatal("wrong historical boundary", target)
					}
				case "latest":
					latest = true
					if target.From != test.today || target.Through != test.today {
						t.Fatal("wrong current day", target)
					}
				}
			}
			if !history || !latest {
				t.Fatal("missing crypto tasks", targets)
			}
		})
	}
}

func TestCollectorMetadataAndIntradayQuotesDoNotInvalidateSnapshots(t *testing.T) {
	f := newFixture(t, true)
	setupMarketBook(t, f)
	c, secret := appTestClient(f, "snapshot_collector")
	c.MarketReadEnabled, c.MarketWriteEnabled = true, true
	if err := f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil }); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	day := now.AddDate(0, 0, -2).Format(time.DateOnly)
	target := marketTarget{Key: "price|BTC", Kind: "history", InstrumentID: "CRYPTO:CRYPTO:BTC:USD", PriceType: "close",
		Exchange: "BINANCE", Source: "collector", From: day, Through: day, Expires: now.Add(10 * time.Minute).Unix()}
	post := func(kind, value string, observed time.Time) {
		t.Helper()
		target.Kind = kind
		item := marketUpdateItem{TargetID: f.s.signMarketTarget(c, target), Quotes: []marketObservation{{Date: day, Value: value, ObservedAt: observed.Format(time.RFC3339Nano)}}}
		w := marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []marketUpdateItem{item}})
		if w.Code != 200 {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	post("history", "100", now.Add(-time.Minute))
	owner := f.s.investmentSubject()
	var generation, revision int64
	if err := f.s.investment.QueryRow("SELECT generation,revision FROM investment_books WHERE owner_id=?", owner).Scan(&generation, &revision); err != nil {
		t.Fatal(err)
	}
	if _, err := f.s.persistInvestmentChanges(context.Background(), owner, investmentChangeWrite{Generation: generation, Revision: revision, Changes: investmentChanges{}}); err != nil {
		t.Fatal(err)
	}
	post("history", "100.0000", now)
	var dirty *string
	if err := f.s.investment.QueryRow("SELECT snapshot_dirty_from FROM investment_books WHERE owner_id=?", owner).Scan(&dirty); err != nil || dirty != nil {
		t.Fatal("metadata refresh invalidated history", dirty, err)
	}
	day = now.Format(time.DateOnly)
	target.From, target.Through = day, day
	post("latest", "101", now)
	if err := f.s.investment.QueryRow("SELECT snapshot_dirty_from FROM investment_books WHERE owner_id=?", owner).Scan(&dirty); err != nil || dirty != nil {
		t.Fatal("live tick invalidated history", dirty, err)
	}
}

func TestMarketFXTargetsAreSourceIndependentAndOnlySkipFinalPositiveRates(t *testing.T) {
	f := newFixture(t, true)
	now := time.Date(2026, 11, 25, 12, 0, 0, 0, time.UTC)
	book := investmentState{Tables: investmentRows{
		"investment_accounts": {{"id": "account", "currency": "USD"}},
		"investment_events":   {{"account_id": "account", "effective_date": "2026-11-23"}},
		"market_daily_fx": {
			{"rate_date": "2026-11-23", "base_currency": "USD", "quote_currency": "CNY", "rate": "7", "source": "old", "is_final": "1"},
			{"rate_date": "2026-11-24", "base_currency": "USD", "quote_currency": "CNY", "rate": "7.1", "source": "old", "is_final": "0"},
			{"rate_date": "2026-11-25", "base_currency": "USD", "quote_currency": "CNY", "rate": "7.2", "source": "old", "is_final": "1"},
		},
	}}
	assert := func(want string) {
		t.Helper()
		targets := f.s.marketTargets(AuthClientConfig{ID: "collector"}, "owner", book, now)
		if len(targets) != 1 || targets[0].Source != "external" || targets[0].From != want || targets[0].Through != "2026-11-24" {
			t.Fatal(targets)
		}
	}
	assert("2026-11-24")
	book.Tables["market_daily_fx"][1]["is_final"] = "1"
	if targets := f.s.marketTargets(AuthClientConfig{ID: "another"}, "owner", book, now); len(targets) != 0 {
		t.Fatal("final rates must work across collectors", targets)
	}
	book.Tables["market_daily_fx"][1]["rate"] = "0"
	assert("2026-11-24")
}

func TestMarketFXPromotesPublishedRateAndNeverOverwritesFinal(t *testing.T) {
	f := newFixture(t, true)
	setupMarketBook(t, f)
	c, secret := appTestClient(f, "app_fx")
	c.MarketReadEnabled, c.MarketWriteEnabled = true, true
	if err := f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil }); err != nil {
		t.Fatal(err)
	}
	now := time.Now().UTC()
	day := now.AddDate(0, 0, -1).Format(time.DateOnly)
	_, err := f.s.persistInvestmentChanges(context.Background(), f.s.investmentSubject(), investmentChangeWrite{Changes: investmentChanges{
		"market_daily_fx": {Upserts: []investmentRow{{"rate_date": day, "base_currency": "USD", "quote_currency": "CNY", "source": "old", "rate": "7", "is_final": "0", "available_at_utc": now.Format(time.RFC3339Nano)}}},
	}})
	if err != nil {
		t.Fatal(err)
	}
	target := marketTarget{Key: "fx|USD|CNY", Kind: "fx", BaseCurrency: "USD", QuoteCurrency: "CNY", Source: "欧洲央行", From: day, Through: day, Expires: now.Add(10 * time.Minute).Unix()}
	item := marketUpdateItem{Source: "Tushare Pro", TargetID: f.s.signMarketTarget(c, target), Quotes: []marketObservation{{Date: day, Value: "7.1", ObservedAt: now.Add(-time.Hour).Format(time.RFC3339Nano)}}}
	post := func() {
		t.Helper()
		w := marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []marketUpdateItem{item}})
		if w.Code != 200 {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	for _, invalid := range []string{"", " ", "Tushare\nPro"} {
		bad := item
		bad.Source = invalid
		w := marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []marketUpdateItem{bad}})
		if w.Code != 200 || !bytes.Contains(w.Body.Bytes(), []byte(`"error":"invalid_source"`)) {
			t.Fatal(w.Code, w.Body.String())
		}
	}
	post()
	var rate, source, final string
	var revision int
	if err = f.s.investment.QueryRow("SELECT rate,source,is_final,revision FROM market_daily_fx").Scan(&rate, &source, &final, &revision); err != nil || rate != "7.1" || source != "Tushare Pro" || final != "1" || revision != 2 {
		t.Fatal(rate, source, final, revision, err)
	}
	item.Quotes[0].Value = "9"
	post()
	if err = f.s.investment.QueryRow("SELECT rate,revision FROM market_daily_fx").Scan(&rate, &revision); err != nil || rate != "7.1" || revision != 2 {
		t.Fatal(rate, revision, err)
	}
	// Sources are collector-supplied metadata, not an ECB/Tushare allowlist.
	otherDay := now.AddDate(0, 0, -2).Format(time.DateOnly)
	target.From, target.Through = otherDay, otherDay
	item.TargetID, item.Source = f.s.signMarketTarget(c, target), "中国外汇交易中心"
	item.Quotes[0].Date = otherDay
	post()
	if err = f.s.investment.QueryRow("SELECT source FROM market_daily_fx WHERE rate_date=?", otherDay).Scan(&source); err != nil || source != item.Source {
		t.Fatal(source, err)
	}
}

func TestMarketPermissionsLatestOverwriteAndLedgerIsolation(t *testing.T) {
	f := newFixture(t, true)
	base := setupMarketBook(t, f)
	c, secret := appTestClient(f, "app_market")
	path := "/api/v1/market/update-targets"
	if w := marketCall(f, c, secret, "GET", path, nil); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	c.MarketReadEnabled = true
	if err := f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil }); err != nil {
		t.Fatal(err)
	}
	w := marketCall(f, c, secret, "GET", path, nil)
	if w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	var list struct {
		Targets []marketTarget `json:"targets"`
	}
	if err := json.Unmarshal(w.Body.Bytes(), &list); err != nil {
		t.Fatal(err)
	}
	if bytes.Contains(w.Body.Bytes(), []byte("Private Account")) || bytes.Contains(w.Body.Bytes(), []byte("0.058")) {
		t.Fatal("private ledger disclosed")
	}
	var latest marketTarget
	for _, target := range list.Targets {
		if target.Kind == "latest" && target.InstrumentID == "CRYPTO:CRYPTO:BTC:USD" {
			latest = target
		}
	}
	if latest.ID == "" {
		t.Fatal("no latest target", list)
	}
	observed := time.Now().UTC().Format(time.RFC3339Nano)
	item := marketUpdateItem{TargetID: latest.ID, Quotes: []marketObservation{{Date: latest.Through, Value: "100.1234", ObservedAt: observed}}}
	body := map[string]any{"items": []marketUpdateItem{item}}
	if w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", body); w.Code != 403 {
		t.Fatal("read permission allowed writes", w.Code)
	}
	c.MarketWriteEnabled = true
	if err := f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil }); err != nil {
		t.Fatal(err)
	}
	if w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", body); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	var generation, revision int64
	if err := f.s.investment.QueryRow("SELECT generation,revision FROM investment_books").Scan(&generation, &revision); err != nil {
		t.Fatal(err)
	}
	if generation != base.Generation || revision != base.Revision+1 {
		t.Fatal("market writes must not advance ledger generation", generation, revision)
	}
	if w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", body); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	var after int64
	f.s.investment.QueryRow("SELECT revision FROM investment_books").Scan(&after)
	if after != revision {
		t.Fatal("retry changed revision")
	}
	item.Quotes[0].ObservedAt = time.Now().Add(-time.Minute).UTC().Format(time.RFC3339Nano)
	item.Quotes[0].Value = "1"
	w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []marketUpdateItem{item}})
	var price, manual string
	f.s.investment.QueryRow("SELECT price FROM market_daily_prices").Scan(&price)
	f.s.investment.QueryRow("SELECT value FROM investment_manual_prices").Scan(&manual)
	if w.Code != 200 || price != "100.1234" || manual != "90" {
		t.Fatal("old quote or manual value overwritten", price, manual, w.Body.String())
	}
	item.Quotes[0].ObservedAt = time.Now().UTC().Format(time.RFC3339Nano)
	item.Quotes[0].Value = "101"
	w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []marketUpdateItem{item}})
	f.s.investment.QueryRow("SELECT price FROM market_daily_prices").Scan(&price)
	if w.Code != 200 || price != "101" {
		t.Fatal("newer quote failed to replace the same observation", price, w.Body.String())
	}
	// Ledger edits based on the pre-market version are still valid.
	_, err := f.s.persistInvestmentChanges(context.Background(), f.s.investmentSubject(), investmentChangeWrite{Generation: base.Generation, Changes: investmentChanges{"investment_accounts": {Upserts: []investmentRow{{"id": "account", "name": "Renamed", "account_type": "crypto", "currency": "USD", "sort_order": "0"}}}}})
	if err != nil {
		t.Fatal("market feed conflicted with ledger edit", err)
	}
	// Public targets are usable by any independently authorized writer.
	other, otherSecret := appTestClient(f, "app_other")
	other.MarketWriteEnabled = true
	f.s.store.update(func(st *state) error { st.AuthClients[other.ID] = other; return nil })
	w = marketCall(f, other, otherSecret, "POST", "/api/v1/market/quote-batches", body)
	if w.Code != 200 || bytes.Contains(w.Body.Bytes(), []byte("invalid_or_expired_target")) {
		t.Fatal("authorized writer cannot use public target", w.Code, w.Body.String())
	}
	c.Enabled = false
	f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil })
	if w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", body); w.Code != 401 {
		t.Fatal("disabled writer accepted", w.Code)
	}
}

func TestManagedApplicationMarketPermissions(t *testing.T) {
	f := newFixture(t, true)
	a := loginAdmin(f)
	created := createManagedApplication(f, a)
	if !created.Application.MarketReadEnabled || created.Application.MarketWriteEnabled {
		t.Fatal("market permissions must require explicit enablement")
	}
	data := a.call("PATCH", "applications/"+created.Application.ID, map[string]bool{"marketReadEnabled": true, "marketWriteEnabled": true}, 200)
	if !bytes.Contains(data, []byte(`"marketReadEnabled":true`)) || !bytes.Contains(data, []byte(`"marketWriteEnabled":true`)) {
		t.Fatal("permission response missing", string(data))
	}
	c, _ := f.s.authClient(created.Application.ID)
	if !c.MarketReadEnabled || !c.MarketWriteEnabled {
		t.Fatal("permissions not persisted")
	}
	if w := marketCall(f, c, created.Secret, "GET", "/api/v1/market/update-targets", nil); w.Code != 200 {
		t.Fatal("enabled application cannot query market targets", w.Code, w.Body.String())
	}
	a.call("PATCH", "applications/"+c.ID, map[string]bool{"marketWriteEnabled": false}, 200)
	if w := marketCall(f, c, created.Secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []any{}}); w.Code != 403 {
		t.Fatal("revoked permission still allowed writes", w.Code)
	}
}

func TestMarketValidationItemAtomicityAndCoverage(t *testing.T) {
	f := newFixture(t, true)
	setupMarketBook(t, f)
	c, secret := appTestClient(f, "app_market")
	c.MarketReadEnabled = true
	c.MarketWriteEnabled = true
	f.s.store.update(func(st *state) error { st.AuthClients[c.ID] = c; return nil })
	w := marketCall(f, c, secret, "GET", "/api/v1/market/update-targets", nil)
	var list struct {
		Targets []marketTarget `json:"targets"`
	}
	json.Unmarshal(w.Body.Bytes(), &list)
	var target marketTarget
	for _, entry := range list.Targets {
		if entry.Kind == "daily_close" {
			target = entry
			break
		}
	}
	if target.ID == "" {
		t.Fatal("history target missing")
	}
	observed := time.Now().UTC().Format(time.RFC3339Nano)
	item := marketUpdateItem{TargetID: target.ID, Quotes: []marketObservation{{Date: target.From, Value: "10", ObservedAt: observed}, {Date: target.Through, Value: "10.00001", ObservedAt: observed}}}
	w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []marketUpdateItem{item}})
	if w.Code != 200 || !bytes.Contains(w.Body.Bytes(), []byte("invalid_quote_or_precision")) {
		t.Fatal(w.Code, w.Body.String())
	}
	var count int
	f.s.investment.QueryRow("SELECT COUNT(*) FROM market_daily_prices").Scan(&count)
	if count != 0 {
		t.Fatal("invalid item partially saved")
	}
	// Explicit provider coverage with no observations records an empty session, not a zero price.
	item.Quotes = nil
	item.Complete = true
	w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []marketUpdateItem{item}})
	if w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	f.s.investment.QueryRow("SELECT COUNT(*) FROM market_daily_prices").Scan(&count)
	if count != 0 {
		t.Fatal("fabricated quote")
	}
	coverage := false
	f.s.store.inspect(func(st state) {
		for _, entry := range st.MarketCoverage {
			coverage = coverage || len(entry.NoDataDates) > 0
		}
	})
	if !coverage {
		t.Fatal("coverage not recorded")
	}
	item.TargetID += "tamper"
	w = marketCall(f, c, secret, "POST", "/api/v1/market/quote-batches", map[string]any{"items": []marketUpdateItem{item}})
	if !bytes.Contains(w.Body.Bytes(), []byte("invalid_or_expired_target")) {
		t.Fatal("modified target accepted")
	}
}

func TestMarketFundNAVUsesPublishedHistoryInsteadOfIntradayLatest(t *testing.T) {
	f := newFixture(t, true)
	for _, tc := range []struct{ at, through string }{
		{"2026-11-25T18:00:00Z", "2026-11-25"}, // 02:00 Beijing: today's NAV cannot exist yet.
		{"2026-11-26T12:00:00Z", "2026-11-26"}, // Evening: accept NAVs only if actually published.
		{"2026-11-29T04:00:00Z", "2026-11-27"},
	} {
		now, _ := time.Parse(time.RFC3339, tc.at)
		book := investmentState{Tables: investmentRows{
			"market_instruments": {{"id": "FUND:CN:017302.OF:CNY", "asset_type": "fund", "symbol": "017302.OF", "exchange": "OF", "quote_currency": "CNY", "price_type": "nav"}},
			"investment_assets":  {{"id": "fund", "instrument_id": "FUND:CN:017302.OF:CNY"}},
			"investment_plans":   {{"asset_id": "fund", "enabled": "1"}},
		}}
		targets := f.s.marketTargets(AuthClientConfig{ID: "collector"}, "owner", book, now)
		if len(targets) != 1 || targets[0].Kind != "daily_close" || targets[0].Through != tc.through || targets[0].From >= targets[0].Through {
			t.Fatalf("%s: %+v", tc.at, targets)
		}
		target := targets[0]
		start, _ := time.Parse(time.DateOnly, target.From)
		end, _ := time.Parse(time.DateOnly, target.Through)
		// Existing published observations are reusable; an unpublished tail only gets a short cooldown.
		for day := start; day.Before(end); day = day.AddDate(0, 0, 1) {
			book.Tables["market_daily_prices"] = append(book.Tables["market_daily_prices"], investmentRow{"instrument_id": target.InstrumentID, "session_date": day.Format(time.DateOnly), "price_type": "nav", "price": "1.2345", "is_final": "1"})
		}
		key := "owner|" + target.Key + "|external"
		if err := f.s.store.update(func(st *state) error {
			if st.MarketCoverage == nil {
				st.MarketCoverage = map[string]marketCoverage{}
			}
			st.MarketCoverage[key] = marketCoverage{CheckedAt: now.Unix(), NoDataDates: []string{target.Through}}
			return nil
		}); err != nil {
			t.Fatal(err)
		}
		if got := f.s.marketTargets(AuthClientConfig{ID: "collector"}, "owner", book, now); len(got) != 0 {
			t.Fatal("unpublished NAV retried immediately", got)
		}
		got := f.s.marketTargets(AuthClientConfig{ID: "collector"}, "owner", book, now.Add(16*time.Minute))
		if len(got) != 1 || got[0].From != target.Through {
			t.Fatal("unpublished NAV must be retried after cooldown", got)
		}
	}
}
