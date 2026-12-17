package server

import (
	"bytes"
	"encoding/json"
	"reflect"
	"testing"
)

func TestFinanceWatchlistConsole(t *testing.T) {
	f := newFixture(t, true)
	if status, _ := consoleApplicationCall(f, "GET", financeWatchlistPath, nil, ""); status != 401 {
		t.Fatal(status)
	}
	call := func(method string, body any, expected int) watchlistSnapshot {
		t.Helper()
		code, data := consoleApplicationCall(f, method, financeWatchlistPath, body, f.tokens.AccessToken)
		if code != expected {
			t.Fatalf("status %d, expected %d: %s", code, expected, data)
		}
		var result watchlistSnapshot
		if expected == 200 && (json.Unmarshal(data, &result) != nil || result.Items == nil) {
			t.Fatal("invalid list")
		}
		return result
	}
	list := call("GET", nil, 200)
	if list.Revision != 0 || len(list.Items) != 0 {
		t.Fatal("non-empty initial list")
	}
	a := financeWatch{ID: "5d02c40e-80ee-458e-8800-29d761535c91", Market: "US-ETF", Symbol: "TEST", Name: "Test", Exchange: "XNAS", Note: "private observation", Target: "3.42"}
	b := financeWatch{ID: "44f9c5f5-584f-46ac-8c8b-f3213e6b0395", Market: "A", Symbol: "600000.SH", Name: "测试"}
	list.Items = []financeWatch{a, b}
	saved := call("PUT", list, 200)
	call("PUT", list, 409)
	if saved.Revision != 1 || !reflect.DeepEqual(saved.Items, list.Items) || !reflect.DeepEqual(saved, call("GET", nil, 200)) {
		t.Fatal("lost order or metadata")
	}
	var data []byte
	if err := f.s.finance.db.QueryRow("SELECT items FROM finance_watchlists").Scan(&data); err != nil || !bytes.Contains(data, []byte(a.Note)) {
		t.Fatal("expected readable watchlist JSON")
	}
	duplicate := b
	duplicate.Market = "US"
	duplicate.Symbol = a.Symbol
	call("PUT", watchlistSnapshot{1, []financeWatch{a, duplicate}}, 400)
	duplicate = b
	duplicate.ID = a.ID
	call("PUT", watchlistSnapshot{1, []financeWatch{a, duplicate}}, 400)
	b.Target = "NaN"
	call("PUT", watchlistSnapshot{1, []financeWatch{b}}, 400)
	call("PUT", map[string]any{"revision": 1}, 400)
	call("PUT", map[string]any{"items": []financeWatch{}}, 400)
	if !reflect.DeepEqual(saved, call("GET", nil, 200)) {
		t.Fatal("invalid request changed list")
	}
	empty := call("PUT", watchlistSnapshot{1, []financeWatch{}}, 200)
	call("PUT", saved, 409)
	if empty.Revision != 2 || !reflect.DeepEqual(empty, call("GET", nil, 200)) {
		t.Fatal("stale write restored removed items")
	}
}
