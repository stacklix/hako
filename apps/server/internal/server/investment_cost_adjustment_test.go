package server

import (
	"context"
	"testing"
)

func TestCostAdjustmentPersistsWithNoCashMovement(t *testing.T) {
	f := newFixture(t, true)
	input := investmentWrite{Tables: investmentRows{
		"investment_accounts": {{"id": "account", "name": "校准", "currency": "CNY", "account_type": "securities", "sort_order": "0"}},
		"investment_assets":   {{"id": "asset", "name": "ETF", "asset_type": "etf", "symbol": "510300.SH", "quote_currency": "CNY", "settlement_unit": "CNY"}},
		"investment_events":   {{"id": "cost", "account_id": "account", "asset_id": "asset", "event_type": "cost_adjustment", "effective_date": "2026-12-01", "sequence": "0", "quantity": "0", "unit_price": "-1.2345", "amount": "0"}},
	}}
	saved, err := f.s.persistInvestment(context.Background(), f.s.investmentSubject(), input)
	if err != nil {
		t.Fatal(err)
	}
	row := saved.Tables["investment_events"][0]
	if row["quantity"] != "0" || row["unit_price"] != "-1.2345" || row["amount"] != "0" {
		t.Fatalf("reconciliation changed in storage: %v", row)
	}
	input.Tables["investment_assets"][0]["asset_type"] = "crypto"
	input.Generation = saved.Generation
	if _, err := f.s.persistInvestment(context.Background(), f.s.investmentSubject(), input); err == nil {
		t.Fatal("reconciliation accepted a non-stock/ETF/fund asset")
	}
}

func TestCostAdjustmentValidation(t *testing.T) {
	base := investmentRow{"asset_id": "asset", "quantity": "0", "unit_price": "-1.2345", "amount": "0"}
	if !validCostAdjustment(base) {
		t.Fatal("negative cost must be supported")
	}
	for _, change := range []investmentRow{
		{"quantity": "-1"}, {"quantity": "100"}, {"unit_price": "1.23456"}, {"unit_price": "NaN"},
		{"amount": "1"}, {"fee": "1"}, {"settled_amount": "10"}, {"asset_id": ""},
		{"quantity": "1000000000001"}, {"transfer_id": "transfer"},
	} {
		row := investmentRow{}
		for key, value := range base {
			row[key] = value
		}
		for key, value := range change {
			row[key] = value
		}
		if validCostAdjustment(row) {
			t.Fatalf("accepted invalid reconciliation: %v", change)
		}
	}
	base["quantity"], base["unit_price"] = "0", "0"
	if !validCostAdjustment(base) {
		t.Fatal("zero quantity and zero cost must be supported")
	}
}
