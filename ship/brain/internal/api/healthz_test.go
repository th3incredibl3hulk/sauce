package api

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"testing"
)

func TestHealthz(t *testing.T) {
	t.Parallel()

	srv := httptest.NewServer(NewRouter("test-secret-not-exercised-on-healthz", newFakeStore(), noopNoteStore{}))
	t.Cleanup(srv.Close)

	tests := []struct {
		name     string
		path     string
		wantCode int
	}{
		{"healthz returns ok", "/healthz", http.StatusOK},
		{"unknown route returns 404", "/nope", http.StatusNotFound},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()
			resp, err := newTestClient().Get(srv.URL + tc.path)
			if err != nil {
				t.Fatalf("GET %s: %v", tc.path, err)
			}
			defer resp.Body.Close()
			if resp.StatusCode != tc.wantCode {
				t.Fatalf("status: got %d, want %d", resp.StatusCode, tc.wantCode)
			}
			if tc.path != "/healthz" {
				return
			}
			var body map[string]string
			if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
				t.Fatalf("decode: %v", err)
			}
			if body["status"] != "ok" {
				t.Fatalf("status field: got %q, want %q", body["status"], "ok")
			}
			if got := resp.Header.Get("X-Request-ID"); got == "" {
				t.Fatal("X-Request-ID header missing")
			}
		})
	}
}
