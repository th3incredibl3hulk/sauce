package graph

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/collibra/distill/prompts"
	"github.com/collibra/distill/schema"
	"github.com/jackc/pgx/v5/pgxpool"
)

// OntologistResult captures stats from the ontologist pipeline.
type OntologistResult struct {
	EntitiesEmbedded int
	CandidatePairs   int
	EdgesCreated     int
	EntityTypes      []string
	EntitiesTyped    int
	OntologyEdges    int
}

// Ontologist runs the post-extraction pipeline: embed → discover → classify edges.
type Ontologist struct {
	pool          *pgxpool.Pool
	projectID     string
	embedURL      string
	apiKey        string
	model         string
	useCase       string
	httpClient    *http.Client
	simThreshold  float64
	fixedOntology *FixedOntology
}

// Type aliases so callers in this package don't need to import schema directly.
type FixedOntology = schema.Ontology
type FixedEntityType = schema.EntityTypeDef
type FixedEdgeType = schema.EdgeTypeDef

// OntologistConfig holds parameters for the ontologist pipeline.
type OntologistConfig struct {
	EmbedURL       string          // embedding sidecar URL (default http://127.0.0.1:8081)
	APIKey         string          // Anthropic API key for edge classification
	Model          string          // LLM model for edge classification
	UseCase        string          // use-case description guiding edge type discovery
	SimThreshold   float64         // cosine similarity threshold for candidate pairs (default 0.6)
	FixedOntology  *FixedOntology  // when set, skip discovery and use these types/edges
}

func NewOntologist(pool *pgxpool.Pool, projectID string, cfg OntologistConfig) *Ontologist {
	if cfg.EmbedURL == "" {
		cfg.EmbedURL = "http://127.0.0.1:8081"
	}
	if cfg.SimThreshold <= 0 {
		if cfg.FixedOntology != nil {
			cfg.SimThreshold = 0.4
		} else {
			cfg.SimThreshold = 0.6
		}
	}
	return &Ontologist{
		pool:          pool,
		projectID:     projectID,
		embedURL:      cfg.EmbedURL,
		apiKey:        cfg.APIKey,
		model:         cfg.Model,
		useCase:       cfg.UseCase,
		httpClient:    &http.Client{Timeout: 60 * time.Second},
		simThreshold:  cfg.SimThreshold,
		fixedOntology: cfg.FixedOntology,
	}
}

type entityForEmbed struct {
	Slug       string
	Name       string
	Definition string
	Properties map[string]string
}

// Run executes the full ontologist pipeline.
func (o *Ontologist) Run(ctx context.Context) (*OntologistResult, error) {
	result := &OntologistResult{}

	entities, err := o.loadEntities(ctx)
	if err != nil {
		return nil, fmt.Errorf("load entities: %w", err)
	}
	if len(entities) == 0 {
		slog.Info("ontologist: no entities to process")
		return result, nil
	}

	// Step 1: Embed
	slog.Info("ontologist: embedding entities", "count", len(entities))
	if err := o.embedAll(ctx, entities); err != nil {
		return nil, fmt.Errorf("embed: %w", err)
	}
	result.EntitiesEmbedded = len(entities)

	// Step 2: Discover candidate pairs via vector similarity
	slog.Info("ontologist: discovering relations", "threshold", o.simThreshold)
	pairs, err := o.discoverPairs(ctx)
	if err != nil {
		return nil, fmt.Errorf("discover pairs: %w", err)
	}
	result.CandidatePairs = len(pairs)
	slog.Info("ontologist: found candidate pairs", "count", len(pairs))

	if len(pairs) == 0 {
		return result, nil
	}

	if o.fixedOntology != nil {
		return o.runWithFixedOntology(ctx, result, entities, pairs)
	}

	// Step 3: LLM classify edge types
	slog.Info("ontologist: classifying edge types", "pairs", len(pairs))
	classified, err := o.classifyEdges(ctx, pairs, entities)
	if err != nil {
		return nil, fmt.Errorf("classify edges: %w", err)
	}
	result.EdgesCreated = classified
	slog.Info("ontologist: classification complete", "edges_created", classified)

	// Step 4: Discover entity types from the edge structure + use case
	slog.Info("ontologist: discovering entity types from edge structure")
	entityTypes, err := o.discoverEntityTypes(ctx, entities)
	if err != nil {
		return nil, fmt.Errorf("discover entity types: %w", err)
	}
	for _, t := range entityTypes {
		result.EntityTypes = append(result.EntityTypes, t.Name)
	}
	slog.Info("ontologist: discovered entity types", "count", len(entityTypes))

	// Step 5: Classify each entity into discovered types + create isA edges
	if len(entityTypes) > 0 {
		slog.Info("ontologist: classifying entities into types")
		typed, err := o.classifyEntities(ctx, entities, entityTypes)
		if err != nil {
			return nil, fmt.Errorf("classify entities: %w", err)
		}
		result.EntitiesTyped = typed
		slog.Info("ontologist: entities classified", "count", typed)
	}

	// Step 6: Lift entity edges to EntityType edges (the actual ontology)
	slog.Info("ontologist: lifting edges to entity types")
	lifted, err := o.liftEdgesToTypes(ctx)
	if err != nil {
		return nil, fmt.Errorf("lift edges: %w", err)
	}
	result.OntologyEdges = lifted
	slog.Info("ontologist: ontology edges created", "count", lifted)

	// Step 7: Refine the ontology for the use case
	if o.useCase != "" {
		slog.Info("ontologist: refining ontology for use case")
		if err := o.refineOntology(ctx); err != nil {
			return nil, fmt.Errorf("refine ontology: %w", err)
		}
	}

	return result, nil
}

