package testdbsupport

import (
	"context"
	"database/sql"
	"fmt"
	"net/url"
	"os"
	"strconv"
	"strings"
	"time"
)

// dbNameMarker is the sentinel word that NewDBName embeds into every
// test-database name, between the prefix and the numeric segments:
//
//	<prefix>_finchtest_<pid>_<unixnano>_<counter>
//
// parseUnixNano requires this exact word at position len(parts)-4 before it
// will age-check a name. Any brain_* DB that lacks the marker in that slot is
// LEFT ALONE by SweepOrphanDBs, regardless of what values appear in the other
// segments. This is the key safety property that keeps developer-local DBs
// (which were created before this marker existed, or by tooling that doesn't
// call NewDBName) from being silently dropped during a TestMain sweep.
//
// The word is lowercase because Postgres folds unquoted identifiers to
// lowercase; keeping it all-lowercase avoids subtle case-mismatch bugs if the
// name is ever passed through an unquoted path.
const dbNameMarker = "finchtest"

// minUnixNanoYear2000 is 2000-01-01T00:00:00Z in nanoseconds since the Unix
// epoch. Names whose embedded unixnano segment falls below this floor are
// treated as unparseable (likely a non-timestamp number that happened to land
// in the right segment), and the safety property "never drop what cannot be
// age-checked" leaves them alone.
const minUnixNanoYear2000 = int64(946684800) * 1_000_000_000

// SweepOrphanDBs drops "brain_*" databases whose embedded unixnano timestamp
// is older than maxAge. Best-effort: returns the count successfully dropped;
// individual drop failures are absorbed and do not abort the sweep.
//
// Names that cannot be parsed for an age (e.g. "brain_no_digits") are LEFT
// ALONE — the safety property is "never drop what cannot be age-checked".
//
// Materialization note: SweepOrphanDBs buffers all matching database names
// into a slice before issuing any DROPs. This is acceptable when called from
// TestMain (a handful of names at most); it is not appropriate for large
// clusters with thousands of databases.
//
// Wall-clock dependency: the age check uses time.Now(). An NTP step-back
// between DB creation and the sweep can cause a recent DB to appear older
// than it is. Recommended maxAge is 24h to absorb normal clock skew.
//
// Admin DSN: the dsn must point at the /postgres admin database. If it points
// elsewhere (e.g. /brain), every DROP will fail with "cannot drop the
// currently open database"; SweepOrphanDBs logs a warning but continues.
//
// Production-cluster safety: SweepOrphanDBs refuses to run unless the DSN
// host is a loopback address (localhost, 127.0.0.1, or ::1; case-insensitive),
// or the environment variable FINCH_TEST_ALLOW_SWEEP=1 is set. This prevents
// accidental destruction of data on shared or staging clusters when
// BRAIN_TEST_ADMIN_URL is misconfigured.
//
// Concurrency: intended to be called from TestMain, before m.Run() starts any
// test goroutines. Calling it while WithFreshDB is mid-creation in another
// goroutine is not safe — but that cannot happen when called from TestMain.
func SweepOrphanDBs(dsn string, maxAge time.Duration) (int, error) {
	u, err := url.Parse(dsn)
	if err != nil {
		return 0, fmt.Errorf("SweepOrphanDBs: invalid DSN: %w", err)
	}
	if err := guardSweepHost(u); err != nil {
		return 0, err
	}

	warnOnNonPostgresPath(u)

	db, err := sql.Open("pgx", dsn)
	if err != nil {
		return 0, fmt.Errorf("SweepOrphanDBs: open: %w", err)
	}
	defer func() { _ = db.Close() }()

	listCtx, listCancel := context.WithTimeout(context.Background(), 30*time.Second)
	defer listCancel()

	rows, err := db.QueryContext(listCtx,
		`SELECT datname FROM pg_database WHERE datname LIKE 'brain_%'`)
	if err != nil {
		return 0, fmt.Errorf("SweepOrphanDBs: list databases: %w", err)
	}

	// Materialize names before closing the cursor so the connection is
	// returned to the pool before the DROP loop begins.
	cutoff := time.Now().Add(-maxAge)
	var names []string
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			_ = rows.Close()
			return 0, fmt.Errorf("SweepOrphanDBs: scan: %w", err)
		}
		names = append(names, name)
	}
	if err := rows.Close(); err != nil {
		return 0, fmt.Errorf("SweepOrphanDBs: rows close: %w", err)
	}
	if err := rows.Err(); err != nil {
		return 0, fmt.Errorf("SweepOrphanDBs: rows: %w", err)
	}

	dropped := 0
	for _, name := range names {
		ns, ok := parseUnixNano(name)
		if !ok {
			// Cannot age-check — leave alone (safety property).
			continue
		}
		if time.Unix(0, ns).After(cutoff) {
			// Recent enough — leave alone.
			continue
		}
		// Use manual quoting with double-quote escaping (pgx identifier safety).
		quotedName := `"` + strings.ReplaceAll(name, `"`, `""`) + `"`
		dropCtx, dropCancel := context.WithTimeout(context.Background(), 30*time.Second)
		_, dropErr := db.ExecContext(dropCtx,
			fmt.Sprintf(`DROP DATABASE %s`, quotedName))
		dropCancel()
		if dropErr != nil {
			// Best-effort: log and continue past per-DB drop failures.
			fmt.Fprintf(os.Stderr, "testdbsupport: drop %q failed: %v\n", name, dropErr)
			continue
		}
		dropped++
	}
	return dropped, nil
}

