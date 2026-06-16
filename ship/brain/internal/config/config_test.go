package config_test

import (
	"context"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"

	. "github.com/collibra/finch/internal/config"
)

// sauce-tkh CONTRACT (RED phase) — pgxpool tunables on Config:
//
//   Field             Env var                       Default
//   ---------------   ----------------------------  --------
//   DBMaxConns        BRAIN_DB_MAX_CONNS            25
//   DBMaxConnLifetime BRAIN_DB_MAX_CONN_LIFETIME    1h
//   DBMaxConnIdleTime BRAIN_DB_MAX_CONN_IDLE_TIME   30m
//
// Defaults justification:
//   - 25 conns: well above NumCPU on dev/CI machines (no needless throttle),
//     leaves headroom on a 16-core prod box, and stays well under typical
//     Postgres max_connections=100 even with multiple Brain replicas.
//   - 1h lifetime: caps total connection age to play nicely with Postgres
//     idle_in_transaction_session_timeout, k8s pod migrations, PgBouncer cycles.
//   - 30m idle: closes idle conns to free server-side state without thrashing.
//
// Strict parsing: malformed values must produce an error from Load(), naming
// the offending env var. Modeled on the existing parseStrictBool path so a
// typo in BRAIN_DB_MAX_CONN_LIFETIME doesn't silently fall back to 0
// (which would disable the cap entirely — a footgun, not a default).

// TestLoad_AutoMigrate_NonCanonicalBoolReturnsError verifies that parseStrictBool
// rejects values like "YES" that strconv.ParseBool accepts but are ambiguous.
func TestLoad_AutoMigrate_NonCanonicalBoolReturnsError(t *testing.T) {
	// t.Setenv cannot be used with t.Parallel — env mutation requires serial execution.
	t.Setenv("BRAIN_AUTO_MIGRATE", "YES")
	_, err := Load()
	if err == nil {
		t.Fatal("Load: expected error for BRAIN_AUTO_MIGRATE=YES, got nil")
	}
	if !strings.Contains(err.Error(), "BRAIN_AUTO_MIGRATE") {
		t.Errorf("error should mention BRAIN_AUTO_MIGRATE, got: %v", err)
	}
}

func TestLoad_AutoMigrate_TrueEnablesFlag(t *testing.T) {
	t.Setenv("BRAIN_AUTO_MIGRATE", "true")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if !cfg.AutoMigrate {
		t.Fatal("AutoMigrate: got false, want true for BRAIN_AUTO_MIGRATE=true")
	}
}

func TestLoad_AutoMigrate_EmptyDefaultsFalse(t *testing.T) {
	t.Setenv("BRAIN_AUTO_MIGRATE", "")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.AutoMigrate {
		t.Fatal("AutoMigrate: got true, want false for BRAIN_AUTO_MIGRATE=")
	}
}

// TestLoad_LogLevel exercises parseLogLevel via the exported Load path.
func TestLoad_LogLevel(t *testing.T) {
	cases := []struct {
		envVal    string
		wantLevel slog.Level
	}{
		{"debug", slog.LevelDebug},
		{"info", slog.LevelInfo},
		{"warn", slog.LevelWarn},
		{"error", slog.LevelError},
		// Unknown values fall back to Info.
		{"", slog.LevelInfo},
		{"BOGUS", slog.LevelInfo},
	}

	for _, tc := range cases {
		tc := tc
		t.Run(tc.envVal, func(t *testing.T) {
			t.Setenv("FINCH_LOG_LEVEL", tc.envVal)
			cfg, err := Load()
			if err != nil {
				t.Fatalf("Load: %v", err)
			}
			logger := SetupLoggingWithWriter(cfg, io.Discard)
			// The handler's Enabled method reports the configured level.
			// We probe at every standard level to find where the cutoff is.
			wantEnabled := map[slog.Level]bool{
				slog.LevelDebug: tc.wantLevel <= slog.LevelDebug,
				slog.LevelInfo:  tc.wantLevel <= slog.LevelInfo,
				slog.LevelWarn:  tc.wantLevel <= slog.LevelWarn,
				slog.LevelError: tc.wantLevel <= slog.LevelError,
			}
			for lvl, want := range wantEnabled {
				got := logger.Enabled(context.Background(), lvl)
				if got != want {
					t.Errorf("level %s: Enabled(%s)=%v, want %v", tc.envVal, lvl, got, want)
				}
			}
		})
	}
}

// TestLoad_DBMaxConns_Default ensures the new BRAIN_DB_MAX_CONNS env var
// defaults to 25 when unset.
func TestLoad_DBMaxConns_Default(t *testing.T) {
	t.Setenv("BRAIN_DB_MAX_CONNS", "")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.DBMaxConns != 25 {
		t.Errorf("DBMaxConns: got %d, want 25 (default)", cfg.DBMaxConns)
	}
}

