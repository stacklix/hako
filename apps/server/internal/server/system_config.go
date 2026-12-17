package server

import (
	"context"
	"errors"
	"net/http"
	"path/filepath"
	"time"

	"hako/server/internal/dbschema"
)

type databaseInfo struct {
	ID              string           `json:"id"`
	Name            string           `json:"name"`
	File            string           `json:"file"`
	Status          string           `json:"status"`
	Schema          *dbschema.Schema `json:"schema,omitempty"`
	ExpectedVersion int              `json:"expectedVersion"`
}

func (s *Server) adminDatabaseSchemas(w http.ResponseWriter, r *http.Request) {
	respond(w, http.StatusOK, map[string]any{"databases": s.databaseSchemas(r.Context())})
}

func (s *Server) databaseSchemas(ctx context.Context) []databaseInfo {
	describe := func(name, file string, schema dbschema.Schema, err error) databaseInfo {
		info := databaseInfo{Name: name, File: filepath.Base(file), Status: "unreadable", ExpectedVersion: dbschema.CurrentVersion}
		if err == nil {
			info.Status = "available"
			info.Schema = &schema
		}
		return info
	}

	mainSchema, err := dbschema.Inspect(ctx, s.store.db)
	main := describe("服务端主库", s.config.Database, mainSchema, err)

	notifications := databaseInfo{Name: "通知网关", File: "notifications.sqlite", Status: "disabled", ExpectedVersion: dbschema.CurrentVersion}
	if s.notifications != nil {
		schema, err := s.notifications.DatabaseSchema(ctx)
		notifications = describe(notifications.Name, notifications.File, schema, err)
	}

	investmentSchema, err := dbschema.Inspect(ctx, s.investment)
	investment := describe("投资记账", "investment.sqlite", investmentSchema, err)
	investment.ExpectedVersion = investmentSchemaVersion
	finance := databaseInfo{Name: "金融数据", File: filepath.Base(s.config.Database) + ".finance.sqlite", Status: "disabled", ExpectedVersion: dbschema.CurrentVersion}
	if s.finance != nil {
		schema, err := dbschema.Inspect(ctx, s.finance.db)
		finance = describe(finance.Name, finance.File, schema, err)
	}
	finance.ExpectedVersion = financeMonitorSchemaVersion
	main.ID, notifications.ID, investment.ID, finance.ID = "main", "notifications", "investment", "finance"
	return []databaseInfo{main, notifications, investment, finance}
}

var errDatabaseNotFound = errors.New("database_not_found")
var errDatabaseUnavailable = errors.New("database_unavailable")

func (s *Server) queryDatabase(ctx context.Context, database, sql string, limit, offset int) (dbschema.QueryResult, error) {
	switch database {
	case "main":
		return dbschema.Query(ctx, s.store.db, sql, limit, offset)
	case "investment":
		return dbschema.Query(ctx, s.investment, sql, limit, offset)
	case "finance":
		if s.finance != nil {
			return dbschema.Query(ctx, s.finance.db, sql, limit, offset)
		}
	case "notifications":
		if s.notifications != nil {
			return s.notifications.DatabaseQuery(ctx, sql, limit, offset)
		}
	default:
		return dbschema.QueryResult{}, errDatabaseNotFound
	}
	return dbschema.QueryResult{}, errDatabaseUnavailable
}

func (s *Server) adminDatabaseQuery(w http.ResponseWriter, r *http.Request) {
	var input struct {
		SQL    string `json:"sql"`
		Limit  int    `json:"limit"`
		Offset int    `json:"offset"`
	}
	if !decode(w, r, &input) {
		return
	}
	if input.Limit == 0 {
		input.Limit = 100
	}
	ctx, cancel := context.WithTimeout(r.Context(), 5*time.Second)
	defer cancel()
	result, err := s.queryDatabase(ctx, r.PathValue("database"), input.SQL, input.Limit, input.Offset)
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
