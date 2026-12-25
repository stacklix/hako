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
		if expected == 200 && (json.Unmarshal(data, &result) != nil || result.Items == nil || result.Tags == nil) {
			t.Fatal("invalid list")
		}
		return result
	}
	list := call("GET", nil, 200)
	if list.Revision != 0 || len(list.Items) != 0 || len(list.Tags) != 0 || !list.valid() {
		t.Fatal("non-empty initial list")
	}
	a := financeWatch{ID: "5d02c40e-80ee-458e-8800-29d761535c91", Market: "US-ETF", Symbol: "TEST", Name: "Test", Exchange: "XNAS", Note: "private observation", Target: "3.42"}
	b := financeWatch{ID: "44f9c5f5-584f-46ac-8c8b-f3213e6b0395", Market: "A", Symbol: "600000.SH", Name: "测试"}
	list.Items = []financeWatch{a, b}
	list.Tags = []watchTag{
		{ID: "c7dca021-e45e-4a1f-98dc-df614065bc54", Name: "重点", Tint: "红色", Members: []string{a.ID, b.ID}},
		{ID: "6e996a11-54dd-44f8-97ff-a93c5e2cbb08", Name: "观察", Tint: "橙色", Members: []string{a.ID}},
		{ID: "46b47c69-09cf-43cc-9593-bb3cdf16a2f0", Name: "待研究", Tint: "蓝色", Members: []string{}},
	}
	saved := call("PUT", list, 200)
	call("PUT", list, 409)
	if saved.Revision != 1 || !reflect.DeepEqual(saved.Items, list.Items) || !reflect.DeepEqual(saved.Tags, list.Tags) || !reflect.DeepEqual(saved, call("GET", nil, 200)) {
		t.Fatal("lost order or metadata")
	}
	var data []byte
	if err := f.s.finance.db.QueryRow("SELECT items FROM finance_watchlists").Scan(&data); err != nil || !bytes.Contains(data, []byte(a.Note)) {
		t.Fatal("expected readable watchlist JSON")
	}
	duplicate := b
	duplicate.Market = "US"
	duplicate.Symbol = a.Symbol
	call("PUT", watchlistSnapshot{1, []financeWatch{a, duplicate}, []watchTag{}}, 400)
	duplicate = b
	duplicate.ID = a.ID
	call("PUT", watchlistSnapshot{1, []financeWatch{a, duplicate}, []watchTag{}}, 400)
	b.Target = "NaN"
	call("PUT", watchlistSnapshot{1, []financeWatch{b}, []watchTag{}}, 400)
	call("PUT", watchlistSnapshot{1, saved.Items, nil}, 400)
	for _, change := range []func(*watchTag){
		func(tag *watchTag) { tag.ID = saved.Tags[1].ID },
		func(tag *watchTag) { tag.Name = saved.Tags[1].Name },
		func(tag *watchTag) { tag.Name = "全部" },
		func(tag *watchTag) { tag.Name = " " },
		func(tag *watchTag) { tag.Members = []string{a.ID, a.ID} },
		func(tag *watchTag) { tag.Members = []string{saved.Tags[0].ID} },
		func(tag *watchTag) { tag.Tint = "unknown" },
	} {
		bad := saved
		bad.Tags = append([]watchTag{}, saved.Tags...)
		change(&bad.Tags[0])
		call("PUT", bad, 400)
	}
	call("PUT", map[string]any{"revision": 1}, 400)
	call("PUT", map[string]any{"items": []financeWatch{}}, 400)
	if !reflect.DeepEqual(saved, call("GET", nil, 200)) {
		t.Fatal("invalid request changed list")
	}
	edited := watchlistSnapshot{saved.Revision, saved.Items, []watchTag{saved.Tags[1], saved.Tags[0]}}
	edited.Tags[0].Name = "长期观察"
	edited.Tags[0].Tint = "青色"
	updated := call("PUT", edited, 200)
	if !reflect.DeepEqual(updated.Tags, edited.Tags) || !reflect.DeepEqual(updated, call("GET", nil, 200)) {
		t.Fatal("tag edits changed the supplied order, metadata or membership")
	}
	untagged := call("PUT", watchlistSnapshot{updated.Revision, saved.Items, []watchTag{}}, 200)
	if !reflect.DeepEqual(untagged.Items, saved.Items) || len(untagged.Tags) != 0 || !reflect.DeepEqual(untagged, call("GET", nil, 200)) {
		t.Fatal("deleting tags changed watch items")
	}
	empty := call("PUT", watchlistSnapshot{untagged.Revision, []financeWatch{}, saved.Tags[2:]}, 200)
	call("PUT", saved, 409)
	if empty.Revision != 4 || !reflect.DeepEqual(empty, call("GET", nil, 200)) {
		t.Fatal("stale write restored removed items")
	}
}
