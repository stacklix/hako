package server

import "testing"

func TestRemovedHTTPProxyRoutes(t *testing.T) {
	f := newFixture(t, true)
	for _, path := range []string{"/ws/proxy/agent", "/ws/proxy/client/PC", "/api/v1/proxy/PC/requests"} {
		method := "GET"
		if path == "/api/v1/proxy/PC/requests" {
			method = "POST"
		}
		status, _ := f.call(method, path, nil, f.tokens.AccessToken)
		if status != 404 {
			t.Fatalf("retired proxy route %s returned %d, want 404", path, status)
		}
	}
}
