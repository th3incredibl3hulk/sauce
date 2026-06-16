package api

import (
	"context"
	"net/http"

	"github.com/google/uuid"
)

// tenantKeyType is an unexported type used as the context key for the
// per-request tenant. Using a private struct type prevents external packages
// from fabricating a colliding key (a plain string key would).
type tenantKeyType struct{}

// TenantKey is the context key under which RequireTenant stores the parsed
// X-Finch-Tenant header value (a uuid.UUID minted by Bird).
var TenantKey = tenantKeyType{}

// TenantFrom returns the tenant UUID stored on ctx under TenantKey, plus a
// boolean indicating whether the value was present and of the expected type.
// Returns (uuid.UUID{}, false) when no tenant is set on the context.
func TenantFrom(ctx context.Context) (uuid.UUID, bool) {
	v, ok := ctx.Value(TenantKey).(uuid.UUID)
	if !ok {
		return uuid.UUID{}, false
	}
	return v, true
}

// RequireTenant is middleware that enforces the X-Finch-Tenant header on
// every request that flows through it. The header must be a parseable,
// non-nil UUID; it is forwarded into the request context under TenantKey.
//
// 400 invalid_request "missing tenant" when the header is absent.
// 400 invalid_request "invalid tenant" when the header is malformed or all-zeros.
//
// Trust boundary: the tenant identity here is set by an unsigned client
// header, trusted only because Bird is the sole caller and authenticates via
// shared secret (RequireSharedSecret). Should the caller set expand beyond
// Bird, or should the shared secret be compromised, this trust collapses —
// any caller could claim any tenant. At that point tenant identity must be
// credential-bound (per-tenant secret, mTLS SAN, or signed JWT) rather than
// a plain header. See §9 of finch-architecture.md:
// "Tenant-credential binding (Phase 2+ trigger)".
func RequireTenant(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		raw := r.Header.Get("X-Finch-Tenant")
		if raw == "" {
			RespondError(w, http.StatusBadRequest, "missing tenant", "invalid_request")
			return
		}
		tid, err := uuid.Parse(raw)
		if err != nil || tid == uuid.Nil {
			RespondError(w, http.StatusBadRequest, "invalid tenant", "invalid_request")
			return
		}
		ctx := context.WithValue(r.Context(), TenantKey, tid)
		next.ServeHTTP(w, r.WithContext(ctx))
	})
}
