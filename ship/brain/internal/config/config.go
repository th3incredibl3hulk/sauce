// Package config loads Brain runtime configuration from FINCH_* and
// BIRD_BRAIN_* environment variables via viper.
package config

import (
	"fmt"
	"io"
	"log/slog"
	"math"
	"os"
	"strconv"
	"strings"
	"time"

	"github.com/spf13/viper"
)

// Defaults — keep these in sync with ship/.envrc.example.
const (
	// DefaultAddr binds to loopback. NEVER change this to 0.0.0.0.
	// The Brain is internal-only; Bird (Rails) is the sole external surface.
	// See finch-architecture.md §1.1, §6.3.
	DefaultAddr        = "127.0.0.1:8080"
	DefaultDatabaseURL = "postgres://finch:finch@localhost:5432/brain?sslmode=disable"
	DefaultEmbedURL    = "http://127.0.0.1:8081"

	// DefaultDBMaxConns is the default maximum number of connections in the pool.
	// 25 is well above NumCPU on dev/CI machines, leaves headroom on a 16-core
	// prod box, and stays well under typical Postgres max_connections=100 even
	// with multiple Brain replicas.
	DefaultDBMaxConns = 25

	// DefaultDBMaxConnLifetime caps total connection age to play nicely with
	// Postgres idle_in_transaction_session_timeout, k8s pod migrations, and
	// PgBouncer cycles.
	DefaultDBMaxConnLifetime = 1 * time.Hour

	// DefaultDBMaxConnIdleTime closes idle connections to free server-side state
	// without thrashing.
	DefaultDBMaxConnIdleTime = 30 * time.Minute
)

// Config holds Brain runtime configuration.
type Config struct {
	// Addr is the HTTP listen address. Default: 127.0.0.1:8080 (loopback).
	Addr string

	// DatabaseURL is the Postgres connection string used by serve and migrate.
	DatabaseURL string

	// AutoMigrate controls whether `brain serve` runs goose MigrateUp before
	// starting the HTTP listener. Default: false.
	//
	// Rationale: in production, multiple Brain replicas race at startup. Running
	// migrations automatically in every replica risks concurrent goose runs on
	// the same database. The safe production path is `brain migrate up` as a
	// pre-deploy job (e.g., a Kubernetes init container or a CI step). Set
	// BRAIN_AUTO_MIGRATE=true only in dev/single-replica environments where the
	// race cannot occur, or when you know the deployment is serial.
	AutoMigrate bool

	// BirdBrainSharedSecret authenticates requests from Bird. Read here for
	// future middleware; presence is NOT enforced at startup in this scaffold.
	BirdBrainSharedSecret string

	// LogFormat is "json" (default) or "text".
	LogFormat string
	// LogLevel is "debug", "info" (default), "warn", or "error".
	LogLevel string

	// DBMaxConns is the maximum number of connections in the pgxpool pool.
	// Default: 25. Env: BRAIN_DB_MAX_CONNS.
	DBMaxConns int

	// DBMaxConnLifetime is the maximum lifetime of a pool connection.
	// Default: 1h. Env: BRAIN_DB_MAX_CONN_LIFETIME.
	DBMaxConnLifetime time.Duration

	// DBMaxConnIdleTime is the maximum idle time of a pool connection.
	// Default: 30m. Env: BRAIN_DB_MAX_CONN_IDLE_TIME.
	DBMaxConnIdleTime time.Duration

	// AnthropicAPIKey is the API key for distill overlay extraction.
	// Empty means overlay extraction is disabled. Env: ANTHROPIC_API_KEY.
	AnthropicAPIKey string

	// EmbedURL is the base URL of the embedding sidecar (sentence-transformers).
	// Empty means embedding is disabled. Env: BRAIN_EMBED_URL.
	EmbedURL string
}

