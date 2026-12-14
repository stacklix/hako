package server

import (
	"crypto/cipher"
	"crypto/rand"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"math/big"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"hako/server/internal/dbschema"
)

// Finance monitoring evolves independently of ledger schemas and device caches.
const financeMonitorSchemaVersion = 3

const financeMonitorSchema = `
CREATE TABLE finance_monitor_instruments(id TEXT PRIMARY KEY, payload BLOB NOT NULL);
CREATE TABLE finance_monitor_rules(id TEXT PRIMARY KEY, instrument_id TEXT NOT NULL REFERENCES finance_monitor_instruments(id), enabled INTEGER NOT NULL, condition TEXT NOT NULL, threshold INTEGER NOT NULL, deleted_at INTEGER NOT NULL DEFAULT 0, payload BLOB NOT NULL);
CREATE UNIQUE INDEX finance_monitor_rule_price ON finance_monitor_rules(instrument_id,condition,threshold) WHERE deleted_at=0;
CREATE TABLE finance_monitor_checks(id TEXT PRIMARY KEY, instrument_id TEXT NOT NULL REFERENCES finance_monitor_instruments(id), trade_date TEXT NOT NULL, slot_at INTEGER NOT NULL, expires_at INTEGER NOT NULL, status TEXT NOT NULL, worker_id TEXT NOT NULL, claim_hash TEXT NOT NULL, claimed_at INTEGER NOT NULL, attempt INTEGER NOT NULL DEFAULT 1, payload BLOB NOT NULL, UNIQUE(instrument_id,trade_date,slot_at));
CREATE TABLE finance_monitor_events(id TEXT PRIMARY KEY, check_id TEXT NOT NULL UNIQUE REFERENCES finance_monitor_checks(id), created_at INTEGER NOT NULL, read_at INTEGER NOT NULL DEFAULT 0, payload BLOB NOT NULL);
CREATE TABLE finance_monitor_event_rules(event_id TEXT NOT NULL REFERENCES finance_monitor_events(id), rule_id TEXT NOT NULL, revision INTEGER NOT NULL, covered_by_rule_id TEXT NOT NULL DEFAULT '', payload BLOB NOT NULL, PRIMARY KEY(event_id,rule_id));
CREATE TABLE finance_notification_deliveries(id TEXT PRIMARY KEY, event_id TEXT NOT NULL REFERENCES finance_monitor_events(id), channel TEXT NOT NULL, status TEXT NOT NULL, attempt INTEGER NOT NULL DEFAULT 0, next_attempt INTEGER NOT NULL DEFAULT 0, lease_at INTEGER NOT NULL DEFAULT 0, worker_id TEXT NOT NULL DEFAULT '', claim_hash TEXT NOT NULL DEFAULT '', payload BLOB NOT NULL, UNIQUE(event_id,channel));
CREATE TABLE finance_monitor_workers(id TEXT PRIMARY KEY, last_seen INTEGER NOT NULL, version TEXT NOT NULL);
CREATE INDEX finance_monitor_events_date ON finance_monitor_events(created_at DESC,id);
CREATE INDEX finance_monitor_delivery_pending ON finance_notification_deliveries(channel,status,next_attempt);
CREATE TABLE finance_monitor_thresholds(instrument_id TEXT NOT NULL REFERENCES finance_monitor_instruments(id),trade_date TEXT NOT NULL,condition TEXT NOT NULL,threshold INTEGER NOT NULL,event_id TEXT NOT NULL REFERENCES finance_monitor_events(id),PRIMARY KEY(instrument_id,trade_date,condition,threshold));
`

