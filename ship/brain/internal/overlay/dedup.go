package overlay

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"strings"

	"github.com/collibra/distill/classify"
	"github.com/collibra/finch/internal/api"
	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"
)

type DedupResult struct {
	Merged  int `json:"merged"`
	Deleted int `json:"deleted"`
}

// DeduplicateProject scans all ce:ConceptNote notes in a project, groups
// them by fuzzy title similarity (same logic as findMatchingNote), picks a
// winner per group (longest body, then oldest), merges aliases from losers
// into the winner, and deletes the losers. Edges cascade-delete at the DB
// level so no manual edge cleanup is needed.
func (r *Runner) DeduplicateProject(ctx context.Context, tenantID, projectID uuid.UUID) (*DedupResult, error) {
	pl := r.projectLock(projectID)
	pl.Lock()
	defer pl.Unlock()

	existing, err := r.store.ListConceptNotes(ctx, tenantID, projectID)
	if err != nil {
		return nil, err
	}

	r.logger.Info("dedup: starting",
		"project_id", projectID,
		"total_concepts", len(existing),
	)

	groups := groupBySimilarity(existing)

	result := &DedupResult{}
	for _, group := range groups {
		if len(group) < 2 {
			continue
		}

		winner := pickWinner(group)
		var allAliases []string
		for _, note := range group {
			allAliases = mergeAliases(allAliases, note.Aliases)
			allAliases = mergeAliases(allAliases, []string{note.Title})
		}

		body := winner.Body
		for _, note := range group {
			if len(note.Body) > len(body) {
				body = note.Body
			}
		}

		_, err := r.store.Update(ctx, tenantID, winner.ID, NoteInput{
			ProjectID:  projectID,
			Type:       overlayNoteType,
			Title:      winner.Title,
			Body:       body,
			Aliases:    allAliases,
			AuthorType: overlayAuthorType,
			AuthorID:   strPtr(overlayAuthorID),
		})
		if err != nil {
			r.logger.Warn("dedup: failed to update winner",
				"winner_id", winner.ID,
				"error", err,
			)
			continue
		}
		result.Merged++

		for _, note := range group {
			if note.ID == winner.ID {
				continue
			}
			if err := r.store.Delete(ctx, tenantID, note.ID); err != nil {
				r.logger.Warn("dedup: failed to delete loser",
					"loser_id", note.ID,
					"error", err,
				)
				continue
			}
			result.Deleted++
			r.logger.Info("dedup: deleted duplicate",
				"loser_title", note.Title,
				"winner_title", winner.Title,
				"winner_id", winner.ID,
			)
		}
	}

	r.logger.Info("dedup: complete",
		"project_id", projectID,
		"groups_merged", result.Merged,
		"notes_deleted", result.Deleted,
	)

	return result, nil
}

// groupBySimilarity clusters notes where titles are fuzzy-similar using the
// same SubjectsSimilar logic as the extraction pipeline.
func groupBySimilarity(notes []ExistingNote) [][]ExistingNote {
	assigned := make([]bool, len(notes))
	var groups [][]ExistingNote

	for i := range notes {
		if assigned[i] {
			continue
		}
		group := []ExistingNote{notes[i]}
		assigned[i] = true
		normI := classify.NormalizeForMatching(notes[i].Title)
		etI := notes[i].EntityType

		for j := i + 1; j < len(notes); j++ {
			if assigned[j] {
				continue
			}
			normJ := classify.NormalizeForMatching(notes[j].Title)
			et := etI
			if et == "" {
				et = notes[j].EntityType
			}
			if classify.SubjectsSimilar(normI, normJ, et) {
				group = append(group, notes[j])
				assigned[j] = true
			}
		}
		groups = append(groups, group)
	}
	return groups
}

func pickWinner(group []ExistingNote) ExistingNote {
	winner := group[0]
	for _, note := range group[1:] {
		if len(note.Body) > len(winner.Body) {
			winner = note
		} else if len(note.Body) == len(winner.Body) && strings.ToLower(note.Title) < strings.ToLower(winner.Title) {
			winner = note
		}
	}
	return winner
}

func strPtr(s string) *string { return &s }

// DedupHandler returns an HTTP handler for POST /v1/projects/{pid}/dedup.
func (r *Runner) DedupHandler() http.HandlerFunc {
	return func(w http.ResponseWriter, req *http.Request) {
		tenantID, ok := api.TenantFrom(req.Context())
		if !ok {
			api.RespondError(w, http.StatusBadRequest, "missing tenant", "invalid_request")
			return
		}
		projectID, err := uuid.Parse(chi.URLParam(req, "pid"))
		if err != nil || projectID == uuid.Nil {
			api.RespondError(w, http.StatusBadRequest, "invalid project id", "invalid_request")
			return
		}

		result, err := r.DeduplicateProject(req.Context(), tenantID, projectID)
		if err != nil {
			if errors.Is(err, ErrNoteNotFound) {
				api.RespondError(w, http.StatusNotFound, "project not found", "not_found")
				return
			}
			r.logger.Error("dedup failed", "error", err)
			api.RespondError(w, http.StatusInternalServerError, "dedup failed", "internal")
			return
		}

		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_ = json.NewEncoder(w).Encode(result)
	}
}
