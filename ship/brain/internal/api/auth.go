package api

import (
	"context"
	"crypto/sha256"
	"crypto/subtle"
	"net/http"
	"strings"
)

// principalKeyType is an unexported type used as the context key for the
// authenticated principal. Using a private struct type prevents external
// packages from fabricating a colliding key (a plain string key would).
type principalKeyType struct{}

// PrincipalKey is the context key under which RequireSharedSecret stores the
// X-Finch-Principal value forwarded by Bird.
var PrincipalKey = principalKeyType{}

// PrincipalFrom returns the principal stored on ctx under PrincipalKey, or
// "" if absent or not a string.
func PrincipalFrom(ctx context.Context) string {
	v, _ := ctx.Value(PrincipalKey).(string)
	return v
}

// RequireSharedSecret returns middleware that enforces a Bearer-token shared
// secret on every request that flows through it.
//
// On success, it forwards the X-Finch-Principal header (or "") into the
// request context under PrincipalKey.
//
// If secret is "", the middleware fails closed on every request — Brain has
// no other auth and must never serve unauthenticated traffic.
func RequireSharedSecret(secret string) func(http.Handler) http.Handler {
	return func(next http.Handler) http.Handler {
		return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			// Fail closed on misconfiguration.
			if secret == "" {
				RespondError(w, http.StatusUnauthorized, "invalid token", "unauthorized")
				return
			}

			authz := r.Header.Get("Authorization")
			if authz == "" {
				RespondError(w, http.StatusUnauthorized, "missing authorization", "unauthorized")
				return
			}

			// Split scheme + token. "Bearer" with no space (no token at all)
			// is an invalid scheme; "Bearer " with empty token is invalid token.
			idx := strings.IndexByte(authz, ' ')
			if idx < 0 {
				RespondError(w, http.StatusUnauthorized, "invalid scheme", "unauthorized")
				return
			}
			scheme := authz[:idx]
			token := authz[idx+1:]

			if !strings.EqualFold(scheme, "Bearer") {
				RespondError(w, http.StatusUnauthorized, "invalid scheme", "unauthorized")
				return
			}
			if token == "" {
				RespondError(w, http.StatusUnauthorized, "invalid token", "unauthorized")
				return
			}

			// Constant-time compare. subtle.ConstantTimeCompare requires
			// equal-length inputs to be meaningful, so hash both with
			// SHA-256 (fixed size) before comparing. This avoids leaking
			// the secret length and equalizes the compare-path cost
			// regardless of how the supplied token differs.
			gotHash := sha256.Sum256([]byte(token))
			wantHash := sha256.Sum256([]byte(secret))
			if subtle.ConstantTimeCompare(gotHash[:], wantHash[:]) != 1 {
				RespondError(w, http.StatusUnauthorized, "invalid token", "unauthorized")
				return
			}

			principal := r.Header.Get("X-Finch-Principal")
			ctx := context.WithValue(r.Context(), PrincipalKey, principal)
			next.ServeHTTP(w, r.WithContext(ctx))
		})
	}
}
