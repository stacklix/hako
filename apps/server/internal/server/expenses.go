package server

import (
	"context"
	"database/sql"
	"errors"
	"net/http"
	"regexp"
	"slices"
	"strings"
	"time"
	"unicode/utf8"
)

const expensesPath = "/api/v1/investment/expenses/{month}"

var expenseColorPattern = regexp.MustCompile(`^#[0-9A-Fa-f]{6}$`)

type expenseLabel struct {
	ID    string `json:"id"`
	Name  string `json:"name"`
	Color string `json:"color"`
	Icon  string `json:"icon"`
	Count int    `json:"count"`
}
type expenseEntry struct {
	ID         string   `json:"id"`
	Day        string   `json:"day"`
	Clock      string   `json:"clock"`
	Cents      int64    `json:"cents"`
	CategoryID string   `json:"categoryID"`
	TagIDs     []string `json:"tagIDs"`
	Note       string   `json:"note"`
}
type expenseMonth struct {
	Budget       expenseBudget  `json:"budget"`
	BudgetSource string         `json:"budgetSource,omitempty"`
	Month        string         `json:"month"`
	Revision     int64          `json:"revision"`
	Categories   []expenseLabel `json:"categories"`
	Tags         []expenseLabel `json:"tags"`
	Entries      []expenseEntry `json:"entries"`
}
type expenseMutation struct {
	Budget     *expenseBudgetInput  `json:"budget,omitempty"`
	CreateTags []expenseLabel       `json:"createTags,omitempty"`
	Changes    []expenseEntryChange `json:"changes,omitempty"`
	Categories []expenseLabel       `json:"categories,omitempty"`
	Revision   *int64               `json:"revision"`
	Action     string               `json:"action"`
	Entry      *expenseEntry        `json:"entry,omitempty"`
	Label      *expenseLabel        `json:"label,omitempty"`
	ID         string               `json:"id,omitempty"`
	Target     string               `json:"target,omitempty"`
}

type expenseEntryChange struct {
	Operation string        `json:"operation"`
	ID        string        `json:"id"`
	Entry     *expenseEntry `json:"entry,omitempty"`
}

func validExpenseIcon(icon string) bool {
	return slices.Contains([]string{
		"meal", "transit", "household", "housing", "vehicle", "shopping", "child", "health",
		"study", "software", "game", "vacation", "homecoming", "gift", "work", "parcel",
		"clothing", "drink", "home", "movie", "other", "device", "travel", "sport",
	}, icon)
}

func (l expenseLabel) valid(category bool) bool {
	if !identifier.MatchString(l.ID) || !expenseColorPattern.MatchString(l.Color) || l.Name == "" || l.Name != strings.TrimSpace(l.Name) ||
		utf8.RuneCountInString(l.Name) > 16 || strings.ContainsAny(l.Name, "\r\n\x00") {
		return false
	}
	if category {
		return validExpenseIcon(l.Icon) && l.Name != "未分类"
	}
	return l.Icon == "tag"
}

var errBadExpense = errors.New("invalid_expense")

// Expenses share the investment database, but only the monthly expense API
// writes these tables. Replacing investment positions must not replace expenses.
var expenseLabelsTable = investmentTable{name: "investment_expense_labels", keys: "owner_id id", fields: "kind name icon color"}

var expenseTables = []investmentTable{
	expenseBudgetTable,
	{name: "investment_expense_state", keys: "owner_id", fields: "revision"},
	expenseLabelsTable,
	{name: "investment_expenses", keys: "owner_id id", fields: "day clock cents category note"},
	{name: "investment_expense_tags", keys: "owner_id expense tag"},
}

const expenseLabelsSQL = `CREATE TABLE investment_expense_labels (
        owner_id TEXT NOT NULL, id TEXT NOT NULL, kind TEXT NOT NULL, name TEXT NOT NULL,
        icon TEXT NOT NULL, color TEXT NOT NULL CHECK(length(CAST(color AS BLOB))=7 AND color GLOB '#[A-Fa-f0-9][A-Fa-f0-9][A-Fa-f0-9][A-Fa-f0-9][A-Fa-f0-9][A-Fa-f0-9]'), ` + investmentAuditColumnDefinitions + `,
        PRIMARY KEY(owner_id,id), UNIQUE(owner_id,kind,name COLLATE NOCASE));`