// TestLoad_DBMaxConns_Override parses an explicit positive integer.
func TestLoad_DBMaxConns_Override(t *testing.T) {
	t.Setenv("BRAIN_DB_MAX_CONNS", "42")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.DBMaxConns != 42 {
		t.Errorf("DBMaxConns: got %d, want 42", cfg.DBMaxConns)
	}
}

// TestLoad_DBMaxConns_RejectsInvalid covers malformed/negative/zero inputs.
// Zero is rejected because pgxpool.Config.MaxConns must be > 0, and a silent
// fallback to the default would mask an operator typo. The overflow case
// verifies strconv.Atoi rejects values exceeding int range — the cast to
// int32 in server.go is safe for any value that passes this check in
// practice (practical pool sizes are far below int32 max).
func TestLoad_DBMaxConns_RejectsInvalid(t *testing.T) {
	cases := []struct {
		raw          string
		wantFragment string
	}{
		{"0", "must be a positive integer"},
		{"-1", "must be a positive integer"},
		{"abc", "invalid integer"},
		{"1.5", "invalid integer"},
		{"10conns", "invalid integer"},
		// 99999999999999999999 overflows strconv.Atoi on all platforms → "invalid integer"
		{"99999999999999999999", "invalid integer"},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.raw, func(t *testing.T) {
			t.Setenv("BRAIN_DB_MAX_CONNS", tc.raw)
			_, err := Load()
			if err == nil {
				t.Fatalf("Load: expected error for BRAIN_DB_MAX_CONNS=%q, got nil", tc.raw)
			}
			if !strings.Contains(err.Error(), "BRAIN_DB_MAX_CONNS") {
				t.Errorf("error should name BRAIN_DB_MAX_CONNS, got: %v", err)
			}
			if !strings.Contains(err.Error(), tc.wantFragment) {
				t.Errorf("error should contain %q, got: %v", tc.wantFragment, err)
			}
		})
	}
}

// TestLoad_DBMaxConns_RejectsInt32Overflow guards the int32 cast in
// server.Run that converts cfg.DBMaxConns into pgxpool's MaxConns field.
//
// Before this test, parseStrictPositiveInt only checked strconv.Atoi success
// (which uses platform int — 64 bits on supported targets). So
// BRAIN_DB_MAX_CONNS=2147483648 (MaxInt32+1) parses cleanly and then wraps
// to -2147483648 after the int32 cast in server.go. pgxpool/puddle then
// errors at startup with "MaxSize must be >= 1" — a confusing message that
// blames pgxpool rather than the env var the operator set.
//
// Load() must reject any value > math.MaxInt32 with an error that names
// BRAIN_DB_MAX_CONNS so the operator gets a precise, actionable message.
func TestLoad_DBMaxConns_RejectsInt32Overflow(t *testing.T) {
	// math.MaxInt32 + 1 = 2147483648. fits in int64 (Atoi accepts it) but
	// does not fit in int32 (the cast in server.go wraps it negative).
	t.Setenv("BRAIN_DB_MAX_CONNS", "2147483648")
	_, err := Load()
	if err == nil {
		t.Fatal("Load: expected error for BRAIN_DB_MAX_CONNS=2147483648 (MaxInt32+1), got nil")
	}
	if !strings.Contains(err.Error(), "BRAIN_DB_MAX_CONNS") {
		t.Errorf("error should name BRAIN_DB_MAX_CONNS, got: %v", err)
	}
	if !strings.Contains(err.Error(), "must be <= 2147483647") {
		t.Errorf("error should contain \"must be <= 2147483647\", got: %v", err)
	}
}

// TestLoad_DBMaxConns_AcceptsInt32Boundary verifies the upper boundary
// is inclusive: math.MaxInt32 (2147483647) must parse cleanly. A naive
// implementation that uses `>=` instead of `>` would wrongly reject this
// edge case.
//
// 2147483647 is a wildly impractical pool size, but the contract is "values
// that fit in int32 are accepted; values that do not are rejected." The
// boundary case nails down that contract so a future refactor can't drift.
func TestLoad_DBMaxConns_AcceptsInt32Boundary(t *testing.T) {
	t.Setenv("BRAIN_DB_MAX_CONNS", "2147483647")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: unexpected error for BRAIN_DB_MAX_CONNS=2147483647 (MaxInt32): %v", err)
	}
	if cfg.DBMaxConns != 2147483647 {
		t.Errorf("DBMaxConns: got %d, want 2147483647 (MaxInt32)", cfg.DBMaxConns)
	}
}

