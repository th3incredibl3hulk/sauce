package api

import (
	"log/slog"
	"net/http"
	"time"

	"github.com/go-chi/chi/v5/middleware"
)

// RequestIDHeader echoes the chi request-id from context into the response's
// X-Request-ID header so clients (and Bird, which forwards X-Request-ID on
// inbound requests) can correlate a response to a log line.
//
// Use after chi's middleware.RequestID so GetReqID returns a value.
func RequestIDHeader(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if id := middleware.GetReqID(r.Context()); id != "" {
			w.Header().Set("X-Request-ID", id)
		}
		next.ServeHTTP(w, r)
	})
}

// TenantHeader echoes the resolved tenant UUID from context into the
// X-Finch-Resolved-Tenant response header so Bird can confirm which tenant
// the Brain authorized the request against.
//
// Use after RequireTenant so TenantFrom returns a value.
func TenantHeader(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if tenant, ok := TenantFrom(r.Context()); ok {
			w.Header().Set("X-Finch-Resolved-Tenant", tenant.String())
		}
		next.ServeHTTP(w, r)
	})
}

// RequestLogger logs method/path/status/duration via slog, tagged with the
// chi RequestID from context so log lines correlate across the request.
//
// Use after chi's middleware.RequestID so GetReqID returns a value.
func RequestLogger(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		start := time.Now()
		ww := middleware.NewWrapResponseWriter(w, r.ProtoMajor)
		next.ServeHTTP(ww, r)
		slog.Default().Info("request",
			"request_id", middleware.GetReqID(r.Context()),
			"method", r.Method,
			"path", r.URL.Path,
			"status", ww.Status(),
			"bytes", ww.BytesWritten(),
			"duration", time.Since(start).String(),
		)
	})
}