func createExpenseTables(tx *sql.Tx) error {
	_, err := tx.Exec(expenseBudgetSQL + `CREATE TABLE investment_expense_state (
        owner_id TEXT PRIMARY KEY, revision INTEGER NOT NULL,
        ` + investmentAuditColumnDefinitions + `);
    ` + expenseLabelsSQL + `
    CREATE TABLE investment_expenses (
        owner_id TEXT NOT NULL, id TEXT NOT NULL, day TEXT NOT NULL, clock TEXT NOT NULL,
        cents INTEGER NOT NULL CHECK(cents>0), category TEXT NOT NULL, note TEXT NOT NULL,
        ` + investmentAuditColumnDefinitions + `, PRIMARY KEY(owner_id,id));
    CREATE INDEX investment_expenses_day ON investment_expenses(owner_id,day,clock);
    CREATE INDEX investment_expenses_category ON investment_expenses(owner_id,category);
    CREATE TABLE investment_expense_tags (
        owner_id TEXT NOT NULL, expense TEXT NOT NULL, tag TEXT NOT NULL,
        ` + investmentAuditColumnDefinitions + `, PRIMARY KEY(owner_id,expense,tag));
    CREATE INDEX investment_expense_tags_tag ON investment_expense_tags(owner_id,tag);`)
	return err
}

func readExpenses(ctx context.Context, tx *sql.Tx, owner, month string) (expenseMonth, error) {
	m := expenseMonth{Month: month, Categories: []expenseLabel{}, Tags: []expenseLabel{}, Entries: []expenseEntry{}}
	if err := tx.QueryRowContext(ctx, "SELECT revision FROM investment_expense_state WHERE owner_id=?", owner).Scan(&m.Revision); err != nil && !errors.Is(err, sql.ErrNoRows) {
		return m, err
	}
	var err error
	m.Budget, m.BudgetSource, err = readExpenseBudget(ctx, tx, owner, month)
	if err != nil {
		return m, err
	}
	rows, err := tx.QueryContext(ctx, `SELECT id,kind,name,icon,color,CASE kind WHEN 'category' THEN
 (SELECT count(*) FROM investment_expenses WHERE owner_id=l.owner_id AND category=l.id)
 ELSE (SELECT count(*) FROM investment_expense_tags WHERE owner_id=l.owner_id AND tag=l.id) END
 FROM investment_expense_labels l WHERE owner_id=? ORDER BY rowid`, owner)
	if err != nil {
		return m, err
	}
	defer rows.Close()
	for rows.Next() {
		var l expenseLabel
		var kind string
		if err := rows.Scan(&l.ID, &kind, &l.Name, &l.Icon, &l.Color, &l.Count); err != nil {
			return m, err
		}
		if kind == "category" {
			m.Categories = append(m.Categories, l)
		} else {
			m.Tags = append(m.Tags, l)
		}
	}
	if err = rows.Err(); err != nil {
		return m, err
	}
	rows, err = tx.QueryContext(ctx, `SELECT e.id,e.day,e.clock,e.cents,e.category,e.note,t.tag FROM investment_expenses e
 LEFT JOIN investment_expense_tags t ON e.owner_id=t.owner_id AND e.id=t.expense
 WHERE e.owner_id=? AND e.day BETWEEN ? AND ? ORDER BY e.day DESC,e.clock DESC,e.rowid DESC,t.rowid`, owner, month+"-01", month+"-31")
	if err != nil {
		return m, err
	}
	defer rows.Close()
	for rows.Next() {
		var e expenseEntry
		var tag sql.NullString
		if err := rows.Scan(&e.ID, &e.Day, &e.Clock, &e.Cents, &e.CategoryID, &e.Note, &tag); err != nil {
			return m, err
		}
		if len(m.Entries) == 0 || m.Entries[len(m.Entries)-1].ID != e.ID {
			e.TagIDs = []string{}
			m.Entries = append(m.Entries, e)
		}
		if tag.Valid {
			last := &m.Entries[len(m.Entries)-1]
			last.TagIDs = append(last.TagIDs, tag.String)
		}
	}
	return m, rows.Err()
}

