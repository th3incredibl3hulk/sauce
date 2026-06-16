package api

import (
	"net/http"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
)

// newProjectsTestHarness builds a chi router that mirrors the production
// wire-up in NewRouter: top-level middleware, /healthz unauth, then an
// auth+tenant group with MountProjects inside it. It exists so handler tests
// can exercise the full middleware stack without dragging in *pgxpool.Pool.
func newProjectsTestHarness(secret string, store ProjectStore) http.Handler {
	r := chi.NewRouter()
	r.Use(middleware.RequestID)
	r.Use(RequestIDHeader)
	r.Use(middleware.Recoverer)

	r.Get("/healthz", Healthz)

	r.Group(func(r chi.Router) {
		r.Use(RequireSharedSecret(secret))
		r.Use(RequireTenant)
		MountProjects(r, store)
	})

	return r
}