// TestLoad_DBMaxConnLifetime_Default ensures BRAIN_DB_MAX_CONN_LIFETIME
// defaults to 1h when unset.
func TestLoad_DBMaxConnLifetime_Default(t *testing.T) {
	t.Setenv("BRAIN_DB_MAX_CONN_LIFETIME", "")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.DBMaxConnLifetime != time.Hour {
		t.Errorf("DBMaxConnLifetime: got %v, want %v (default)", cfg.DBMaxConnLifetime, time.Hour)
	}
}

// TestLoad_DBMaxConnLifetime_Override parses standard duration strings.
// Each subtest also sets BRAIN_DB_MAX_CONN_IDLE_TIME to a value <= the
// lifetime under test so the cross-field guard does not interfere with
// what is purely a parsing exercise.
func TestLoad_DBMaxConnLifetime_Override(t *testing.T) {
	cases := []struct {
		raw      string
		want     time.Duration
		idleTime string // must be <= raw to avoid cross-field error
	}{
		{"30m", 30 * time.Minute, "30m"},
		{"2h", 2 * time.Hour, "30m"},
		{"45s", 45 * time.Second, "10s"},
	}
	for _, tc := range cases {
		tc := tc
		t.Run(tc.raw, func(t *testing.T) {
			t.Setenv("BRAIN_DB_MAX_CONN_LIFETIME", tc.raw)
			t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", tc.idleTime)
			cfg, err := Load()
			if err != nil {
				t.Fatalf("Load: %v", err)
			}
			if cfg.DBMaxConnLifetime != tc.want {
				t.Errorf("DBMaxConnLifetime: got %v, want %v", cfg.DBMaxConnLifetime, tc.want)
			}
		})
	}
}

// TestLoad_DBMaxConnLifetime_RejectsInvalid covers malformed and semantically
// invalid durations. Negative values are rejected because a negative
// MaxConnLifetime would silently disable the cap in pgxpool.
func TestLoad_DBMaxConnLifetime_RejectsInvalid(t *testing.T) {
	cases := []string{"forever", "5", "1hour", "1h30", "-1h", "0s"}
	for _, raw := range cases {
		raw := raw
		t.Run(raw, func(t *testing.T) {
			t.Setenv("BRAIN_DB_MAX_CONN_LIFETIME", raw)
			_, err := Load()
			if err == nil {
				t.Fatalf("Load: expected error for BRAIN_DB_MAX_CONN_LIFETIME=%q, got nil", raw)
			}
			if !strings.Contains(err.Error(), "BRAIN_DB_MAX_CONN_LIFETIME") {
				t.Errorf("error should name BRAIN_DB_MAX_CONN_LIFETIME, got: %v", err)
			}
		})
	}
}

// TestLoad_DBMaxConnIdleTime_Default ensures BRAIN_DB_MAX_CONN_IDLE_TIME
// defaults to 30m when unset.
func TestLoad_DBMaxConnIdleTime_Default(t *testing.T) {
	t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", "")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.DBMaxConnIdleTime != 30*time.Minute {
		t.Errorf("DBMaxConnIdleTime: got %v, want %v (default)", cfg.DBMaxConnIdleTime, 30*time.Minute)
	}
}

// TestLoad_DBMaxConnIdleTime_Override parses standard duration strings.
func TestLoad_DBMaxConnIdleTime_Override(t *testing.T) {
	t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", "5m")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: %v", err)
	}
	if cfg.DBMaxConnIdleTime != 5*time.Minute {
		t.Errorf("DBMaxConnIdleTime: got %v, want 5m", cfg.DBMaxConnIdleTime)
	}
}

// TestLoad_DBMaxConnIdleTime_RejectsInvalid covers malformed and semantically
// invalid durations. Negative values are rejected because a negative
// MaxConnIdleTime would silently disable the cap in pgxpool.
func TestLoad_DBMaxConnIdleTime_RejectsInvalid(t *testing.T) {
	cases := []string{"never", "30", "30minutes", "half-hour", "-30m", "0s"}
	for _, raw := range cases {
		raw := raw
		t.Run(raw, func(t *testing.T) {
			t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", raw)
			_, err := Load()
			if err == nil {
				t.Fatalf("Load: expected error for BRAIN_DB_MAX_CONN_IDLE_TIME=%q, got nil", raw)
			}
			if !strings.Contains(err.Error(), "BRAIN_DB_MAX_CONN_IDLE_TIME") {
				t.Errorf("error should name BRAIN_DB_MAX_CONN_IDLE_TIME, got: %v", err)
			}
		})
	}
}

