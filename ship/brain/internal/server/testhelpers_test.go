package server_test

import (
	"bytes"
	"sync"
	"time"
)

// testPollInterval balances responsiveness vs CPU spin in test-only sync barriers.
const testPollInterval = 25 * time.Millisecond

// testAutoMigrateDeadline is the maximum time to wait for the "auto-migrate
// complete" log line in tests that exercise server.Run with AutoMigrate=true.
const testAutoMigrateDeadline = 20 * time.Second

// syncBuffer is a thread-safe wrapper around bytes.Buffer used as a concurrent
// slog handler sink in server integration tests. Shared across serve_db_test.go
// and serve_pool_test.go; defined here so neither file depends on the other.
type syncBuffer struct {
	mu  sync.Mutex
	buf bytes.Buffer
}

func (s *syncBuffer) Write(p []byte) (int, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.buf.Write(p)
}

func (s *syncBuffer) String() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.buf.String()
}
