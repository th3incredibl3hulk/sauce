package store

import (
	"context"
	"encoding/json"
	"fmt"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"
	pgvector "github.com/pgvector/pgvector-go"

	"github.com/collibra/context-engine/internal/models"
)

// PostgresStore implements Store backed by PostgreSQL with pgvector.
type PostgresStore struct {
	pool *pgxpool.Pool
}

// NewPostgres connects to Postgres and returns a PostgresStore.
func NewPostgres(ctx context.Context, databaseURL string) (*PostgresStore, error) {
	cfg, err := pgxpool.ParseConfig(databaseURL)
	if err != nil {
		return nil, fmt.Errorf("parse postgres config: %w", err)
	}
	cfg.MaxConns = 30
	cfg.MinConns = 2
	cfg.MaxConnLifetime = 30 * time.Minute
	cfg.MaxConnIdleTime = 5 * time.Minute
	cfg.HealthCheckPeriod = 30 * time.Second

	pool, err := pgxpool.NewWithConfig(ctx, cfg)
	if err != nil {
		return nil, fmt.Errorf("connect to postgres: %w", err)
	}
	if err := pool.Ping(ctx); err != nil {
		return nil, fmt.Errorf("ping postgres: %w", err)
	}
	return &PostgresStore{pool: pool}, nil
}

// Pool returns the underlying connection pool.
func (s *PostgresStore) Pool() *pgxpool.Pool { return s.pool }

// Close releases the connection pool.
func (s *PostgresStore) Close() {
	s.pool.Close()
}

// --- Nodes ---

func (s *PostgresStore) PutNode(ctx context.Context, node *models.Node) error {
	props, err := json.Marshal(node.Properties)
	if err != nil {
		return fmt.Errorf("marshal properties: %w", err)
	}
	_, err = s.pool.Exec(ctx,
		`INSERT INTO nodes (slug, type, properties)
		 VALUES ($1, $2, $3)
		 ON CONFLICT (slug) DO UPDATE SET type = $2, properties = $3`,
		node.Slug, string(node.Type), props)
	return err
}

func (s *PostgresStore) GetNode(ctx context.Context, slug string) (*models.Node, error) {
	var nodeType string
	var props []byte
	err := s.pool.QueryRow(ctx,
		`SELECT type, properties FROM nodes WHERE slug = $1`, slug).
		Scan(&nodeType, &props)
	if err == pgx.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var properties map[string]any
	if err := json.Unmarshal(props, &properties); err != nil {
		return nil, err
	}
	return &models.Node{
		Slug:       slug,
		Type:       models.NodeType(nodeType),
		Properties: properties,
	}, nil
}

func (s *PostgresStore) ListNodes(ctx context.Context, nodeType models.NodeType, projectID string) ([]*models.Node, error) {
	if projectID == "" {
		var rows pgx.Rows
		var err error
		if nodeType == "" {
			rows, err = s.pool.Query(ctx, `SELECT slug, type, properties FROM nodes`)
		} else {
			rows, err = s.pool.Query(ctx, `SELECT slug, type, properties FROM nodes WHERE type = $1`, string(nodeType))
		}
		if err != nil {
			return nil, err
		}
		defer rows.Close()

		var result []*models.Node
		for rows.Next() {
			var slug, typ string
			var props []byte
			if err := rows.Scan(&slug, &typ, &props); err != nil {
				return nil, err
			}
			var properties map[string]any
			if err := json.Unmarshal(props, &properties); err != nil {
				return nil, fmt.Errorf("unmarshal node %s properties: %w", slug, err)
			}
			result = append(result, &models.Node{
				Slug:       slug,
				Type:       models.NodeType(typ),
				Properties: properties,
			})
		}
		return result, rows.Err()
	}

	var query string
	var args []any
	if nodeType == "" {
		query = `SELECT slug, type, properties, project_id FROM nodes WHERE project_id = $1`
		args = []any{projectID}
	} else {
		query = `SELECT slug, type, properties, project_id FROM nodes WHERE type = $1 AND project_id = $2`
		args = []any{string(nodeType), projectID}
	}
	rows, err := s.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var result []*models.Node
	for rows.Next() {
		var slug, typ string
		var props []byte
		var pid *string
		if err := rows.Scan(&slug, &typ, &props, &pid); err != nil {
			return nil, err
		}
		var properties map[string]any
		if err := json.Unmarshal(props, &properties); err != nil {
			return nil, fmt.Errorf("unmarshal props for %s: %w", slug, err)
		}
		if pid != nil && *pid != "" {
			if properties == nil {
				properties = map[string]any{}
			}
			properties[models.PropProjectID] = *pid
		}
		result = append(result, &models.Node{
			Slug:       slug,
			Type:       models.NodeType(typ),
			Properties: properties,
		})
	}
	return result, rows.Err()
}