type financeInstrument struct {
	ID        string `json:"id"`
	Market    string `json:"market"`
	Symbol    string `json:"symbol"`
	Exchange  string `json:"exchange"`
	Name      string `json:"name"`
	Currency  string `json:"currency"`
	AssetType string `json:"assetType"`
}
type financeRule struct {
	ID            string            `json:"id"`
	Instrument    financeInstrument `json:"instrument"`
	Condition     string            `json:"condition"`
	Price         string            `json:"price"`
	Importance    string            `json:"importance"`
	Frequency     string            `json:"frequency"`
	Enabled       bool              `json:"enabled"`
	Note          string            `json:"note"`
	Revision      int64             `json:"revision"`
	EffectiveFrom string            `json:"effectiveFrom"`
	CompletedAt   int64             `json:"completedAt"`
}
type financeCheck struct {
	ID            string            `json:"id"`
	Instrument    financeInstrument `json:"instrument"`
	TradeDate     string            `json:"tradeDate"`
	ScheduledAt   int64             `json:"scheduledAt"`
	ClaimedAt     int64             `json:"claimedAt"`
	FinishedAt    int64             `json:"finishedAt"`
	Status        string            `json:"status"`
	ExpiresAt     int64             `json:"expiresAt"`
	Price         string            `json:"price"`
	PreviousClose string            `json:"previousClose"`
	ChangePercent string            `json:"changePercent"`
	QuoteKind     string            `json:"quoteKind"`
	Source        string            `json:"source"`
	SourceTime    string            `json:"sourceTime"`
	Error         string            `json:"error"`
	Rules         []financeRule     `json:"rules"`
	Attempt       int               `json:"attempt"`
	ClaimToken    string            `json:"claimToken,omitempty"`
}
type financeHit struct {
	Rule    financeRule   `json:"rule"`
	Covered []financeRule `json:"covered"`
}
type financeEvent struct {
	ID            string            `json:"id"`
	CheckID       string            `json:"checkId"`
	Instrument    financeInstrument `json:"instrument"`
	TradeDate     string            `json:"tradeDate"`
	Price         string            `json:"price"`
	PreviousClose string            `json:"previousClose"`
	ChangePercent string            `json:"changePercent"`
	QuoteKind     string            `json:"quoteKind"`
	SourceTime    string            `json:"sourceTime"`
	Importance    string            `json:"importance"`
	Title         string            `json:"title"`
	Body          string            `json:"body"`
	CreatedAt     int64             `json:"createdAt"`
	ReadAt        int64             `json:"readAt"`
	Hits          []financeHit      `json:"hits"`
	Deliveries    []financeDelivery `json:"deliveries"`
}
type financeDelivery struct {
	ID         string        `json:"id"`
	EventID    string        `json:"eventId"`
	Channel    string        `json:"channel"`
	Status     string        `json:"status"`
	Attempt    int           `json:"attempt"`
	UpdatedAt  int64         `json:"updatedAt"`
	Error      string        `json:"error"`
	ClaimToken string        `json:"claimToken,omitempty"`
	Event      *financeEvent `json:"event,omitempty"`
}
type financeMonitorStore struct {
	db         *sql.DB
	aead       cipher.AEAD
	mu         sync.Mutex
	stop       chan struct{}
	done       chan struct{}
	closeOnce  sync.Once
	closeError error
	now        func() time.Time
}

func (f *financeMonitorStore) close() error {
	f.closeOnce.Do(func() { close(f.stop); <-f.done; f.closeError = f.db.Close() })
	return f.closeError
}

func openFinanceMonitor(path string, aead cipher.AEAD) (*financeMonitorStore, error) {
	if path != "" && path != ":memory:" {
		path += ".finance.sqlite"
	} else {
		path = ":memory:"
	}
	db, err := sql.Open("sqlite", path)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(1)
	f := &financeMonitorStore{db: db, aead: aead, stop: make(chan struct{}), done: make(chan struct{}), now: time.Now}
	if _, err = db.Exec(`PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON; PRAGMA busy_timeout=5000`); err == nil {
		err = f.migrateOpeningChecks()
	}
	if err == nil {
		err = dbschema.InitializeVersion(db, financeMonitorSchemaVersion, func(tx *sql.Tx) error { _, e := tx.Exec(financeMonitorSchema); return e })
	}
	if err != nil {
		db.Close()
		return nil, err
	}
	return f, nil
}
func (f *financeMonitorStore) seal(key string, value any) ([]byte, error) {
	plain, err := json.Marshal(value)
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, f.aead.NonceSize())
	if _, err = rand.Read(nonce); err != nil {
		return nil, err
	}
	return f.aead.Seal(nonce, nonce, plain, []byte("finance-monitor/v1/"+key)), nil
}
func (f *financeMonitorStore) open(key string, data []byte, value any) error {
	n := f.aead.NonceSize()
	if len(data) < n {
		return errors.New("invalid finance record")
	}
	plain, err := f.aead.Open(nil, data[:n], data[n:], []byte("finance-monitor/v1/"+key))
	if err != nil {
		return err
	}
	return json.Unmarshal(plain, value)
}

var financeDecimal = regexp.MustCompile(`^(0|[1-9][0-9]{0,8})(\.[0-9]{1,6})?$`)

func financePrice(text string) (int64, bool) {
	if !financeDecimal.MatchString(text) {
		return 0, false
	}
	parts := strings.SplitN(text, ".", 2)
	fraction := ""
	if len(parts) == 2 {
		fraction = parts[1]
	}
	value, err := strconv.ParseInt(parts[0]+fraction+strings.Repeat("0", 6-len(fraction)), 10, 64)
	return value, err == nil && value > 0
}
func financeInstrumentID(i financeInstrument) string {
	return "fi_" + digest(i.Market + "\n" + i.Exchange + "\n" + i.Symbol)[:24]
}

var financeSymbol = regexp.MustCompile(`^[A-Z0-9][A-Z0-9._/^:-]{0,39}$`)