// TestLoad_DBMaxConn_IdleExceedsLifetime guards a cross-field invariant
// between BRAIN_DB_MAX_CONN_IDLE_TIME and BRAIN_DB_MAX_CONN_LIFETIME.
//
// pgxpool evicts a conn whenever EITHER threshold is hit. If idle time is
// configured larger than total lifetime, the lifetime cap will always fire
// first and idle time becomes a no-op — silently. That's a footgun: an
// operator who tuned BRAIN_DB_MAX_CONN_IDLE_TIME=2h thinking it would extend
// idle survival actually got a 1h ceiling and never sees their setting take
// effect. Fail at startup with a message that names BOTH env vars so the
// operator can resolve it directly.
//
// The check fires whenever EITHER env var is set, so a single-var override
// (e.g. BRAIN_DB_MAX_CONN_LIFETIME=10m) that makes the default idle (30m)
// exceed the new lifetime is also caught.
func TestLoad_DBMaxConn_IdleExceedsLifetime(t *testing.T) {
	assertCrossFieldError := func(t *testing.T, err error) {
		t.Helper()
		if err == nil {
			t.Fatal("Load: expected cross-field error, got nil")
		}
		// Operator must see both knobs in the message — they need to know
		// which one to lower vs. raise.
		if !strings.Contains(err.Error(), "BRAIN_DB_MAX_CONN_IDLE_TIME") {
			t.Errorf("error should name BRAIN_DB_MAX_CONN_IDLE_TIME, got: %v", err)
		}
		if !strings.Contains(err.Error(), "BRAIN_DB_MAX_CONN_LIFETIME") {
			t.Errorf("error should name BRAIN_DB_MAX_CONN_LIFETIME, got: %v", err)
		}
	}

	t.Run("both_set_idle_exceeds_lifetime", func(t *testing.T) {
		t.Setenv("BRAIN_DB_MAX_CONN_LIFETIME", "1h")
		t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", "2h")
		_, err := Load()
		assertCrossFieldError(t, err)
	})

	t.Run("only_lifetime_set_below_default_idle", func(t *testing.T) {
		// Operator sets only BRAIN_DB_MAX_CONN_LIFETIME=10m.
		// The default BRAIN_DB_MAX_CONN_IDLE_TIME is 30m, which exceeds 10m —
		// the guard must fire even though BRAIN_DB_MAX_CONN_IDLE_TIME is unset.
		t.Setenv("BRAIN_DB_MAX_CONN_LIFETIME", "10m")
		// Ensure idle is at its default (unset).
		t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", "")
		_, err := Load()
		assertCrossFieldError(t, err)
	})
}

// TestLoad_DBMaxConn_IdleEqualsLifetime verifies the boundary: idle == lifetime
// is acceptable (the eviction predicates fire simultaneously, neither shadows
// the other). A naive `>=` check instead of `>` would wrongly reject this and
// also reject the all-defaults case if defaults ever happened to coincide.
func TestLoad_DBMaxConn_IdleEqualsLifetime(t *testing.T) {
	t.Setenv("BRAIN_DB_MAX_CONN_LIFETIME", "30m")
	t.Setenv("BRAIN_DB_MAX_CONN_IDLE_TIME", "30m")
	cfg, err := Load()
	if err != nil {
		t.Fatalf("Load: unexpected error when idle == lifetime (both 30m): %v", err)
	}
	if cfg.DBMaxConnLifetime != 30*time.Minute {
		t.Errorf("DBMaxConnLifetime: got %v, want 30m", cfg.DBMaxConnLifetime)
	}
	if cfg.DBMaxConnIdleTime != 30*time.Minute {
		t.Errorf("DBMaxConnIdleTime: got %v, want 30m", cfg.DBMaxConnIdleTime)
	}
}

// TestSetupLoggingWithWriter_TextAndJSON verifies that both formats return a
// non-nil logger whose handler is enabled at the configured level.
func TestSetupLoggingWithWriter_TextAndJSON(t *testing.T) {
	t.Parallel()

	for _, format := range []string{"text", "json"} {
		format := format
		t.Run(format, func(t *testing.T) {
			t.Parallel()
			cfg := &Config{LogFormat: format, LogLevel: "info"}
			logger := SetupLoggingWithWriter(cfg, io.Discard)
			if logger == nil {
				t.Fatalf("SetupLoggingWithWriter(%q): returned nil logger", format)
			}
			if logger.Handler() == nil {
				t.Fatalf("SetupLoggingWithWriter(%q): Handler() is nil", format)
			}
			if !logger.Enabled(context.Background(), slog.LevelInfo) {
				t.Errorf("SetupLoggingWithWriter(%q): info level not enabled", format)
			}
		})
	}
}
