package server

import "math/big"

func validCostAdjustment(row investmentRow) bool {
	quantity, qok := new(big.Rat).SetString(row["quantity"])
	price, pok := new(big.Rat).SetString(row["unit_price"])
	limit := big.NewRat(1_000_000_000_000, 1)
	if !qok || !pok || row["asset_id"] == "" || quantity.Sign() != 0 ||
		new(big.Rat).Abs(price).Cmp(limit) > 0 {
		return false
	}
	// Costs may be negative, but source values must retain four-decimal precision.
	if !new(big.Rat).Mul(price, big.NewRat(10_000, 1)).IsInt() {
		return false
	}
	return (row["amount"] == "" || row["amount"] == "0") && row["fee"] == "" &&
		row["settled_amount"] == "" && row["transfer_id"] == "" && row["transfer_account_id"] == ""
}
