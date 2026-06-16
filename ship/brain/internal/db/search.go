package db

import (
	"context"

	"github.com/google/uuid"

	"github.com/collibra/finch/internal/api"
)

// tsHeadlineOpts configures Postgres ts_headline snippet generation. Keep
// MaxFragments low — each fragment re-tokenizes body[].
const tsHeadlineOpts = `StartSel=<mark>,StopSel=</mark>,MaxFragments=2,MaxWords=20,MinWords=5`

// Search runs a tenant-scoped full-text search within projectID. Tenant
// isolation is enforced via the projects JOIN. Returns rows ranked by
// ts_rank_cd DESC (with created_at DESC as tiebreaker). Empty slice when no
// matches; ErrNoteNotFound is reserved for cross-tenant project access (the
// handler already gates that via ProjectExistsForTenant).
func (s *NoteStore) Search(ctx context.Context, tenantID, projectID uuid.UUID, opts api.SearchOptions) ([]api.SearchResult, error) {
	const q = `
		WITH q AS (SELECT websearch_to_tsquery('english', $3) AS query)
		SELECT n.id, n.title,
		       ts_rank_cd(to_tsvector('english', n.title || ' ' || n.body), q.query) AS score,
		       ts_headline('english', n.body, q.query, $7) AS snippet,
		       n.aliases
		FROM notes n
		JOIN projects p ON p.id = n.project_id
		CROSS JOIN q
		WHERE p.tenant_id = $1
		  AND n.project_id = $2
		  AND to_tsvector('english', n.title || ' ' || n.body) @@ q.query
		  AND ($4::text = '' OR n.type = $4)
		ORDER BY score DESC, n.created_at DESC
		LIMIT $5 OFFSET $6
	`
	limit := opts.Limit
	// Defense in depth: handler clamps to [1, maxSearchLimit] but non-HTTP callers (gRPC, internal jobs) may pass 0.
	if limit <= 0 {
		limit = 50
	}
	rows, err := s.pool.Query(ctx, q, tenantID, projectID, opts.Query, opts.Type, limit, opts.Offset, tsHeadlineOpts)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []api.SearchResult{}
	for rows.Next() {
		var (
			id      uuid.UUID
			title   string
			score   float64
			snippet string
			aliases []string
		)
		if err := rows.Scan(&id, &title, &score, &snippet, &aliases); err != nil {
			return nil, err
		}
		if aliases == nil {
			aliases = []string{}
		}
		out = append(out, api.SearchResult{
			NoteID:  id.String(),
			Title:   title,
			Score:   score,
			Snippet: snippet,
			Aliases: aliases,
		})
	}
	if err := rows.Err(); err != nil {
		return nil, err
	}
	return out, nil
}
