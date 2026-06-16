# Brain Test Patterns

Patterns observed in existing Brain tests. Follow these in new tests.

## HTTP handler tests via httptest.NewServer
- File: `internal/api/healthz_test.go`
- Description: Spin up a real test server against the actual chi router, then make real `http.Get` calls. Catches routing and middleware bugs that direct handler invocation would miss.
- Key elements:
  - `srv := httptest.NewServer(NewRouter())`
  - `t.Cleanup(srv.Close)`
  - Real `http.Get(srv.URL + tc.path)` requests
  - Assertions on status code, body JSON, AND headers (e.g. `X-Request-ID`)

## Table-driven with parallel subtests
- File: `internal/api/healthz_test.go`
- Description: Each test case is a struct row; iterate with `t.Run(tc.name, ...)` and call `t.Parallel()` inside.
- Key elements:
  - Outer test calls `t.Parallel()`
  - `tests := []struct{ name string; ... }{ ... }`
  - Subtest also calls `t.Parallel()`
  - Use `t.Fatalf` for setup-related failures, `t.Errorf` for assertion failures (where you want to keep checking other fields)

## Stdlib-only assertions
- File: all tests
- Description: No testify, no gomock. Handcrafted error messages with `got %v, want %v` form.
- Key elements:
  - `if got != want { t.Fatalf("X: got %v, want %v", got, want) }`
  - JSON decoding via `json.NewDecoder(resp.Body).Decode(&body)`
  - Always `defer resp.Body.Close()` after a successful request