func (s *Server) expenseRequest(w http.ResponseWriter, r *http.Request) {
	owner, ok := s.investmentOwner(w, r)
	if !ok {
		return
	}
	month := r.PathValue("month")
	if !validInvestmentDate(month + "-01") {
		reject(w, 400, "invalid_month")
		return
	}
	var in expenseMutation
	write := r.Method == http.MethodPost
	if write && !decode(w, r, &in) {
		return
	}
	ctx := r.Context()
	tx, err := s.investment.BeginTx(ctx, nil)
	if err != nil {
		reject(w, 503, "storage_unavailable")
		return
	}
	defer tx.Rollback()
	if write {
		if in.Revision == nil {
			reject(w, 400, "invalid_expense")
			return
		}
		if *in.Revision == 0 {
			if _, err := tx.ExecContext(ctx, "INSERT INTO investment_expense_state(owner_id,revision) VALUES(?,0) ON CONFLICT DO NOTHING", owner); err != nil {
				reject(w, 503, "storage_unavailable")
				return
			}
		}
		res, err := tx.ExecContext(ctx, "UPDATE investment_expense_state SET revision=revision+1 WHERE owner_id=? AND revision=?", owner, *in.Revision)
		if err != nil {
			reject(w, 503, "storage_unavailable")
			return
		}
		if n, _ := res.RowsAffected(); n != 1 {
			reject(w, 409, "expense_conflict")
			return
		}
		if err = in.apply(tx, owner, month); err != nil {
			if errors.Is(err, errBadExpense) {
				reject(w, 400, "invalid_expense")
			} else {
				reject(w, 503, "storage_unavailable")
			}
			return
		}
	}
	m, err := readExpenses(ctx, tx, owner, month)
	if err != nil || tx.Commit() != nil {
		reject(w, 503, "storage_unavailable")
		return
	}
	respond(w, 200, m)
}

func (in expenseMutation) apply(tx *sql.Tx, owner, month string) error {
	exists := func(id, kind string) error {
		var found bool
		err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM investment_expense_labels WHERE owner_id=? AND id=? AND kind=?)", owner, id, kind).Scan(&found)
		if err != nil {
			return err
		}
		if !found {
			return errBadExpense
		}
		return nil
	}
	remove := func(query string, args ...any) error {
		res, err := tx.Exec(query, args...)
		if err != nil {
			return err
		}
		if n, _ := res.RowsAffected(); n != 1 {
			return errBadExpense
		}
		return nil
	}
	if in.Budget != nil && in.Action != "saveBudget" {
		return errBadExpense
	}
	switch in.Action {
	case "saveBudget":
		return in.Budget.save(tx, owner, month, exists, time.Now())
	case "applyEntries":
		return in.applyEntries(tx, owner)
	case "saveEntry":
		e := in.Entry
		if e == nil || !identifier.MatchString(e.ID) || e.Cents < 1 || e.Cents > 999999999 ||
			!validInvestmentDate(e.Day) || !strings.HasPrefix(e.Day, month+"-") || e.Day < "1900-01-01" ||
			e.Day > time.Now().UTC().Add(8*time.Hour).Format(time.DateOnly) || len(e.Clock) != 8 ||
			utf8.RuneCountInString(e.Note) > 240 || strings.ContainsRune(e.Note, 0) || len(e.TagIDs) > 128 || e.TagIDs == nil {
			return errBadExpense
		}
		if _, err := time.Parse(time.TimeOnly, e.Clock); err != nil {
			return errBadExpense
		}
		if e.CategoryID != "" {
			if err := exists(e.CategoryID, "category"); err != nil {
				return err
			}
		}
		if _, err := tx.Exec(`INSERT INTO investment_expenses(owner_id,id,day,clock,cents,category,note) VALUES(?,?,?,?,?,?,?) ON CONFLICT(owner_id,id) DO UPDATE SET day=excluded.day,
    clock=excluded.clock,cents=excluded.cents,category=excluded.category,note=excluded.note`, owner, e.ID, e.Day, e.Clock, e.Cents, e.CategoryID, e.Note); err != nil {
			return err
		}
		if _, err := tx.Exec("DELETE FROM investment_expense_tags WHERE owner_id=? AND expense=?", owner, e.ID); err != nil {
			return err
		}
		seen := map[string]bool{}
		for _, id := range e.TagIDs {
			if seen[id] {
				return errBadExpense
			}
			seen[id] = true
			if err := exists(id, "tag"); err != nil {
				return err
			}
			if _, err := tx.Exec("INSERT INTO investment_expense_tags(owner_id,expense,tag) VALUES(?,?,?)", owner, e.ID, id); err != nil {
				return err
			}
		}
		return nil
	case "deleteEntry":
		if err := remove("DELETE FROM investment_expenses WHERE owner_id=? AND id=?", owner, in.ID); err != nil {
			return err
		}
		_, err := tx.Exec("DELETE FROM investment_expense_tags WHERE owner_id=? AND expense=?", owner, in.ID)
		return err
	case "addCategories":
		if len(in.Categories) == 0 || len(in.Categories) > 128 {
			return errBadExpense
		}
		for _, l := range in.Categories {
			if !l.valid(true) {
				return errBadExpense
			}
			res, err := tx.Exec(`INSERT INTO investment_expense_labels(owner_id,id,kind,name,icon,color)
				VALUES(?,?,'category',?,?,?) ON CONFLICT DO NOTHING`, owner, l.ID, l.Name, l.Icon, l.Color)
			if err != nil {
				return err
			}
			if n, err := res.RowsAffected(); err != nil {
				return err
			} else if n != 1 {
				return errBadExpense
			}
		}
		return nil
	case "saveCategory", "saveTag":
		l := in.Label
		if l == nil || !l.valid(in.Action == "saveCategory") {
			return errBadExpense
		}
		kind := "tag"
		if in.Action == "saveCategory" {
			kind = "category"
		}
		var dupe bool
		if err := tx.QueryRow(`SELECT EXISTS(SELECT 1 FROM investment_expense_labels WHERE owner_id=? AND
    ((kind=? AND name=? COLLATE NOCASE AND id<>?) OR (kind<>? AND id=?)))`, owner, kind, l.Name, l.ID, kind, l.ID).Scan(&dupe); err != nil {
			return err
		}
		if dupe {
			return errBadExpense
		}
		_, err := tx.Exec(`INSERT INTO investment_expense_labels(owner_id,id,kind,name,icon,color) VALUES(?,?,?,?,?,?) ON CONFLICT(owner_id,id) DO UPDATE SET
   name=excluded.name,icon=excluded.icon,color=excluded.color`, owner, l.ID, kind, l.Name, l.Icon, l.Color)
		return err
	case "deleteCategory":
		if in.ID == "" || in.ID == in.Target {
			return errBadExpense
		}
		if in.Target != "" {
			if err := exists(in.Target, "category"); err != nil {
				return err
			}
		}
		if err := remove("DELETE FROM investment_expense_labels WHERE owner_id=? AND id=? AND kind='category'", owner, in.ID); err != nil {
			return err
		}
		if _, err := tx.Exec("DELETE FROM investment_expense_budgets WHERE owner_id=? AND category=?", owner, in.ID); err != nil {
			return err
		}
		_, err := tx.Exec("UPDATE investment_expenses SET category=? WHERE owner_id=? AND category=?", in.Target, owner, in.ID)
		return err
	case "deleteTag":
		if err := remove("DELETE FROM investment_expense_labels WHERE owner_id=? AND id=? AND kind='tag'", owner, in.ID); err != nil {
			return err
		}
		_, err := tx.Exec("DELETE FROM investment_expense_tags WHERE owner_id=? AND tag=?", owner, in.ID)
		return err
	}
	return errBadExpense
}