// Load reads configuration from the process environment.
//
// Env vars (caller-prefixed per ADR-002 §4 and ADR-003):
//   - FINCH_BRAIN_ADDR             (default 127.0.0.1:8080)
//   - BRAIN_DATABASE_URL           (default postgres://finch:finch@localhost:5432/brain?sslmode=disable)
//   - BRAIN_AUTO_MIGRATE           (default false; see Config.AutoMigrate)
//   - BIRD_BRAIN_SHARED_SECRET     (no default; not required at scaffold stage)
//   - FINCH_LOG_FORMAT             (default json)
//   - FINCH_LOG_LEVEL              (default info)
//   - BRAIN_DB_MAX_CONNS           (default 25; must be a positive integer)
//   - BRAIN_DB_MAX_CONN_LIFETIME   (default 1h; must be a valid Go duration string)
//   - BRAIN_DB_MAX_CONN_IDLE_TIME  (default 30m; must be a valid Go duration string)
func Load() (*Config, error) {
	v := viper.New()
	v.AutomaticEnv()
	v.SetEnvKeyReplacer(strings.NewReplacer(".", "_"))

	_ = v.BindEnv("addr", "FINCH_BRAIN_ADDR")
	_ = v.BindEnv("database_url", "BRAIN_DATABASE_URL")
	_ = v.BindEnv("auto_migrate", "BRAIN_AUTO_MIGRATE")
	_ = v.BindEnv("log_format", "FINCH_LOG_FORMAT")
	_ = v.BindEnv("log_level", "FINCH_LOG_LEVEL")
	_ = v.BindEnv("bird_brain_shared_secret", "BIRD_BRAIN_SHARED_SECRET")
	_ = v.BindEnv("anthropic_api_key", "ANTHROPIC_API_KEY")
	_ = v.BindEnv("embed_url", "BRAIN_EMBED_URL")
	// The three DB tunable env vars are read via os.Getenv rather than
	// v.GetString below because viper returns "" for an explicitly-set empty
	// env var — indistinguishable from "not set" — causing SetDefault to
	// never win. We keep BindEnv for completeness (e.g. future viper callers)
	// but handle defaults ourselves in the os.Getenv branches below.
	_ = v.BindEnv("db_max_conns", "BRAIN_DB_MAX_CONNS")
	_ = v.BindEnv("db_max_conn_lifetime", "BRAIN_DB_MAX_CONN_LIFETIME")
	_ = v.BindEnv("db_max_conn_idle_time", "BRAIN_DB_MAX_CONN_IDLE_TIME")

	v.SetDefault("addr", DefaultAddr)
	v.SetDefault("database_url", DefaultDatabaseURL)
	v.SetDefault("embed_url", DefaultEmbedURL)
	v.SetDefault("auto_migrate", false)
	v.SetDefault("log_format", "json")
	v.SetDefault("log_level", "info")

	// viper.GetBool silently coerces malformed strings (e.g. "YES", "1.0",
	// "maybe") to false, which would let a typo silently disable migrations.
	// Parse strictly so the operator gets a startup error instead.
	autoMigrate, err := parseStrictBool(v.GetString("auto_migrate"))
	if err != nil {
		return nil, fmt.Errorf("BRAIN_AUTO_MIGRATE: %w", err)
	}

	rawDBMaxConns := os.Getenv("BRAIN_DB_MAX_CONNS")
	dbMaxConns, err := parseEnvOrDefault("BRAIN_DB_MAX_CONNS", rawDBMaxConns, DefaultDBMaxConns, parseStrictPositiveInt)
	if err != nil {
		return nil, err
	}

	rawDBMaxConnLifetime := os.Getenv("BRAIN_DB_MAX_CONN_LIFETIME")
	dbMaxConnLifetime, err := parseEnvOrDefault("BRAIN_DB_MAX_CONN_LIFETIME", rawDBMaxConnLifetime, DefaultDBMaxConnLifetime, parseStrictDuration)
	if err != nil {
		return nil, err
	}

	rawDBMaxConnIdleTime := os.Getenv("BRAIN_DB_MAX_CONN_IDLE_TIME")
	dbMaxConnIdleTime, err := parseEnvOrDefault("BRAIN_DB_MAX_CONN_IDLE_TIME", rawDBMaxConnIdleTime, DefaultDBMaxConnIdleTime, parseStrictDuration)
	if err != nil {
		return nil, err
	}

	// Cross-field invariant: idle time must not exceed lifetime whenever EITHER
	// env var is explicitly set. If idle > lifetime, pgxpool's lifetime eviction
	// always fires first and idle time becomes a silent no-op — a footgun for
	// operators who tune BRAIN_DB_MAX_CONN_IDLE_TIME thinking it extends
	// connection survival, or who lower BRAIN_DB_MAX_CONN_LIFETIME below the
	// 30m default idle. Comparing the resolved (default-or-env) values catches
	// both cases.
	if rawDBMaxConnLifetime != "" || rawDBMaxConnIdleTime != "" {
		if dbMaxConnIdleTime > dbMaxConnLifetime {
			return nil, fmt.Errorf(
				"BRAIN_DB_MAX_CONN_IDLE_TIME (%s) must be <= BRAIN_DB_MAX_CONN_LIFETIME (%s); idle eviction is defeated when idle exceeds lifetime",
				dbMaxConnIdleTime, dbMaxConnLifetime,
			)
		}
	}

	return &Config{
		Addr:                  v.GetString("addr"),
		DatabaseURL:           v.GetString("database_url"),
		AutoMigrate:           autoMigrate,
		BirdBrainSharedSecret: v.GetString("bird_brain_shared_secret"),
		LogFormat:             v.GetString("log_format"),
		LogLevel:              v.GetString("log_level"),
		DBMaxConns:            dbMaxConns,
		DBMaxConnLifetime:     dbMaxConnLifetime,
		DBMaxConnIdleTime:     dbMaxConnIdleTime,
		AnthropicAPIKey:       v.GetString("anthropic_api_key"),
		EmbedURL:              v.GetString("embed_url"),
	}, nil
}