func (s *PostgresStore) CountNodesByType(ctx context.Context) (map[string]int, error) {
	rows, err := s.pool.Query(ctx, `SELECT type, COUNT(*) FROM nodes GROUP BY type`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	counts := make(map[string]int)
	for rows.Next() {
		var typ string
		var cnt int
		if err := rows.Scan(&typ, &cnt); err != nil {
			return nil, err
		}
		counts[typ] = cnt
	}
	return counts, rows.Err()
}

func (s *PostgresStore) RemoveNode(ctx context.Context, slug string) (bool, error) {
	tag, err := s.pool.Exec(ctx, `DELETE FROM nodes WHERE slug = $1`, slug)
	if err != nil {
		return false, err
	}
	return tag.RowsAffected() > 0, nil
}

// --- Layout ---

func (s *PostgresStore) UpdateNodeLayouts(_ context.Context, _ []NodeLayout) error {
	return nil
}

func (s *PostgresStore) NodesInViewport(_ context.Context, _ ViewportRequest) ([]ViewportNode, error) {
	return nil, nil
}

// --- Edges ---

func (s *PostgresStore) PutEdge(ctx context.Context, edge *models.Edge) error {
	props, err := json.Marshal(edge.Properties)
	if err != nil {
		return fmt.Errorf("put edge: marshal properties: %w", err)
	}
	_, err = s.pool.Exec(ctx,
		`INSERT INTO edges (from_slug, to_slug, type, properties)
		 VALUES ($1, $2, $3, $4)
		 ON CONFLICT (from_slug, to_slug, type) DO UPDATE
		 SET properties = EXCLUDED.properties`,
		edge.From, edge.To, edge.Type, props)
	return err
}

func (s *PostgresStore) EdgesFrom(ctx context.Context, slug string) ([]*models.Edge, error) {
	return s.queryEdges(ctx, `SELECT from_slug, to_slug, type, properties FROM edges WHERE from_slug = $1`, slug)
}

func (s *PostgresStore) EdgesTo(ctx context.Context, slug string) ([]*models.Edge, error) {
	return s.queryEdges(ctx, `SELECT from_slug, to_slug, type, properties FROM edges WHERE to_slug = $1`, slug)
}

func (s *PostgresStore) ListEdges(ctx context.Context, projectID string) ([]*models.Edge, error) {
	if projectID == "" {
		return s.queryEdges(ctx, `SELECT from_slug, to_slug, type, properties FROM edges`)
	}
	return s.queryEdges(ctx, `
		SELECT e.from_slug, e.to_slug, e.type, e.properties
		FROM edges e
		WHERE EXISTS (SELECT 1 FROM nodes n WHERE n.slug = e.from_slug AND n.project_id = $1)
		   OR EXISTS (SELECT 1 FROM nodes n WHERE n.slug = e.to_slug AND n.project_id = $1)
	`, projectID)
}

func (s *PostgresStore) RemoveEdge(ctx context.Context, from, to, edgeType string) (bool, error) {
	tag, err := s.pool.Exec(ctx,
		`DELETE FROM edges WHERE from_slug = $1 AND to_slug = $2 AND type = $3`,
		from, to, edgeType)
	if err != nil {
		return false, err
	}
	return tag.RowsAffected() > 0, nil
}

func (s *PostgresStore) queryEdges(ctx context.Context, query string, args ...any) ([]*models.Edge, error) {
	rows, err := s.pool.Query(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var result []*models.Edge
	for rows.Next() {
		var from, to, typ string
		var props []byte
		if err := rows.Scan(&from, &to, &typ, &props); err != nil {
			return nil, err
		}
		var properties map[string]any
		if err := json.Unmarshal(props, &properties); err != nil {
			return nil, fmt.Errorf("unmarshal edge %s->%s properties: %w", from, to, err)
		}
		result = append(result, &models.Edge{
			From:       from,
			To:         to,
			Type:       typ,
			Properties: properties,
		})
	}
	return result, rows.Err()
}

// --- Actions ---

func (s *PostgresStore) PutAction(ctx context.Context, action *models.Action) error {
	fields, _ := json.Marshal(action.Fields)
	visibility := action.Visibility
	if visibility == nil {
		visibility = []string{}
	}
	_, err := s.pool.Exec(ctx,
		`INSERT INTO actions (concept_slug, name, title, kind, target, visibility, fields)
		 VALUES ($1, $2, $3, $4, $5, $6, $7)
		 ON CONFLICT (concept_slug, name) DO UPDATE SET title = $3, kind = $4, target = $5, visibility = $6, fields = $7`,
		action.ConceptSlug, action.Name, action.Title, string(action.Kind), action.Target, visibility, fields)
	return err
}

func (s *PostgresStore) ActionsFor(ctx context.Context, conceptSlug string) ([]*models.Action, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT name, title, kind, target, visibility, fields FROM actions WHERE concept_slug = $1`,
		conceptSlug)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var result []*models.Action
	for rows.Next() {
		var name, title, kind, target string
		var visibility []string
		var fieldsJSON []byte
		if err := rows.Scan(&name, &title, &kind, &target, &visibility, &fieldsJSON); err != nil {
			return nil, err
		}
		var fields []models.ActionField
		json.Unmarshal(fieldsJSON, &fields)
		result = append(result, &models.Action{
			ConceptSlug: conceptSlug,
			Name:        name,
			Title:       title,
			Kind:        models.ActionKind(kind),
			Target:      target,
			Visibility:  visibility,
			Fields:      fields,
		})
	}
	return result, rows.Err()
}

func (s *PostgresStore) ListAllActions(ctx context.Context) (map[string][]*models.Action, error) {
	rows, err := s.pool.Query(ctx,
		`SELECT concept_slug, name, title, kind, target, visibility, fields FROM actions`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	result := make(map[string][]*models.Action)
	for rows.Next() {
		var slug, name, title, kind, target string
		var visibility []string
		var fieldsJSON []byte
		if err := rows.Scan(&slug, &name, &title, &kind, &target, &visibility, &fieldsJSON); err != nil {
			return nil, err
		}
		var fields []models.ActionField
		json.Unmarshal(fieldsJSON, &fields)
		result[slug] = append(result[slug], &models.Action{
			ConceptSlug: slug,
			Name:        name,
			Title:       title,
			Kind:        models.ActionKind(kind),
			Target:      target,
			Visibility:  visibility,
			Fields:      fields,
		})
	}
	return result, rows.Err()
}

func (s *PostgresStore) RemoveAction(ctx context.Context, conceptSlug, actionName string) (bool, error) {
	tag, err := s.pool.Exec(ctx,
		`DELETE FROM actions WHERE concept_slug = $1 AND name = $2`,
		conceptSlug, actionName)
	if err != nil {
		return false, err
	}
	return tag.RowsAffected() > 0, nil
}

// --- Embeddings ---

func (s *PostgresStore) PutEmbedding(ctx context.Context, slug string, chunkIndex int, source, name, description string, vec []float32) error {
	emb := pgvector.NewVector(vec)
	_, err := s.pool.Exec(ctx,
		`INSERT INTO vectors (slug, chunk_index, source, name, description, embedding)
		 VALUES ($1, $2, $3, $4, $5, $6)
		 ON CONFLICT (slug, chunk_index) DO UPDATE SET source = $3, name = $4, description = $5, embedding = $6`,
		slug, chunkIndex, source, name, description, emb)
	return err
}

func (s *PostgresStore) GetEmbedding(ctx context.Context, slug string, chunkIndex int) ([]float32, error) {
	var vec pgvector.Vector
	err := s.pool.QueryRow(ctx,
		`SELECT embedding FROM vectors WHERE slug = $1 AND chunk_index = $2`,
		slug, chunkIndex).Scan(&vec)
	if err == pgx.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	return vec.Slice(), nil
}

func (s *PostgresStore) SearchByVector(ctx context.Context, query []float32, limit int, projectID string) ([]VectorResult, error) {
	qvec := pgvector.NewVector(query)
	var rows pgx.Rows
	var err error
	if projectID != "" {
		rows, err = s.pool.Query(ctx,
			`SELECT v.slug, v.chunk_index, v.source, 1 - (v.embedding <=> $1) AS score
			 FROM vectors v
			 JOIN nodes n ON n.slug = v.slug
			 WHERE n.properties->>'project_id' = $3
			 ORDER BY v.embedding <=> $1
			 LIMIT $2`,
			qvec, limit, projectID)
	} else {
		rows, err = s.pool.Query(ctx,
			`SELECT slug, chunk_index, source, 1 - (embedding <=> $1) AS score
			 FROM vectors
			 ORDER BY embedding <=> $1
			 LIMIT $2`,
			qvec, limit)
	}
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var results []VectorResult
	for rows.Next() {
		var r VectorResult
		if err := rows.Scan(&r.Slug, &r.ChunkIndex, &r.Source, &r.Score); err != nil {
			return nil, err
		}
		results = append(results, r)
	}
	return results, rows.Err()
}

// --- Projects ---

func (s *PostgresStore) PutProject(ctx context.Context, project *models.Project) error {
	ontCfg := []byte("{}")
	if project.OntologyConfig != nil {
		var err error
		ontCfg, err = json.Marshal(project.OntologyConfig)
		if err != nil {
			return fmt.Errorf("marshal ontology config: %w", err)
		}
	}
	_, err := s.pool.Exec(ctx,
		`INSERT INTO projects (id, domain_slug, name, description, ontology_config)
		 VALUES ($1, $2, $3, $4, $5)
		 ON CONFLICT (id) DO UPDATE SET domain_slug = $2, name = $3, description = $4, ontology_config = $5`,
		project.ID, project.DomainSlug, project.Name, project.Description, ontCfg)
	return err
}

func (s *PostgresStore) GetProject(ctx context.Context, id string) (*models.Project, error) {
	var p models.Project
	var ontCfgRaw []byte
	err := s.pool.QueryRow(ctx,
		`SELECT id, domain_slug, name, description, COALESCE(ontology_config, '{}') FROM projects WHERE id = $1`, id).
		Scan(&p.ID, &p.DomainSlug, &p.Name, &p.Description, &ontCfgRaw)
	if err == pgx.ErrNoRows {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if len(ontCfgRaw) > 2 {
		var cfg models.OntologyConfig
		if json.Unmarshal(ontCfgRaw, &cfg) == nil && cfg.Name != "" {
			p.OntologyConfig = &cfg
		}
	}
	return &p, nil
}

func (s *PostgresStore) ListProjects(ctx context.Context, domainSlug string) ([]*models.Project, error) {
	var rows pgx.Rows
	var err error
	if domainSlug == "" {
		rows, err = s.pool.Query(ctx, `SELECT id, domain_slug, name, description, COALESCE(ontology_config, '{}') FROM projects`)
	} else {
		rows, err = s.pool.Query(ctx, `SELECT id, domain_slug, name, description, COALESCE(ontology_config, '{}') FROM projects WHERE domain_slug = $1`, domainSlug)
	}
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var result []*models.Project
	for rows.Next() {
		var p models.Project
		var ontCfgRaw []byte
		if err := rows.Scan(&p.ID, &p.DomainSlug, &p.Name, &p.Description, &ontCfgRaw); err != nil {
			return nil, err
		}
		if len(ontCfgRaw) > 2 {
			var cfg models.OntologyConfig
			if json.Unmarshal(ontCfgRaw, &cfg) == nil && cfg.Name != "" {
				p.OntologyConfig = &cfg
			}
		}
		result = append(result, &p)
	}
	return result, rows.Err()
}

func (s *PostgresStore) DeleteProject(ctx context.Context, id string) error {
	tx, err := s.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)

	if _, err := tx.Exec(ctx, `DELETE FROM vectors WHERE slug IN (SELECT slug FROM nodes WHERE project_id = $1)`, id); err != nil {
		return fmt.Errorf("delete vectors: %w", err)
	}
	if _, err := tx.Exec(ctx, `DELETE FROM curation_queue WHERE project_id = $1`, id); err != nil {
		return fmt.Errorf("delete curation queue: %w", err)
	}
	if _, err := tx.Exec(ctx, `DELETE FROM project_sources WHERE project_id = $1`, id); err != nil {
		return fmt.Errorf("delete project sources: %w", err)
	}
	if _, err := tx.Exec(ctx, `DELETE FROM nodes WHERE project_id = $1`, id); err != nil {
		return fmt.Errorf("delete nodes: %w", err)
	}
	// Finally the project row itself.
	if _, err := tx.Exec(ctx, `DELETE FROM projects WHERE id = $1`, id); err != nil {
		return err
	}
	return tx.Commit(ctx)
}

// --- Project Sources ---

func (s *PostgresStore) PutProjectSource(_ context.Context, _ *models.ProjectSource) (int64, error) {
	return 0, nil
}

func (s *PostgresStore) ListProjectSources(_ context.Context, _ string) ([]*models.ProjectSource, error) {
	return nil, nil
}

func (s *PostgresStore) UpdateProjectSourceCount(_ context.Context, _ int64, _ int) error {
	return nil
}

func (s *PostgresStore) DeleteProjectSource(_ context.Context, _ int64) error {
	return nil
}

// --- Settings ---

func (s *PostgresStore) GetSetting(ctx context.Context, key string) (string, error) {
	var val string
	err := s.pool.QueryRow(ctx, `SELECT value FROM settings WHERE key = $1`, key).Scan(&val)
	if err != nil {
		return "", err
	}
	return val, nil
}

func (s *PostgresStore) PutSetting(ctx context.Context, key, value string) error {
	_, err := s.pool.Exec(ctx,
		`INSERT INTO settings (key, value) VALUES ($1, $2) ON CONFLICT (key) DO UPDATE SET value = $2`,
		key, value)
	return err
}

// --- Text Search ---

func (s *PostgresStore) SearchByText(ctx context.Context, query, domain, status string, limit int, projectID string) ([]TextSearchResult, error) {
	q := `SELECT slug, type, properties`
	args := []any{}
	n := 0

	// When a query is provided, compute a relevance score that
	// overweights name matches so exact/substring name hits rank
	// above definition-only matches.
	queryParamIdx := 0
	if query != "" {
		n++
		queryParamIdx = n
		q += fmt.Sprintf(`,
  CASE WHEN properties->>'name' ILIKE '%%' || $%d || '%%' THEN 2.0 ELSE 0.0 END +
  CASE WHEN properties->>'definition' ILIKE '%%' || $%d || '%%' THEN 0.5 ELSE 0.0 END
  AS relevance`, queryParamIdx, queryParamIdx)
		args = append(args, query)
	} else {
		q += `, 1.0 AS relevance`
	}

	q += ` FROM nodes WHERE 1=1`

	if projectID != "" {
		n++
		q += fmt.Sprintf(` AND project_id = $%d`, n)
		args = append(args, projectID)
	}
	if domain != "" {
		n++
		q += fmt.Sprintf(` AND properties->>'domain' = $%d`, n)
		args = append(args, domain)
	}
	if status != "" {
		n++
		q += fmt.Sprintf(` AND properties->>'status' = $%d`, n)
		args = append(args, status)
	}
	if query != "" {
		q += fmt.Sprintf(` AND (properties->>'name' ILIKE '%%' || $%d || '%%' OR properties->>'definition' ILIKE '%%' || $%d || '%%')`, queryParamIdx, queryParamIdx)
	}
	q += ` ORDER BY relevance DESC`
	n++
	q += fmt.Sprintf(` LIMIT $%d`, n)
	args = append(args, limit)

	rows, err := s.pool.Query(ctx, q, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var results []TextSearchResult
	for rows.Next() {
		var slug, nodeType string
		var props map[string]any
		var score float64
		if err := rows.Scan(&slug, &nodeType, &props, &score); err != nil {
			return nil, err
		}
		r := TextSearchResult{
			Slug:       slug,
			Type:       nodeType,
			Properties: props,
			Score:      score,
		}
		if v, ok := props["name"].(string); ok {
			r.Name = v
		}
		if v, ok := props["definition"].(string); ok {
			r.Definition = v
		}
		if v, ok := props["domain"].(string); ok {
			r.Domain = v
		}
		if v, ok := props["status"].(string); ok {
			r.Status = v
		}
		results = append(results, r)
	}
	return results, rows.Err()
}

// --- Curation (minimal — only what delete-concept needs) ---

func (s *PostgresStore) PurgeCurationForSlugs(ctx context.Context, slugs []string) (int, error) {
	if len(slugs) == 0 {
		return 0, nil
	}
	conditions := make([]string, len(slugs))
	args := make([]any, len(slugs))
	for i, slug := range slugs {
		conditions[i] = fmt.Sprintf("payload::text LIKE $%d", i+1)
		args[i] = "%" + slug + "%"
	}
	query := fmt.Sprintf(
		`UPDATE curation_queue SET status = 'rejected', review_note = 'auto-purged: node deleted'
		 WHERE status = 'pending' AND (%s)`,
		strings.Join(conditions, " OR "),
	)
	tag, err := s.pool.Exec(ctx, query, args...)
	if err != nil {
		return 0, err
	}
	return int(tag.RowsAffected()), nil
}
