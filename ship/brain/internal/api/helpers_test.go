package api

import (
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
)

// TestRequireProjectExists exercises the three branches of the helper:
// store error -> 500, project absent -> 404, project present -> true with
// no response written.
func TestRequireProjectExists(t *testing.T) {
	t.Parallel()

	tenantID := uuid.New()
	projectID := uuid.New()
	storeErr := errors.New("boom")

	tests := []struct {
		name        string
		setup       func() *fakeProjectChecker
		wantOK      bool
		wantStatus  int // 0 means "nothing written"
		wantCode    string
		wantMessage string
	}{
		{
			name: "store error returns 500 internal",
			setup: func() *fakeProjectChecker {
				c := newFakeProjectChecker()
				c.existsErr = storeErr
				return c
			},
			wantOK:      false,
			wantStatus:  http.StatusInternalServerError,
			wantCode:    "internal",
			wantMessage: "internal error",
		},
		{
			name: "missing project returns 404 not_found",
			setup: func() *fakeProjectChecker {
				return newFakeProjectChecker()
			},
			wantOK:      false,
			wantStatus:  http.StatusNotFound,
			wantCode:    "not_found",
			wantMessage: "project not found",
		},
		{
			name: "present project returns true with no response",
			setup: func() *fakeProjectChecker {
				c := newFakeProjectChecker()
				c.markExists(tenantID, projectID)
				return c
			},
			wantOK:     true,
			wantStatus: 0,
		},
	}

	for _, tc := range tests {
		t.Run(tc.name, func(t *testing.T) {
			t.Parallel()

			notes := tc.setup()
			rr := httptest.NewRecorder()
			req := httptest.NewRequest(http.MethodGet, "/irrelevant", nil)

			ok := requireProjectExists(rr, req, notes, tenantID, projectID)

			if ok != tc.wantOK {
				t.Fatalf("return: got %v, want %v", ok, tc.wantOK)
			}

			// Pre-flight must always run exactly once with the supplied IDs.
			if got := len(notes.tenantArgs); got != 1 {
				t.Fatalf("ProjectExistsForTenant call count: got %d, want 1", got)
			}
			if notes.tenantArgs[0] != tenantID {
				t.Fatalf("tenant arg: got %s, want %s", notes.tenantArgs[0], tenantID)
			}
			if notes.projectArgs[0] != projectID {
				t.Fatalf("project arg: got %s, want %s", notes.projectArgs[0], projectID)
			}

			if tc.wantOK {
				// Happy path: helper must not touch the response.
				if rr.Code != http.StatusOK {
					// httptest.NewRecorder defaults Code to 200 until
					// WriteHeader is called; any change means the
					// helper wrote a response it shouldn't have.
					t.Fatalf("response code: got %d, want %d (untouched)", rr.Code, http.StatusOK)
				}
				if body := rr.Body.String(); body != "" {
					t.Fatalf("response body: got %q, want empty", body)
				}
				return
			}

			if rr.Code != tc.wantStatus {
				t.Fatalf("response code: got %d, want %d", rr.Code, tc.wantStatus)
			}
			if ct := rr.Header().Get("Content-Type"); ct != "application/json" {
				t.Fatalf("Content-Type: got %q, want application/json", ct)
			}
			var body map[string]string
			if err := json.Unmarshal(rr.Body.Bytes(), &body); err != nil {
				t.Fatalf("decode body: %v (raw=%q)", err, rr.Body.String())
			}
			if body["code"] != tc.wantCode {
				t.Fatalf("error code: got %q, want %q", body["code"], tc.wantCode)
			}
			if body["error"] != tc.wantMessage {
				t.Fatalf("error message: got %q, want %q", body["error"], tc.wantMessage)
			}
		})
	}
}