func (o *Ontologist) runWithFixedOntology(ctx context.Context, result *OntologistResult, entities []entityForEmbed, pairs []candidatePair) (*OntologistResult, error) {
	ont := o.fixedOntology
	slog.Info("ontologist: using fixed ontology", "name", ont.Name, "entity_types", len(ont.EntityTypes), "edge_types", len(ont.EdgeTypes))

	// Ensure EntityType nodes exist
	for _, et := range ont.EntityTypes {
		slug := strings.ToLower(strings.ReplaceAll(et.Name, " ", "-"))
		props, _ := json.Marshal(map[string]any{"name": et.Name, "definition": et.Definition})
		_, err := o.pool.Exec(ctx,
			`INSERT INTO nodes (slug, type, properties, project_id)
			 VALUES ($1, 'EntityType', $2, $3)
			 ON CONFLICT (slug) DO UPDATE SET properties = EXCLUDED.properties`,
			slug, props, o.projectID,
		)
		if err != nil {
			slog.Warn("ontologist: create entity type", "name", et.Name, "err", err)
		}
	}

	// Classify edges with constrained types
	if len(pairs) > 0 {
		slog.Info("ontologist: classifying edges (fixed types)", "pairs", len(pairs))
		classified, err := o.classifyEdgesFixed(ctx, pairs)
		if err != nil {
			return nil, fmt.Errorf("classify edges fixed: %w", err)
		}
		result.EdgesCreated = classified
		slog.Info("ontologist: edges classified", "count", classified)
	}

	// Classify entities into fixed types
	slog.Info("ontologist: classifying entities (fixed types)")
	types := make([]discoveredType, len(ont.EntityTypes))
	for i, et := range ont.EntityTypes {
		types[i] = discoveredType{Name: et.Name, Definition: et.Definition}
	}
	for _, t := range ont.EntityTypes {
		result.EntityTypes = append(result.EntityTypes, t.Name)
	}
	typed, err := o.classifyEntities(ctx, entities, types)
	if err != nil {
		return nil, fmt.Errorf("classify entities fixed: %w", err)
	}
	result.EntitiesTyped = typed
	slog.Info("ontologist: entities classified", "count", typed)

	return result, nil
}

