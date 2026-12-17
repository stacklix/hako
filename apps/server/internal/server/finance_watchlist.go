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
}

var watchUUID = regexp.MustCompile("(?i)^[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$")
var watchSymbol = regexp.MustCompile("^[A-Za-z0-9][A-Za-z0-9./_-]{0,63}$")

func (list watchlistSnapshot) valid() bool {
	if list.Revision < 0 || list.Revision == math.MaxInt64 || list.Items == nil {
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
	return true
}

func (s *Server) financeWatchlist(w http.ResponseWriter, r *http.Request) {
	w.Header().Set("Cache-Control", "no-store")
	owner := s.config.Username
	f := s.finance
	list := watchlistSnapshot{Items: []financeWatch{}}

	if r.Method == http.MethodGet {
		var payload []byte
		err := f.db.QueryRowContext(r.Context(), "SELECT revision,items FROM finance_watchlists WHERE owner=?", owner).Scan(&list.Revision, &payload)
		if err == nil {
			err = json.Unmarshal(payload, &list.Items)
		}
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			reject(w, 503, "finance_storage_unavailable")
			return
		}
		respond(w, 200, list)
		return
	}
	var input struct {
		Revision *int64         `json:"revision"`
		Items    []financeWatch `json:"items"`
	}
	if !decode(w, r, &input) {
		return
	}
	if input.Revision == nil {
		reject(w, 400, "invalid_watchlist")
		return
	}
	list = watchlistSnapshot{Revision: *input.Revision, Items: input.Items}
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
	var result sql.Result
	if list.Revision == 1 {
		result, err = f.db.ExecContext(r.Context(), "INSERT INTO finance_watchlists(owner,revision,items) VALUES(?,1,?) ON CONFLICT(owner) DO NOTHING", owner, string(payload))
	} else {
		result, err = f.db.ExecContext(r.Context(), "UPDATE finance_watchlists SET revision=?,items=? WHERE owner=? AND revision=?", list.Revision, string(payload), owner, list.Revision-1)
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
