package server

import (
	"database/sql"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"regexp"
	"strconv"
	"strings"
)

const financeWatchlistPath = "/api/v1/finance/watchlist"

type watchTag struct {
	ID      string   `json:"id"`
	Name    string   `json:"name"`
	Tint    string   `json:"tint"`
	Members []string `json:"members"`
}

type financeWatch struct {
	ID       string `json:"id"`
	Name     string `json:"name"`
	Symbol   string `json:"symbol"`
	Market   string `json:"market"`
	Exchange string `json:"exchange"`
	Note     string `json:"note"`
	Target   string `json:"target"`
}

type watchlistSnapshot struct {
	Revision int64          `json:"revision"`
	Items    []financeWatch `json:"items"`
	Tags     []watchTag     `json:"tags"`
}

var watchUUID = regexp.MustCompile("(?i)^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$")
var watchSymbol = regexp.MustCompile("^[A-Za-z0-9][A-Za-z0-9./_-]{0,63}$")

func (list watchlistSnapshot) valid() bool {
	if list.Revision < 0 || list.Revision == math.MaxInt64 || list.Items == nil || list.Tags == nil {
		return false
	}
	ids, symbols := map[string]bool{}, map[string]bool{}
	for _, item := range list.Items {
		switch item.Market {
		case "A", "HK", "US", "A-ETF", "HK-ETF", "US-ETF":
		default:
			return false
		}
		id := strings.ToLower(item.ID)
		key := strings.TrimSuffix(item.Market, "-ETF") + ":" + strings.ToUpper(item.Symbol)
		if !watchUUID.MatchString(id) || ids[id] || !watchSymbol.MatchString(item.Symbol) || symbols[key] ||
			strings.TrimSpace(item.Name) == "" || len(item.Name) > 1024 || len(item.Exchange) > 128 {
			return false
		}
		ids[id], symbols[key] = true, true
		if item.Target != "" {
			v, err := strconv.ParseFloat(item.Target, 64)
			if err != nil || v <= 0 || math.IsInf(v, 0) || math.IsNaN(v) {
				return false
			}
		}
	}
	tagIDs, names := map[string]bool{}, map[string]bool{"全部": true}
	for _, tag := range list.Tags {
		id, name := strings.ToLower(tag.ID), strings.ToLower(tag.Name)
		if !watchUUID.MatchString(id) || tagIDs[id] || names[name] || tag.Members == nil ||
			name == "" || strings.TrimSpace(tag.Name) != tag.Name || len(tag.Name) > 256 {
			return false
		}
		switch tag.Tint {
		case "蓝色", "橙色", "紫色", "青色", "红色", "粉色", "绿色":
		default:
			return false
		}
		tagIDs[id], names[name] = true, true
		members := map[string]bool{}
		for _, member := range tag.Members {
			key := strings.ToLower(member)
			if !ids[key] || members[key] {
				return false
			}
			members[key] = true
		}
	}
	return true
}

func (s *Server) financeWatchlist(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	owner := s.config.Username
	f := s.finance
	list := watchlistSnapshot{Items: []financeWatch{}, Tags: []watchTag{}}

	if r.Method == http.MethodGet {
		var payload, tags []byte
		err := f.db.QueryRowContext(r.Context(), "SELECT revision,items,tags FROM finance_watchlists WHERE owner=?", owner).Scan(&list.Revision, &payload, &tags)
		if errors.Is(err, sql.ErrNoRows) {
			respond(w, 200, list)
			return
		}
		if err == nil {
			err = json.Unmarshal(payload, &list.Items)
		}
		if err == nil {
			err = json.Unmarshal(tags, &list.Tags)
		}
		if err != nil {
			reject(w, 503, "finance_storage_unavailable")
			return
		}
		respond(w, 200, list)
		return
	}
	var input struct {
		Revision *int64         `json:"revision"`
		Items    []financeWatch `json:"items"`
		Tags     []watchTag     `json:"tags"`
	}
	if !decode(w, r, &input) {
		return
	}
	if input.Revision == nil {
		reject(w, 400, "invalid_watchlist")
		return
	}
	list = watchlistSnapshot{Revision: *input.Revision, Items: input.Items, Tags: input.Tags}
	if !list.valid() {
		reject(w, 400, "invalid_watchlist")
		return
	}
	// An empty list retains its revision, so a stale client cannot undo a removal.
	list.Revision++
	payload, err := json.Marshal(list.Items)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	tags, err := json.Marshal(list.Tags)
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	var result sql.Result
	if list.Revision == 1 {
		result, err = f.db.ExecContext(r.Context(), "INSERT INTO finance_watchlists(owner,revision,items,tags) VALUES(?,1,?,?) ON CONFLICT(owner) DO NOTHING", owner, string(payload), string(tags))
	} else {
		result, err = f.db.ExecContext(r.Context(), "UPDATE finance_watchlists SET revision=?,items=?,tags=? WHERE owner=? AND revision=?", list.Revision, string(payload), string(tags), owner, list.Revision-1)
	}
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	n, err := result.RowsAffected()
	if err != nil {
		reject(w, 503, "finance_storage_unavailable")
		return
	}
	if n != 1 {
		reject(w, 409, "watchlist_conflict")
		return
	}
	respond(w, 200, list)
}
