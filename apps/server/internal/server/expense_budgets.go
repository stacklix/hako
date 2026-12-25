package server

import (
	"context"
	"database/sql"
	"time"
)

// An empty category is the monthly header, including an explicit zero when
// cleared. It stops the previous recurring plan from resurfacing.
var expenseBudgetTable = investmentTable{name: "investment_expense_budgets", keys: "owner_id month category", fields: "cents auto_repeat"}

const expenseBudgetSQL = `CREATE TABLE investment_expense_budgets (
 owner_id TEXT NOT NULL, month TEXT NOT NULL, category TEXT NOT NULL,
 cents INTEGER NOT NULL CHECK(cents BETWEEN 0 AND 999999999),
 auto_repeat INTEGER NOT NULL CHECK(auto_repeat IN (0,1)),
 ` + investmentAuditColumnDefinitions + `,
 PRIMARY KEY(owner_id,month,category),
 CHECK(category='' OR (cents>0 AND auto_repeat=0))); `

type expenseBudget struct {
	Total      int64            `json:"total"`
	Categories map[string]int64 `json:"categories"`
	AutoRepeat bool             `json:"autoRepeat"`
}

// All three fields must be supplied when replacing a plan. A missing
// total or category map must never be interpreted as a request to clear it.
type expenseBudgetInput struct {
	Total      *int64           `json:"total"`
	Categories map[string]int64 `json:"categories"`
	AutoRepeat *bool            `json:"autoRepeat"`
}

func readExpenseBudget(ctx context.Context, tx *sql.Tx, owner, month string) (expenseBudget, string, error) {
	budget := expenseBudget{Categories: map[string]int64{}, AutoRepeat: true}
	rows, err := tx.QueryContext(ctx, `SELECT month,category,cents,auto_repeat FROM investment_expense_budgets
 WHERE owner_id=? AND month=(SELECT max(month) FROM investment_expense_budgets
 WHERE owner_id=? AND month<=? AND category='') ORDER BY category`, owner, owner, month)
	if err != nil {
		return budget, "", err
	}
	defer rows.Close()
	var source string
	for rows.Next() {
		var category string
		var cents int64
		var repeat bool
		if err := rows.Scan(&source, &category, &cents, &repeat); err != nil {
			return budget, "", err
		}
		if category == "" {
			if source != month && !repeat {
				return budget, "", nil
			}
			budget.Total, budget.AutoRepeat = cents, repeat
		} else {
			budget.Categories[category] = cents
		}
	}
	return budget, source, rows.Err()
}

func writeExpenseBudget(tx *sql.Tx, owner, month string, b expenseBudget) error {
	if _, err := tx.Exec(`INSERT INTO investment_expense_budgets(owner_id,month,category,cents,auto_repeat)
 VALUES(?,?,'',?,?) ON CONFLICT(owner_id,month,category) DO UPDATE SET cents=excluded.cents,auto_repeat=excluded.auto_repeat`,
		owner, month, b.Total, b.AutoRepeat); err != nil {
		return err
	}
	if _, err := tx.Exec("DELETE FROM investment_expense_budgets WHERE owner_id=? AND month=? AND category<>''", owner, month); err != nil {
		return err
	}
	for id, amount := range b.Categories {
		if _, err := tx.Exec("INSERT INTO investment_expense_budgets(owner_id,month,category,cents,auto_repeat) VALUES(?,?,?,?,0)", owner, month, id, amount); err != nil {
			return err
		}
	}
	return nil
}

func (in *expenseBudgetInput) save(tx *sql.Tx, owner, month string, exists func(string, string) error, now time.Time) error {
	first, err := time.Parse("2006-01", month)
	today := now.UTC().Add(8 * time.Hour)
	current := today.Format("2006-01")
	start := time.Date(today.Year(), today.Month(), 1, 0, 0, 0, 0, time.UTC)
	if err != nil || month < "1900-01" || first.After(start.AddDate(0, 1, 0)) ||
		in == nil || in.Total == nil || in.AutoRepeat == nil || in.Categories == nil || *in.Total < 0 || *in.Total > 999999999 || len(in.Categories) > 128 {
		return errBadExpense
	}
	for id, n := range in.Categories {
		if !identifier.MatchString(id) || n <= 0 || n > 999999999 {
			return errBadExpense
		}
		if err := exists(id, "category"); err != nil {
			return err
		}
	}
	b := expenseBudget{Total: *in.Total, Categories: in.Categories, AutoRepeat: *in.AutoRepeat}
	if month < current {
		// Editing a past month must not alter any later effective plan.
		following := first.AddDate(0, 1, 0).Format("2006-01")
		old, source, err := readExpenseBudget(context.Background(), tx, owner, following)
		if err != nil {
			return err
		}
		if source != "" && source != following {
			if err := writeExpenseBudget(tx, owner, following, old); err != nil {
				return err
			}
		}
		b.AutoRepeat = false
	}
	return writeExpenseBudget(tx, owner, month, b)
}