// A preview is based on one owner-wide revision. All of its tags and entries
// (including moves between months) must succeed in the request transaction.
func (in expenseMutation) applyEntries(tx *sql.Tx, owner string) error {
	if len(in.Changes) == 0 || len(in.Changes) > 50 || len(in.CreateTags) > 128 {
		return errBadExpense
	}
	unused := make(map[string]bool)
	for _, tag := range in.CreateTags {
		if !tag.valid(false) {
			return errBadExpense
		}
		res, err := tx.Exec(`INSERT INTO investment_expense_labels(owner_id,id,kind,name,icon,color)
			VALUES(?,?,'tag',?,?,?) ON CONFLICT DO NOTHING`, owner, tag.ID, tag.Name, tag.Icon, tag.Color)
		if err != nil {
			return err
		}
		if n, err := res.RowsAffected(); err != nil || n != 1 {
			return errBadExpense
		}
		unused[tag.ID] = true
	}
	seen := make(map[string]bool)
	for _, change := range in.Changes {
		if !identifier.MatchString(change.ID) || seen[change.ID] {
			return errBadExpense
		}
		seen[change.ID] = true
		var exists bool
		if err := tx.QueryRow("SELECT EXISTS(SELECT 1 FROM investment_expenses WHERE owner_id=? AND id=?)", owner, change.ID).Scan(&exists); err != nil {
			return err
		}
		switch change.Operation {
		case "add", "edit":
			e := change.Entry
			if exists != (change.Operation == "edit") || e == nil || e.ID != change.ID || len(e.Day) != len(time.DateOnly) {
				return errBadExpense
			}
			if err := (expenseMutation{Action: "saveEntry", Entry: e}).apply(tx, owner, e.Day[:7]); err != nil {
				return err
			}
			for _, id := range e.TagIDs {
				delete(unused, id)
			}
		case "delete":
			if !exists || change.Entry != nil {
				return errBadExpense
			}
			if err := (expenseMutation{Action: "deleteEntry", ID: change.ID}).apply(tx, owner, ""); err != nil {
				return err
			}
		default:
			return errBadExpense
		}
	}
	if len(unused) != 0 {
		return errBadExpense
	}
	return nil
}
