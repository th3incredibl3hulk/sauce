package api

import (
	"net/http"

	"github.com/collibra/distill/schema"
	"github.com/go-chi/chi/v5"
)

// MountOntologies registers the /v1/ontologies routes on r.
func MountOntologies(r chi.Router) {
	r.Get("/v1/ontologies", listOntologies())
	r.Get("/v1/ontologies/{name}", getOntology())
}

type ontologySummary struct {
	Name            string `json:"name"`
	Version         string `json:"version"`
	EntityTypeCount int    `json:"entity_type_count"`
	EdgeTypeCount   int    `json:"edge_type_count"`
	SkillCount      int    `json:"skill_count"`
}

func listOntologies() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		names, err := schema.ListBuiltinOntologies()
		if err != nil {
			RespondError(w, http.StatusInternalServerError, "failed to list ontologies", "internal")
			return
		}
		summaries := make([]ontologySummary, 0, len(names))
		for _, name := range names {
			ont, err := schema.LoadBuiltinOntology(name)
			if err != nil {
				continue
			}
			summaries = append(summaries, ontologySummary{
				Name:            ont.Name,
				Version:         ont.Version,
				EntityTypeCount: len(ont.EntityTypes),
				EdgeTypeCount:   len(ont.EdgeTypes),
				SkillCount:      len(ont.Skills),
			})
		}
		RespondJSON(w, http.StatusOK, map[string]any{"ontologies": summaries})
	}
}

type ontologyDetail struct {
	Name        string           `json:"name"`
	Version     string           `json:"version"`
	EntityTypes []entityTypeResp `json:"entity_types"`
	EdgeTypes   []edgeTypeResp   `json:"edge_types"`
	Skills      []skillResp      `json:"skills"`
}

type entityTypeResp struct {
	Name       string `json:"name"`
	Definition string `json:"definition"`
}

type edgeTypeResp struct {
	Name       string   `json:"name"`
	Definition string   `json:"definition"`
	FromTypes  []string `json:"from_types"`
	ToTypes    []string `json:"to_types"`
}

type skillResp struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Trigger     string `json:"trigger"`
}

func getOntology() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		name := chi.URLParam(r, "name")
		ont, err := schema.LoadBuiltinOntology(name)
		if err != nil {
			RespondError(w, http.StatusNotFound, "ontology not found", "not_found")
			return
		}

		entityTypes := make([]entityTypeResp, len(ont.EntityTypes))
		for i, et := range ont.EntityTypes {
			entityTypes[i] = entityTypeResp{Name: et.Name, Definition: et.Definition}
		}

		edgeTypes := make([]edgeTypeResp, len(ont.EdgeTypes))
		for i, et := range ont.EdgeTypes {
			from := et.FromTypes
			if from == nil {
				from = []string{}
			}
			to := et.ToTypes
			if to == nil {
				to = []string{}
			}
			edgeTypes[i] = edgeTypeResp{
				Name:       et.Name,
				Definition: et.Definition,
				FromTypes:  from,
				ToTypes:    to,
			}
		}

		skills := make([]skillResp, len(ont.Skills))
		for i, sk := range ont.Skills {
			skills[i] = skillResp{
				Name:        sk.Name,
				Description: sk.Description,
				Trigger:     sk.Trigger,
			}
		}

		RespondJSON(w, http.StatusOK, ontologyDetail{
			Name:        ont.Name,
			Version:     ont.Version,
			EntityTypes: entityTypes,
			EdgeTypes:   edgeTypes,
			Skills:      skills,
		})
	}
}
