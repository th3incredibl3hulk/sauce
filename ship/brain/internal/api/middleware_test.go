package api

import (
	"context"
	"net/http"
	"net/http/httptest"
	"testing"

	"github.com/google/uuid"
)

func TestTenantHeader_EchoesResolvedTenant(t *testing.T) {
	t.Parallel()

	tid := uuid.MustParse("11111111-2222-3333-4444-555555555555")

	var nextCalled bool
	next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		nextCalled = true
		w.WriteHeader(http.StatusOK)
	})

	h := TenantHeader(next)

	req := httptest.NewRequest(http.MethodGet, "/whatever", nil)
	ctx := context.WithValue(req.Context(), TenantKey, tid)
	req = req.WithContext(ctx)

	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)

	if !nextCalled {
		t.Fatalf("expected next.ServeHTTP to be called")
	}
	got := rec.Header().Get("X-Finch-Resolved-Tenant")
	if got != tid.String() {
		t.Fatalf("X-Finch-Resolved-Tenant = %q, want %q", got, tid.String())
	}
	if rec.Code != http.StatusOK {
		t.Fatalf("status = %d, want %d", rec.Code, http.StatusOK)
	}
}

func TestTenantHeader_NoTenantInContext(t *testing.T) {
	t.Parallel()

	var nextCalled bool
	next := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		nextCalled = true
		w.WriteHeader(http.StatusOK)
	})

	h := TenantHeader(next)

	req := httptest.NewRequest(http.MethodGet, "/whatever", nil)
	rec := httptest.NewRecorder()
	h.ServeHTTP(rec, req)

	if !nextCalled {
		t.Fatalf("expected next.ServeHTTP to be called even when no tenant in context")
	}
	if got := rec.Header().Get("X-Finch-Resolved-Tenant"); got != "" {
		t.Fatalf("X-Finch-Resolved-Tenant = %q, want empty (header absent)", got)
	}
}