// guardSweepHost enforces the production-cluster safety check. It returns an
// error unless the DSN host is a loopback address or FINCH_TEST_ALLOW_SWEEP=1.
// The host comparison is case-insensitive; IPv6 loopback (::1) is accepted in
// addition to localhost and 127.0.0.1.
func guardSweepHost(u *url.URL) error {
	if os.Getenv("FINCH_TEST_ALLOW_SWEEP") == "1" {
		return nil
	}
	host := strings.ToLower(u.Hostname()) // strips port; case-insensitive
	if host == "localhost" || host == "127.0.0.1" || host == "::1" {
		return nil
	}
	return fmt.Errorf(
		"SweepOrphanDBs: refusing to sweep against non-loopback host %q; "+
			"set FINCH_TEST_ALLOW_SWEEP=1 to allow sweeping on non-loopback clusters",
		host,
	)
}

// warnOnNonPostgresPath logs a warning if the DSN does not point at /postgres.
// Every DROP issued against the currently-open database will fail with
// "cannot drop the currently open database"; the sweep will absorb those
// errors per its best-effort contract, but the warning helps diagnosis.
func warnOnNonPostgresPath(u *url.URL) {
	if u.Path != "/postgres" && u.Path != "" {
		fmt.Fprintf(os.Stderr,
			"testdbsupport: SweepOrphanDBs: admin DSN path is %q, recommend /postgres to avoid DROP failures\n",
			u.Path,
		)
	}
}

// parseUnixNano extracts the unixnano segment from a name produced by
// NewDBName. The expected tail layout (parsing from the right) is:
//
//	index:  len-4        len-3  len-2     len-1
//	value:  dbNameMarker pid    unixnano  counter
//
// The function requires at least 5 parts (the prefix may contain underscores,
// so parsing is anchored to the tail). It returns (ns, true) on success,
// (0, false) if the name doesn't have the expected shape.
//
// The marker check is the key safety gate: names that lack dbNameMarker at
// position len-4 are LEFT ALONE, regardless of what appears in the unixnano
// slot. This prevents the sweep from age-checking developer-local brain_* DBs
// whose shape might otherwise match the legacy "<prefix>_<pid>_<unixnano>_<counter>"
// format (see TestSweepOrphanDBs_LeavesNonMarkerBrainDBs).
func parseUnixNano(name string) (int64, bool) {
	parts := strings.Split(name, "_")
	// Need at least 5 parts: prefix, marker, pid, unixnano, counter.
	// The prefix itself may contain underscores (e.g. "brain_sweep_old_test")
	// so we parse from the tail.
	if len(parts) < 5 {
		return 0, false
	}
	// The marker must be the 4th-to-last segment (see dbNameMarker above).
	if parts[len(parts)-4] != dbNameMarker {
		return 0, false
	}
	// The unixnano is the 2nd-to-last segment (index len-2).
	nanoStr := parts[len(parts)-2]
	ns, err := strconv.ParseInt(nanoStr, 10, 64)
	if err != nil {
		return 0, false
	}
	// Sanity-check: unixnano must be a plausible timestamp (after year 2000).
	if ns < minUnixNanoYear2000 {
		return 0, false
	}
	return ns, true
}