func (o *Ontologist) classifyEdgesFixed(ctx context.Context, pairs []candidatePair) (int, error) {
	ont := o.fixedOntology
	batchSize := 20
	created := 0

	var edgeDesc strings.Builder
	for _, et := range ont.EdgeTypes {
		edgeDesc.WriteString(fmt.Sprintf("- %s: %s\n", et.Name, et.Definition))
	}

	for i := 0; i < len(pairs); i += batchSize {
		end := i + batchSize
		if end > len(pairs) {
			end = len(pairs)
		}
		batch := pairs[i:end]

		var sb strings.Builder
		for j, p := range batch {
			fmt.Fprintf(&sb, "%d. [%s] %s: %s\n   [%s] %s: %s\n   similarity: %.3f\n\n",
				j+1, p.SlugA, p.NameA, p.DefA, p.SlugB, p.NameB, p.DefB, p.Similarity)
		}

		systemPrompt := prompts.EdgeClassificationFixedSystemPrompt(edgeDesc.String(), o.useCase)
		userPrompt := prompts.EdgeClassificationFixedUserPrompt(sb.String())

		body := map[string]any{
			"model":       o.model,
			"max_tokens":  4096,
			"system":      systemPrompt,
			"messages":    []map[string]string{{"role": "user", "content": userPrompt}},
			"temperature": 0,
		}
		bodyBytes, _ := json.Marshal(body)

		req, err := http.NewRequestWithContext(ctx, "POST", "https://api.anthropic.com/v1/messages", bytes.NewReader(bodyBytes))
		if err != nil {
			return created, err
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("x-api-key", o.apiKey)
		req.Header.Set("anthropic-version", "2023-06-01")

		resp, err := o.httpClient.Do(req)
		if err != nil {
			slog.Error("ontologist: classify batch failed", "offset", i, "err", err)
			continue
		}
		respBody, _ := io.ReadAll(resp.Body)
		resp.Body.Close()

		if resp.StatusCode != http.StatusOK {
			slog.Error("ontologist: classify API error", "status", resp.StatusCode, "body", string(respBody[:min(len(respBody), 200)]))
			continue
		}

		var anthropicResp struct {
			Content []struct {
				Type string `json:"type"`
				Text string `json:"text"`
			} `json:"content"`
		}
		if err := json.Unmarshal(respBody, &anthropicResp); err != nil {
			continue
		}

		for _, block := range anthropicResp.Content {
			if block.Type != "text" {
				continue
			}
			text := block.Text
			start := strings.Index(text, "[")
			end2 := strings.LastIndex(text, "]")
			if start < 0 || end2 <= start {
				continue
			}
			var decisions []edgeDecision
			if err := json.Unmarshal([]byte(text[start:end2+1]), &decisions); err != nil {
				continue
			}
			for _, d := range decisions {
				if d.EdgeType == "none" || d.EdgeType == "" {
					continue
				}
				props := map[string]any{"reason": d.Reason, "source": "distill-ontologist"}
				propsJSON, _ := json.Marshal(props)
				_, err := o.pool.Exec(ctx,
					`INSERT INTO edges (from_slug, to_slug, type, properties)
					 VALUES ($1, $2, $3, $4)
					 ON CONFLICT DO NOTHING`,
					d.FromSlug, d.ToSlug, d.EdgeType, propsJSON,
				)
				if err != nil {
					continue
				}
				created++
			}
		}
	}

	return created, nil
}

func (o *Ontologist) loadEntities(ctx context.Context) ([]entityForEmbed, error) {
	rows, err := o.pool.Query(ctx,
		`SELECT slug, properties FROM nodes WHERE type = 'Entity' AND project_id = $1`,
		o.projectID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var entities []entityForEmbed
	for rows.Next() {
		var slug string
		var propsRaw []byte
		if err := rows.Scan(&slug, &propsRaw); err != nil {
			continue
		}
		var props map[string]any
		json.Unmarshal(propsRaw, &props)

		e := entityForEmbed{
			Slug:       slug,
			Name:       stringProp(props, "name"),
			Definition: stringProp(props, "definition"),
			Properties: map[string]string{},
		}
		// Carry through all non-core properties for embedding context.
		core := map[string]bool{"name": true, "definition": true, "aliases": true, "domain": true, "source": true}
		for k, v := range props {
			if core[k] || strings.HasPrefix(k, "tag_") {
				continue
			}
			if s, ok := v.(string); ok && s != "" {
				e.Properties[k] = s
			}
		}
		entities = append(entities, e)
	}
	return entities, nil
}

func stringProp(m map[string]any, key string) string {
	if m == nil {
		return ""
	}
	s, _ := m[key].(string)
	return s
}

func formatEntityText(e entityForEmbed) string {
	s := e.Name + ": " + e.Definition
	for k, v := range e.Properties {
		if v != "" {
			s += " [" + k + ": " + v + "]"
		}
	}
	return s
}

// embedAll calls the embedding sidecar and stores vectors in the vectors table.
func (o *Ontologist) embedAll(ctx context.Context, entities []entityForEmbed) error {
	batchSize := 64
	embedded := 0

	for i := 0; i < len(entities); i += batchSize {
		end := i + batchSize
		if end > len(entities) {
			end = len(entities)
		}
		batch := entities[i:end]

		texts := make([]string, len(batch))
		for j, e := range batch {
			texts[j] = formatEntityText(e)
		}

		vectors, err := o.callEmbedSidecar(ctx, texts)
		if err != nil {
			return fmt.Errorf("embed batch %d-%d: %w", i, end, err)
		}

		for j, e := range batch {
			if err := o.storeVector(ctx, e.Slug, e.Name, e.Definition, vectors[j]); err != nil {
				slog.Warn("store vector", "slug", e.Slug, "err", err)
				continue
			}
			embedded++
		}
	}

	slog.Info("ontologist: embedded", "count", embedded)
	return nil
}

func (o *Ontologist) callEmbedSidecar(ctx context.Context, texts []string) ([][]float32, error) {
	body, _ := json.Marshal(map[string]any{"texts": texts})
	req, err := http.NewRequestWithContext(ctx, "POST", o.embedURL+"/embed", bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")

	resp, err := o.httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("embed sidecar HTTP %d: %s", resp.StatusCode, respBody)
	}

	var result struct {
		Embeddings [][]float32 `json:"embeddings"`
	}
	if err := json.Unmarshal(respBody, &result); err != nil {
		return nil, fmt.Errorf("decode embed response: %w", err)
	}
	return result.Embeddings, nil
}

func (o *Ontologist) storeVector(ctx context.Context, slug, name, definition string, vec []float32) error {
	vecStr := pgvectorString(vec)
	_, err := o.pool.Exec(ctx,
		`INSERT INTO vectors (slug, chunk_index, source, name, description, embedding)
		 VALUES ($1, 0, 'entity', $2, $3, $4)
		 ON CONFLICT (slug, chunk_index) DO UPDATE SET
		   name = EXCLUDED.name, description = EXCLUDED.description, embedding = EXCLUDED.embedding`,
		slug, name, definition, vecStr,
	)
	return err
}

func pgvectorString(vec []float32) string {
	parts := make([]string, len(vec))
	for i, v := range vec {
		parts[i] = fmt.Sprintf("%f", v)
	}
	return "[" + strings.Join(parts, ",") + "]"
}

type candidatePair struct {
	SlugA      string
	NameA      string
	DefA       string
	SlugB      string
	NameB      string
	DefB       string
	Similarity float64
}

func (o *Ontologist) discoverPairs(ctx context.Context) ([]candidatePair, error) {
	rows, err := o.pool.Query(ctx, `
		WITH project_vectors AS (
			SELECT v.slug, v.name, v.description, v.embedding
			FROM vectors v
			JOIN nodes n ON n.slug = v.slug
			WHERE n.project_id = $1 AND n.type = 'Entity'
		)
		SELECT a.slug, a.name, a.description,
		       b.slug, b.name, b.description,
		       1 - (a.embedding <=> b.embedding) as similarity
		FROM project_vectors a, project_vectors b
		WHERE a.slug < b.slug
		  AND 1 - (a.embedding <=> b.embedding) > $2
		ORDER BY similarity DESC
		LIMIT 500`,
		o.projectID, o.simThreshold,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var pairs []candidatePair
	for rows.Next() {
		var p candidatePair
		if err := rows.Scan(&p.SlugA, &p.NameA, &p.DefA, &p.SlugB, &p.NameB, &p.DefB, &p.Similarity); err != nil {
			continue
		}
		pairs = append(pairs, p)
	}
	return pairs, nil
}

type edgeDecision struct {
	FromSlug string `json:"from_slug"`
	ToSlug   string `json:"to_slug"`
	EdgeType string `json:"edge_type"`
	Reason   string `json:"reason"`
}

func (o *Ontologist) classifyEdges(ctx context.Context, pairs []candidatePair, entities []entityForEmbed) (int, error) {
	batchSize := 20
	created := 0

	for i := 0; i < len(pairs); i += batchSize {
		end := i + batchSize
		if end > len(pairs) {
			end = len(pairs)
		}
		batch := pairs[i:end]

		decisions, err := o.classifyBatch(ctx, batch)
		if err != nil {
			slog.Error("ontologist: classify batch failed", "offset", i, "err", err)
			continue
		}

		for _, d := range decisions {
			if d.EdgeType == "none" || d.EdgeType == "" {
				continue
			}
			props := map[string]any{"reason": d.Reason, "source": "distill-ontologist"}
			propsJSON, _ := json.Marshal(props)
			_, err := o.pool.Exec(ctx,
				`INSERT INTO edges (from_slug, to_slug, type, properties)
				 VALUES ($1, $2, $3, $4)
				 ON CONFLICT DO NOTHING`,
				d.FromSlug, d.ToSlug, d.EdgeType, propsJSON,
			)
			if err != nil {
				slog.Warn("ontologist: insert edge", "from", d.FromSlug, "to", d.ToSlug, "err", err)
				continue
			}
			created++
		}
	}

	return created, nil
}

type discoveredType struct {
	Name       string `json:"name"`
	Definition string `json:"definition"`
}

func (o *Ontologist) discoverEntityTypes(ctx context.Context, entities []entityForEmbed) ([]discoveredType, error) {
	// Load edges between entities that we just created
	rows, err := o.pool.Query(ctx, `
		SELECT e.from_slug, e.to_slug, e.type
		FROM edges e
		JOIN nodes nf ON nf.slug = e.from_slug AND nf.type = 'Entity' AND nf.project_id = $1
		JOIN nodes nt ON nt.slug = e.to_slug AND nt.type = 'Entity' AND nt.project_id = $1
		WHERE e.type NOT IN ('isA', 'hasEvidence', 'evidenceFrom')`,
		o.projectID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	type edge struct{ from, to, typ string }
	var edges []edge
	for rows.Next() {
		var e edge
		if err := rows.Scan(&e.from, &e.to, &e.typ); err != nil {
			continue
		}
		edges = append(edges, e)
	}

	// Build entity name lookup
	nameOf := map[string]string{}
	for _, e := range entities {
		nameOf[e.Slug] = e.Name
	}

	// Format the graph structure for the LLM
	var sb strings.Builder
	sb.WriteString("ENTITIES:\n")
	for _, e := range entities {
		fmt.Fprintf(&sb, "- [%s] %s\n", e.Slug, formatEntityText(e))
	}
	sb.WriteString("\nRELATIONSHIPS:\n")
	for _, e := range edges {
		fmt.Fprintf(&sb, "- %s --%s--> %s\n", nameOf[e.from], e.typ, nameOf[e.to])
	}

	systemPrompt := prompts.OntologyDesignSystemPrompt
	userPrompt := prompts.OntologyDesignUserPrompt(o.useCase, sb.String())

	body := map[string]any{
		"model":       o.model,
		"max_tokens":  4096,
		"system":      systemPrompt,
		"messages":    []map[string]string{{"role": "user", "content": userPrompt}},
		"temperature": 0,
	}
	bodyBytes, _ := json.Marshal(body)

	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.anthropic.com/v1/messages", bytes.NewReader(bodyBytes))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-api-key", o.apiKey)
	req.Header.Set("anthropic-version", "2023-06-01")

	resp, err := o.httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("anthropic HTTP %d: %s", resp.StatusCode, respBody)
	}

	var anthropicResp struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
	}
	if err := json.Unmarshal(respBody, &anthropicResp); err != nil {
		return nil, fmt.Errorf("decode response: %w", err)
	}

	for _, block := range anthropicResp.Content {
		if block.Type == "text" {
			text := block.Text
			start := strings.Index(text, "[")
			end := strings.LastIndex(text, "]")
			if start >= 0 && end > start {
				text = text[start : end+1]
			}
			var types []discoveredType
			if err := json.Unmarshal([]byte(text), &types); err != nil {
				return nil, fmt.Errorf("parse types: %w", err)
			}
			for _, t := range types {
				slog.Info("ontologist: discovered type", "name", t.Name, "definition", t.Definition)
			}
			return types, nil
		}
	}
	return nil, fmt.Errorf("no text content in response")
}

type entityTypeDecision struct {
	Slug       string `json:"slug"`
	EntityType string `json:"entity_type"`
}

func (o *Ontologist) classifyEntities(ctx context.Context, entities []entityForEmbed, types []discoveredType) (int, error) {
	// Format type list
	var typeList strings.Builder
	for _, t := range types {
		fmt.Fprintf(&typeList, "- %s: %s\n", t.Name, t.Definition)
	}

	// Batch entities
	batchSize := 40
	classified := 0

	for i := 0; i < len(entities); i += batchSize {
		end := i + batchSize
		if end > len(entities) {
			end = len(entities)
		}
		batch := entities[i:end]

		var entList strings.Builder
		for _, e := range batch {
			fmt.Fprintf(&entList, "- [%s] %s\n", e.Slug, formatEntityText(e))
		}

		systemPrompt := prompts.EntityClassificationSystemPrompt
		userPrompt := prompts.EntityClassificationUserPrompt(typeList.String(), entList.String())

		body := map[string]any{
			"model":       o.model,
			"max_tokens":  4096,
			"system":      systemPrompt,
			"messages":    []map[string]string{{"role": "user", "content": userPrompt}},
			"temperature": 0,
		}
		bodyBytes, _ := json.Marshal(body)

		req, err := http.NewRequestWithContext(ctx, "POST", "https://api.anthropic.com/v1/messages", bytes.NewReader(bodyBytes))
		if err != nil {
			return classified, err
		}
		req.Header.Set("Content-Type", "application/json")
		req.Header.Set("x-api-key", o.apiKey)
		req.Header.Set("anthropic-version", "2023-06-01")

		resp, err := o.httpClient.Do(req)
		if err != nil {
			slog.Error("ontologist: classify entities batch failed", "offset", i, "err", err)
			continue
		}
		respBody, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil {
			continue
		}
		if resp.StatusCode != http.StatusOK {
			slog.Error("ontologist: classify entities HTTP error", "status", resp.StatusCode, "body", string(respBody))
			continue
		}

		var anthropicResp struct {
			Content []struct {
				Type string `json:"type"`
				Text string `json:"text"`
			} `json:"content"`
		}
		if err := json.Unmarshal(respBody, &anthropicResp); err != nil {
			continue
		}

		for _, block := range anthropicResp.Content {
			if block.Type != "text" {
				continue
			}
			text := block.Text
			start := strings.Index(text, "[")
			endIdx := strings.LastIndex(text, "]")
			if start >= 0 && endIdx > start {
				text = text[start : endIdx+1]
			}
			var decisions []entityTypeDecision
			if err := json.Unmarshal([]byte(text), &decisions); err != nil {
				slog.Error("ontologist: parse entity type decisions", "err", err)
				continue
			}

			for _, d := range decisions {
				typeSlug := makeSlug(d.EntityType)
				// Ensure EntityType node exists
				typeProps := map[string]any{"name": d.EntityType}
				for _, t := range types {
					if t.Name == d.EntityType {
						typeProps["definition"] = t.Definition
						break
					}
				}
				typeJSON, _ := json.Marshal(typeProps)
				o.pool.Exec(ctx,
					`INSERT INTO nodes (slug, type, properties, project_id)
					 VALUES ($1, 'EntityType', $2, $3)
					 ON CONFLICT (slug) DO UPDATE SET properties = EXCLUDED.properties`,
					typeSlug, typeJSON, o.projectID,
				)

				// Create isA edge
				_, err := o.pool.Exec(ctx,
					`INSERT INTO edges (from_slug, to_slug, type, properties)
					 VALUES ($1, $2, 'isA', '{}')
					 ON CONFLICT DO NOTHING`,
					d.Slug, typeSlug,
				)
				if err != nil {
					continue
				}
				classified++
			}
		}
	}

	return classified, nil
}

func (o *Ontologist) liftEdgesToTypes(ctx context.Context) (int, error) {
	rows, err := o.pool.Query(ctx, `
		WITH entity_types AS (
			SELECT e.from_slug AS entity_slug, e.to_slug AS type_slug
			FROM edges e
			JOIN nodes n ON n.slug = e.to_slug AND n.type = 'EntityType'
			JOIN nodes src ON src.slug = e.from_slug AND src.project_id = $1
			WHERE e.type = 'isA'
		),
		custom_edges AS (
			SELECT e.from_slug, e.to_slug, e.type
			FROM edges e
			JOIN nodes nf ON nf.slug = e.from_slug AND nf.type = 'Entity' AND nf.project_id = $1
			JOIN nodes nt ON nt.slug = e.to_slug AND nt.type = 'Entity' AND nt.project_id = $1
			WHERE e.type NOT IN ('isA', 'hasEvidence', 'evidenceFrom')
		)
		SELECT DISTINCT et_from.type_slug, et_to.type_slug, ce.type
		FROM custom_edges ce
		JOIN entity_types et_from ON et_from.entity_slug = ce.from_slug
		JOIN entity_types et_to ON et_to.entity_slug = ce.to_slug
		WHERE et_from.type_slug != et_to.type_slug`,
		o.projectID,
	)
	if err != nil {
		return 0, err
	}
	defer rows.Close()

	created := 0
	for rows.Next() {
		var fromType, toType, edgeType string
		if err := rows.Scan(&fromType, &toType, &edgeType); err != nil {
			continue
		}
		props := map[string]any{"source": "distill-ontologist", "lifted": true}
		propsJSON, _ := json.Marshal(props)
		_, err := o.pool.Exec(ctx,
			`INSERT INTO edges (from_slug, to_slug, type, properties)
			 VALUES ($1, $2, $3, $4)
			 ON CONFLICT DO NOTHING`,
			fromType, toType, edgeType, propsJSON,
		)
		if err != nil {
			slog.Warn("ontologist: insert type edge", "from", fromType, "to", toType, "err", err)
			continue
		}
		created++
	}
	return created, nil
}

type ontologyRefinement struct {
	MergeTypes []struct {
		From string `json:"from"`
		Into string `json:"into"`
	} `json:"merge_types"`
	RenameTypes []struct {
		From string `json:"from"`
		To   string `json:"to"`
	} `json:"rename_types"`
	RemoveEdges []struct {
		From     string `json:"from"`
		To       string `json:"to"`
		EdgeType string `json:"edge_type"`
	} `json:"remove_edges"`
	AddEdges []struct {
		From     string `json:"from"`
		To       string `json:"to"`
		EdgeType string `json:"edge_type"`
	} `json:"add_edges"`
}

func (o *Ontologist) refineOntology(ctx context.Context) error {
	// Load the full ontology: types + edges between them
	typeRows, err := o.pool.Query(ctx,
		`SELECT slug, properties->>'name', COALESCE(properties->>'definition', '')
		 FROM nodes WHERE type = 'EntityType' AND project_id = $1`,
		o.projectID,
	)
	if err != nil {
		return err
	}
	defer typeRows.Close()

	type typeInfo struct{ slug, name, def string }
	var types []typeInfo
	for typeRows.Next() {
		var t typeInfo
		if err := typeRows.Scan(&t.slug, &t.name, &t.def); err != nil {
			continue
		}
		types = append(types, t)
	}

	edgeRows, err := o.pool.Query(ctx, `
		SELECT nf.properties->>'name', nt.properties->>'name', e.type
		FROM edges e
		JOIN nodes nf ON nf.slug = e.from_slug AND nf.type = 'EntityType' AND nf.project_id = $1
		JOIN nodes nt ON nt.slug = e.to_slug AND nt.type = 'EntityType' AND nt.project_id = $1`,
		o.projectID,
	)
	if err != nil {
		return err
	}
	defer edgeRows.Close()

	type typeEdge struct{ from, to, typ string }
	var edges []typeEdge
	for edgeRows.Next() {
		var e typeEdge
		if err := edgeRows.Scan(&e.from, &e.to, &e.typ); err != nil {
			continue
		}
		edges = append(edges, e)
	}

	// Count entities per type
	countRows, err := o.pool.Query(ctx, `
		SELECT n.properties->>'name', count(*)
		FROM edges e
		JOIN nodes n ON n.slug = e.to_slug AND n.type = 'EntityType'
		JOIN nodes src ON src.slug = e.from_slug AND src.project_id = $1
		WHERE e.type = 'isA'
		GROUP BY n.properties->>'name'`,
		o.projectID,
	)
	if err != nil {
		return err
	}
	defer countRows.Close()

	typeCounts := map[string]int{}
	for countRows.Next() {
		var name string
		var count int
		if err := countRows.Scan(&name, &count); err != nil {
			continue
		}
		typeCounts[name] = count
	}

	// Load sample entities per type for context
	sampleRows, err := o.pool.Query(ctx, `
		SELECT et.properties->>'name' AS type_name,
		       n.properties->>'name' AS entity_name,
		       n.properties AS props
		FROM edges e
		JOIN nodes et ON et.slug = e.to_slug AND et.type = 'EntityType'
		JOIN nodes n ON n.slug = e.from_slug AND n.type = 'Entity' AND n.project_id = $1
		WHERE e.type = 'isA'
		ORDER BY type_name, entity_name`,
		o.projectID,
	)
	if err != nil {
		return err
	}
	defer sampleRows.Close()

	sampleCore := map[string]bool{"name": true, "definition": true, "aliases": true, "domain": true, "source": true}
	typeSamples := map[string][]string{}
	for sampleRows.Next() {
		var typeName, entityName string
		var propsRaw []byte
		if err := sampleRows.Scan(&typeName, &entityName, &propsRaw); err != nil {
			continue
		}
		detail := entityName
		var sampleProps map[string]any
		json.Unmarshal(propsRaw, &sampleProps)
		for k, v := range sampleProps {
			if sampleCore[k] || strings.HasPrefix(k, "tag_") {
				continue
			}
			if s, ok := v.(string); ok && s != "" {
				detail += " [" + k + ": " + s + "]"
			}
		}
		if len(typeSamples[typeName]) < 5 {
			typeSamples[typeName] = append(typeSamples[typeName], detail)
		}
	}

	// Format the ontology for the LLM
	var sb strings.Builder
	sb.WriteString("ENTITY TYPES:\n")
	for _, t := range types {
		fmt.Fprintf(&sb, "\n## %s (%d entities): %s\n", t.name, typeCounts[t.name], t.def)
		if samples, ok := typeSamples[t.name]; ok {
			sb.WriteString("  Sample entities:\n")
			for _, s := range samples {
				fmt.Fprintf(&sb, "    - %s\n", s)
			}
		}
	}
	sb.WriteString("\nONTOLOGY EDGES (between types):\n")
	for _, e := range edges {
		fmt.Fprintf(&sb, "- %s --%s--> %s\n", e.from, e.typ, e.to)
	}

	systemPrompt := prompts.OntologyRefinementSystemPrompt
	userPrompt := prompts.OntologyRefinementUserPrompt(o.useCase, sb.String())

	body := map[string]any{
		"model":       o.model,
		"max_tokens":  4096,
		"system":      systemPrompt,
		"messages":    []map[string]string{{"role": "user", "content": userPrompt}},
		"temperature": 0,
	}
	bodyBytes, _ := json.Marshal(body)

	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.anthropic.com/v1/messages", bytes.NewReader(bodyBytes))
	if err != nil {
		return err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-api-key", o.apiKey)
	req.Header.Set("anthropic-version", "2023-06-01")

	resp, err := o.httpClient.Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return err
	}
	if resp.StatusCode != http.StatusOK {
		return fmt.Errorf("anthropic HTTP %d: %s", resp.StatusCode, respBody)
	}

	var anthropicResp struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
	}
	if err := json.Unmarshal(respBody, &anthropicResp); err != nil {
		return fmt.Errorf("decode response: %w", err)
	}

	var refinement ontologyRefinement
	for _, block := range anthropicResp.Content {
		if block.Type == "text" {
			text := block.Text
			start := strings.Index(text, "{")
			end := strings.LastIndex(text, "}")
			if start >= 0 && end > start {
				text = text[start : end+1]
			}
			if err := json.Unmarshal([]byte(text), &refinement); err != nil {
				return fmt.Errorf("parse refinement: %w", err)
			}
			break
		}
	}

	// Build slug lookup
	slugOf := map[string]string{}
	for _, t := range types {
		slugOf[t.name] = t.slug
	}

	// Apply merges
	for _, m := range refinement.MergeTypes {
		fromSlug := slugOf[m.From]
		intoSlug := slugOf[m.Into]
		if fromSlug == "" || intoSlug == "" {
			continue
		}
		// Move all isA edges from old type to new type
		res, err := o.pool.Exec(ctx,
			`UPDATE edges SET to_slug = $1 WHERE to_slug = $2 AND type = 'isA'`,
			intoSlug, fromSlug,
		)
		if err != nil {
			slog.Warn("ontologist: merge type failed", "from", m.From, "into", m.Into, "err", err)
			continue
		}
		// Move ontology edges
		o.pool.Exec(ctx, `UPDATE edges SET from_slug = $1 WHERE from_slug = $2 AND type != 'isA'`, intoSlug, fromSlug)
		o.pool.Exec(ctx, `UPDATE edges SET to_slug = $1 WHERE to_slug = $2 AND type != 'isA'`, intoSlug, fromSlug)
		// Delete the old type node
		o.pool.Exec(ctx, `DELETE FROM nodes WHERE slug = $1`, fromSlug)
		slog.Info("ontologist: merged type", "from", m.From, "into", m.Into, "moved", res.RowsAffected())
	}

	// Apply renames
	for _, r := range refinement.RenameTypes {
		slug := slugOf[r.From]
		if slug == "" {
			continue
		}
		newSlug := makeSlug(r.To)
		// Update properties
		o.pool.Exec(ctx,
			`UPDATE nodes SET slug = $1, properties = jsonb_set(properties, '{name}', to_jsonb($2::text))
			 WHERE slug = $3 AND type = 'EntityType'`,
			newSlug, r.To, slug,
		)
		// Update all edges referencing old slug
		o.pool.Exec(ctx, `UPDATE edges SET from_slug = $1 WHERE from_slug = $2`, newSlug, slug)
		o.pool.Exec(ctx, `UPDATE edges SET to_slug = $1 WHERE to_slug = $2`, newSlug, slug)
		slog.Info("ontologist: renamed type", "from", r.From, "to", r.To)
	}

	// Apply edge removals
	for _, e := range refinement.RemoveEdges {
		fromSlug := slugOf[e.From]
		toSlug := slugOf[e.To]
		if fromSlug == "" || toSlug == "" {
			continue
		}
		o.pool.Exec(ctx, `DELETE FROM edges WHERE from_slug = $1 AND to_slug = $2 AND type = $3`, fromSlug, toSlug, e.EdgeType)
		slog.Info("ontologist: removed edge", "from", e.From, "to", e.To, "type", e.EdgeType)
	}

	// Apply edge additions
	for _, e := range refinement.AddEdges {
		fromSlug := slugOf[e.From]
		toSlug := slugOf[e.To]
		if fromSlug == "" || toSlug == "" {
			continue
		}
		props := map[string]any{"source": "distill-ontologist-refine"}
		propsJSON, _ := json.Marshal(props)
		o.pool.Exec(ctx,
			`INSERT INTO edges (from_slug, to_slug, type, properties) VALUES ($1, $2, $3, $4) ON CONFLICT DO NOTHING`,
			fromSlug, toSlug, e.EdgeType, propsJSON,
		)
		slog.Info("ontologist: added edge", "from", e.From, "to", e.To, "type", e.EdgeType)
	}

	return nil
}