func (i *financeInstrument) valid() bool {
	i.Symbol = strings.ToUpper(strings.TrimSpace(i.Symbol))
	i.Exchange = strings.ToUpper(strings.TrimSpace(i.Exchange))
	i.Name = strings.TrimSpace(i.Name)
	market := calendarMarket(investmentRow{"exchange": i.Exchange, "asset_type": i.AssetType})
	return financeSymbol.MatchString(i.Symbol) && len(i.Name) > 0 && len(i.Name) <= 160 && strings.IndexAny(i.Name, "\r\n") < 0 &&
		market == i.Market && market != "" && ((market == "CN_A" && i.Currency == "CNY") || (market == "US" && i.Currency == "USD") || (market == "HK" && i.Currency == "HKD"))
}
func (f *financeMonitorStore) rules(tx *sql.Tx) ([]financeRule, error) {
	rows, err := tx.Query(`SELECT id,payload FROM finance_monitor_rules WHERE deleted_at=0 ORDER BY instrument_id,threshold,id`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	result := []financeRule{}
	for rows.Next() {
		var id string
		var data []byte
		var r financeRule
		if err = rows.Scan(&id, &data); err != nil {
			return nil, err
		}
		if err = f.open(id, data, &r); err != nil {
			return nil, err
		}
		result = append(result, r)
	}
	return result, rows.Err()
}
func (f *financeMonitorStore) putRule(tx *sql.Tx, r financeRule) error {
	data, err := f.seal(r.ID, r)
	if err != nil {
		return err
	}
	price, _ := financePrice(r.Price)
	_, err = tx.Exec(`INSERT INTO finance_monitor_rules(id,instrument_id,enabled,condition,threshold,payload) VALUES(?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET enabled=excluded.enabled,condition=excluded.condition,threshold=excluded.threshold,payload=excluded.payload`, r.ID, r.Instrument.ID, r.Enabled, r.Condition, price, data)
	return err
}
func financeSelect(rules []financeRule, price, previous int64) []financeHit {
	hits := []financeHit{}
	for _, condition := range []string{"lt", "gt", "rise", "fall"} {
		matched := []financeRule{}
		selected := -1
		var threshold int64
		for _, r := range rules {
			v, ok := financePrice(r.Price)
			if !ok || !r.Enabled || r.CompletedAt != 0 || r.Condition != condition || !financeMatches(condition, price, previous, v) {
				continue
			}
			matched = append(matched, r)
			if selected < 0 || financeDeeper(condition, v, threshold) {
				selected = len(matched) - 1
				threshold = v
			}
		}
		if selected >= 0 {
			hit := financeHit{Rule: matched[selected], Covered: []financeRule{}}
			for j, r := range matched {
				if j != selected {
					hit.Covered = append(hit.Covered, r)
				}
			}
			hits = append(hits, hit)
		}
	}
	return hits
}
func financeDeeper(condition string, value, prior int64) bool {
	if condition == "lt" {
		return value < prior
	}
	return value > prior
}
func financeMatches(condition string, price, previous, threshold int64) bool {
	if condition == "lt" {
		return price < threshold
	}
	if condition == "gt" {
		return price > threshold
	}
	if previous <= 0 {
		return false
	}
	difference := price - previous
	if condition == "fall" {
		difference = -difference
	}
	if difference <= 0 {
		return false
	}
	left := new(big.Int).Mul(big.NewInt(difference), big.NewInt(100_000_000))
	right := new(big.Int).Mul(big.NewInt(threshold), big.NewInt(previous))
	return left.Cmp(right) > 0
}
func financeChangePercent(price, previous int64) string {
	if previous <= 0 {
		return ""
	}
	value := new(big.Rat).SetFrac(new(big.Int).Mul(big.NewInt(price-previous), big.NewInt(100)), big.NewInt(previous)).FloatString(6)
	value = strings.TrimRight(strings.TrimRight(value, "0"), ".")
	if value == "-0" {
		return "0"
	}
	return value
}
func financeRuleSummary(r financeRule) string {
	switch r.Condition {
	case "lt":
		return "价格小于 " + r.Price + " " + r.Instrument.Currency
	case "gt":
		return "价格大于 " + r.Price + " " + r.Instrument.Currency
	case "rise":
		return "当日涨幅超过 " + r.Price + "%"
	default:
		return "当日跌幅超过 " + r.Price + "%"
	}
}
func financeStoreError(err error) string {
	if err == nil {
		return ""
	}
	if strings.Contains(err.Error(), "UNIQUE constraint") {
		return "duplicate_monitor_price"
	}
	return "finance_storage_unavailable"
}
func financeMessage(i financeInstrument, date, price, change string, hits []financeHit) (string, string, string) {
	importance := "normal"
	conditions := []string{}
	for _, h := range hits {
		conditions = append(conditions, financeRuleSummary(h.Rule))
		if h.Rule.Importance == "critical" {
			importance = "critical"
		}
	}
	label := "价格"
	if financeClosingOnly(i) {
		label = "收盘价"
	}
	context := fmt.Sprintf("%s · %s %s %s", date, label, price, i.Currency)
	if change != "" {
		context += " · 当日 " + change + "%"
	}
	return i.Name + "监控告警", context + "，" + strings.Join(conditions, "；"), importance
}