// SetupLogging returns an slog.Logger configured per cfg, writing to stderr.
func SetupLogging(cfg *Config) *slog.Logger {
	return SetupLoggingWithWriter(cfg, os.Stderr)
}

// SetupLoggingWithWriter returns an slog.Logger writing to w.
func SetupLoggingWithWriter(cfg *Config, w io.Writer) *slog.Logger {
	opts := &slog.HandlerOptions{Level: parseLogLevel(cfg.LogLevel)}
	var h slog.Handler
	if cfg.LogFormat == "text" {
		h = slog.NewTextHandler(w, opts)
	} else {
		h = slog.NewJSONHandler(w, opts)
	}
	return slog.New(h)
}

// parseStrictBool accepts only canonical strconv-parseable boolean forms
// ("", "true", "false", "1", "0", "t", "f", "TRUE", "FALSE", and other
// strconv.ParseBool inputs). Empty string returns the zero value (false).
func parseStrictBool(s string) (bool, error) {
	if s == "" {
		return false, nil
	}
	b, err := strconv.ParseBool(s)
	if err != nil {
		return false, fmt.Errorf("invalid bool %q: must be true/false/1/0", s)
	}
	return b, nil
}

// parseStrictPositiveInt parses s as a positive integer in the range [1, math.MaxInt32].
// Empty string is not allowed (the caller supplies a default before calling).
// Returns a differentiated error for non-integer input, zero/negative values, or
// values exceeding MaxInt32 so a misconfigured env var is caught at startup rather
// than silently disabling or wrapping the connection cap.
func parseStrictPositiveInt(s string) (int, error) {
	n, err := strconv.Atoi(s)
	if err != nil {
		return 0, fmt.Errorf("invalid integer %q: %w", s, err)
	}
	if n <= 0 {
		return 0, fmt.Errorf("must be a positive integer, got %d", n)
	}
	if n > math.MaxInt32 {
		return 0, fmt.Errorf("must be <= 2147483647, got %d", n)
	}
	return n, nil
}

// parseStrictDuration parses s as a positive Go duration string. Negative
// durations are rejected because a negative MaxConnLifetime or
// MaxConnIdleTime is semantically invalid for pgxpool and would silently
// disable the cap. The caller must not pass an empty string — supply a
// default before calling.
func parseStrictDuration(s string) (time.Duration, error) {
	d, err := time.ParseDuration(s)
	if err != nil {
		return 0, fmt.Errorf("invalid duration %q: must be a valid Go duration string (e.g. \"1h\", \"30m\")", s)
	}
	if d <= 0 {
		return 0, fmt.Errorf("invalid duration %q: must be a positive duration", s)
	}
	return d, nil
}

// parseEnvOrDefault returns parser(raw) when raw != "", else returns defaultValue.
// Errors from parser are wrapped with the env var name so the operator sees which
// knob is misconfigured.
func parseEnvOrDefault[T any](envVarName, raw string, defaultValue T, parser func(string) (T, error)) (T, error) {
	if raw == "" {
		return defaultValue, nil
	}
	v, err := parser(raw)
	if err != nil {
		var zero T
		return zero, fmt.Errorf("%s: %w", envVarName, err)
	}
	return v, nil
}

func parseLogLevel(s string) slog.Level {
	switch strings.ToLower(s) {
	case "debug":
		return slog.LevelDebug
	case "warn":
		return slog.LevelWarn
	case "error":
		return slog.LevelError
	default:
		return slog.LevelInfo
	}
}