func (o *Ontologist) classifyBatch(ctx context.Context, pairs []candidatePair) ([]edgeDecision, error) {
	var sb strings.Builder
	for i, p := range pairs {
		fmt.Fprintf(&sb, "%d. [%s] %s: %s\n   [%s] %s: %s\n   similarity: %.3f\n\n",
			i+1, p.SlugA, p.NameA, p.DefA, p.SlugB, p.NameB, p.DefB, p.Similarity)
	}

	systemPrompt := prompts.EdgeClassificationDiscoverySystemPrompt(o.useCase)
	userPrompt := prompts.EdgeClassificationDiscoveryUserPrompt(sb.String())

	body := map[string]any{
		"model":       o.model,
		"max_tokens":  4096,
		"system":      systemPrompt,
		"messages":    []map[string]string{{"role": "user", "content": userPrompt}},
		"temperature": 0,
	}
	bodyBytes, _ := json.Marshal(body)

	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.anthropic.com/v1/messages", bytes.NewReader(bodyBytes))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-api-key", o.apiKey)
	req.Header.Set("anthropic-version", "2023-06-01")

	resp, err := o.httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("anthropic HTTP %d: %s", resp.StatusCode, respBody)
	}

	var anthropicResp struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
	}
	if err := json.Unmarshal(respBody, &anthropicResp); err != nil {
		return nil, fmt.Errorf("decode response: %w", err)
	}

	for _, block := range anthropicResp.Content {
		if block.Type == "text" {
			text := block.Text
			start := strings.Index(text, "[")
			end := strings.LastIndex(text, "]")
			if start >= 0 && end > start {
				text = text[start : end+1]
			}
			var decisions []edgeDecision
			if err := json.Unmarshal([]byte(text), &decisions); err != nil {
				return nil, fmt.Errorf("parse decisions: %w", err)
			}
			return decisions, nil
		}
	}

	return nil, fmt.Errorf("no text content in response")
}
