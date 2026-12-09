package server

import (
	"errors"
	"net/http"
	"time"
)

const maximumRateBuckets = 4096

var errRateLimited = errors.New("rate_limited")

// Identity budgets are charged only after authentication. Public traffic uses
// a separate bounded pool so arbitrary sources cannot displace session budgets.
func (s *Server) allow(key string, max int, interval time.Duration) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return allowRateBucket(s.limits, key, max, interval, time.Now())
}

func (s *Server) allowSource(r *http.Request, scope string, max int, interval time.Duration) bool {
	key := scope + ":" + s.loginClientIP(r)
	s.mu.Lock()
	defer s.mu.Unlock()
	return allowRateBucket(s.sourceLimits, key, max, interval, time.Now())
}

// Failed-source throttling may skip expensive proof verification for unknown
// credentials. Possession of a live token still permits its own DPoP check,
// even when another client behind the same proxy exhausted the failure budget.
func (s *Server) sourceLimited(r *http.Request, scope string, max int) bool {
	key := scope + ":" + s.loginClientIP(r)
	s.mu.Lock()
	defer s.mu.Unlock()
	b := s.sourceLimits[key]
	return time.Now().Before(b.until) && b.count >= max
}

func allowRateBucket(pool map[string]bucket, key string, max int, interval time.Duration, now time.Time) bool {
	if b, exists := pool[key]; exists && now.Before(b.until) {
		if b.count >= max {
			return false
		}
		b.count++
		pool[key] = b
		return true
	}
	for k, b := range pool {
		if !now.Before(b.until) {
			delete(pool, k)
		}
	}
	// Capacity limits memory, not admission of every unrelated new identity.
	// Evict the entry closest to expiry when all remaining windows are active.
	if len(pool) >= maximumRateBuckets {
		oldest := ""
		var expires time.Time
		for k, b := range pool {
			if oldest == "" || b.until.Before(expires) {
				oldest, expires = k, b.until
			}
		}
		delete(pool, oldest)
	}
	pool[key] = bucket{count: 1, until: now.Add(interval)}
	return true
}

func (s *Server) rejectAuthentication(w http.ResponseWriter, r *http.Request, scope string, max int, code string) {
	if !s.allowSource(r, scope, max, time.Minute) {
		reject(w, http.StatusTooManyRequests, "rate_limited")
		return
	}
	reject(w, http.StatusUnauthorized, code)
}
