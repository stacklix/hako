package server

import (
	"context"
	"errors"
	"net/http"
	"time"
)

// Application credentials authenticate backend requests; only an administrator can grant access.
func (s *Server) applicationDatabaseQuery(w http.ResponseWriter, r *http.Request) {
	client, ok := s.appClient(w, r)
	if !ok {
		return
	}
	if !client.DatabaseReadEnabled {
		reject(w, 403, "database_read_disabled")
		return
	}
	if !s.allow("app-database:"+client.ID, 30, time.Minute) {
		reject(w, 429, "rate_limited")
		return
	}
	var query struct {
		Operation string `json:"operation"`
		Database  string `json:"database"`
		SQL       string `json:"sql"`
		Limit     int    `json:"limit"`
		Offset    int    `json:"offset"`
	}
	r.Body = http.MaxBytesReader(w, r.Body, 24*1024)
	if !decode(w, r, &query) {
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
	defer cancel()
	if query.Operation == "schema" {
		databases := s.databaseSchemas(ctx)
		if query.Database == "" {
			respond(w, 200, map[string]any{"databases": databases})
			return
		}
		for _, database := range databases {
			if database.ID != query.Database {
				continue
			}
			if database.Status == "disabled" {
				reject(w, 409, "database_unavailable")
				return
			}
			if database.Schema == nil {
				reject(w, 503, "database_unavailable")
				return
			}
			respond(w, 200, map[string]any{"database": database.ID, "schema": database.Schema, "expectedVersion": database.ExpectedVersion})
			return
		}
		reject(w, 404, "database_not_found")
		return
	}
	if query.Operation != "query" {
		reject(w, 400, "invalid_query_operation")
		return
	}
	if query.Database == "" {
		reject(w, 400, "database_required")
		return
	}
	if query.Limit == 0 {
		query.Limit = 100
	}
	result, err := s.queryDatabase(ctx, query.Database, query.SQL, query.Limit, query.Offset)
	if errors.Is(err, errDatabaseNotFound) {
		reject(w, 404, "database_not_found")
		return
	}
	if errors.Is(err, errDatabaseUnavailable) {
		reject(w, 409, "database_unavailable")
		return
	}
	if err != nil {
		message := err.Error()
		if ctx.Err() != nil {
			message = "查询超过 5 秒或已取消，请缩小查询范围。"
		}
		respond(w, 400, map[string]string{"error": "database_query_failed", "message": message})
		return
	}
	respond(w, 200, result)
}
