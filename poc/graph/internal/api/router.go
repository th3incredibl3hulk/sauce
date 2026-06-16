package api

import (
	"net/http"
	"os"

	"github.com/go-chi/chi/v5"

	"github.com/collibra/context-engine/internal/decompose"
	"github.com/collibra/context-engine/internal/embed"
	"github.com/collibra/context-engine/internal/models"
	"github.com/collibra/context-engine/internal/store"
)

// BearerAuth enforces bearer token auth when CE_API_TOKEN is set.
func BearerAuth(next http.Handler) http.Handler {
	token := os.Getenv("CE_API_TOKEN")
	if token == "" {
		return next
	}
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/healthz" {
			next.ServeHTTP(w, r)
			return
		}
		if r.Header.Get("Authorization") != "Bearer "+token {
			http.Error(w, "unauthorized", http.StatusUnauthorized)
			return
		}
		next.ServeHTTP(w, r)
	})
}

// NewRouter builds the chi router with all routes.
// embedClient may be nil — search falls back to text-only.
func NewRouter(s store.Store, embedClient *embed.Client, decomposeClient ...*decompose.Client) chi.Router {
	emb := embedClient
	var dec *decompose.Client
	if len(decomposeClient) > 0 {
		dec = decomposeClient[0]
	}
	r := chi.NewRouter()

	r.Use(RequestID)
	r.Use(RequestLogger)
	r.Use(Recoverer)
	r.Use(BearerAuth)

	r.Get("/healthz", func(w http.ResponseWriter, r *http.Request) {
		resp := map[string]any{"status": "ok"}
		counts, err := s.CountNodesByType(r.Context())
		if err == nil {
			resp["entities"] = counts[string(models.NodeTypeEntity)]
			resp["entity_types"] = counts[string(models.NodeTypeEntityType)]
			resp["evidence"] = counts[string(models.NodeTypeEvidence)]
			resp["documents"] = counts[string(models.NodeTypeDocument)]
		} else {
			resp["status"] = "degraded"
			resp["error"] = err.Error()
		}
		RespondJSON(w, http.StatusOK, resp)
	})

	r.Route("/api/v1", func(r chi.Router) {
		// Graph view
		r.Get("/graph", handleGraph(s))
		r.Get("/graph/ontology", handleOntologyGraph(s))
		r.Get("/graph/viewport", handleGraphViewport(s))
		r.Post("/graph/layout", handleComputeLayout(s))
		r.Delete("/graph", handleDeleteGraph(s))

		// Search + provenance + traverse
		r.Get("/search", handleSearch(s, emb, dec))
		r.Get("/traverse", handleTraverse(s))
		r.Get("/provenance", handleProvenance(s))

		// CRUD
		r.Post("/publish", handlePublish(s))
		r.Delete("/concepts/{slug}", handleDeleteConcept(s))

		// Projects
		r.Get("/project-stats", handleProjectStats(s))
		r.Get("/projects", handleProjectList(s))
		r.Post("/projects", handleProjectCreate(s))
		r.Get("/projects/{id}", handleProjectGet(s))
		r.Delete("/projects/{id}", handleProjectDelete(s))

		// Project sources
		r.Get("/projects/{id}/sources", handleListProjectSources(s))
		r.Post("/projects/{id}/sources", handleCreateProjectSource(s))
		r.Delete("/projects/{id}/sources/{sourceId}", handleDeleteProjectSource(s))

		// Settings
		r.Get("/settings", handleSettingsGetAll(s))
		r.Put("/settings/{key}", handleSettingsPut(s))

		// Entity types
		r.Get("/entity-types", handleEntityTypesGet(s))
		r.Post("/entity-types", handleEntityTypesUpload())
	})

	return r
}
