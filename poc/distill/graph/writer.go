package graph

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"github.com/collibra/distill/extract"
	"github.com/collibra/distill/schema"
)

type Writer struct {
	pool         *pgxpool.Pool
	projectID    string
	embedURL     string
	simThreshold float64
	httpClient   *http.Client
	DedupStats   DedupStats
}

type DedupStats struct {
	AliasMerges     int
	EmbeddingMerges int
	NewEntities     int
}

func NewWriter(ctx context.Context, databaseURL, projectID string) (*Writer, error) {
	pool, err := pgxpool.New(ctx, databaseURL)
	if err != nil {
		return nil, fmt.Errorf("connect to ce database: %w", err)
	}
	if err := pool.Ping(ctx); err != nil {
		return nil, fmt.Errorf("ping ce database: %w", err)
	}
	return &Writer{pool: pool, projectID: projectID, simThreshold: 0.90}, nil
}

// EnableDedup activates embedding-based dedup. Call after NewWriter.
func (w *Writer) EnableDedup(embedURL string, simThreshold float64) {
	w.embedURL = strings.TrimRight(embedURL, "/")
	if simThreshold > 0 {
		w.simThreshold = simThreshold
	}
	w.httpClient = &http.Client{Timeout: 10 * time.Second}
}

func (w *Writer) Close() {
	w.pool.Close()
}

// Pool returns the underlying connection pool for direct graph operations.
func (w *Writer) Pool() *pgxpool.Pool {
	return w.pool
}

func (w *Writer) EnsureProject(ctx context.Context, name, description string, ontologyConfig map[string]any) error {
	ontCfg := []byte("{}")
	if len(ontologyConfig) > 0 {
		var err error
		ontCfg, err = json.Marshal(ontologyConfig)
		if err != nil {
			return fmt.Errorf("marshal ontology config: %w", err)
		}
	}
	_, err := w.pool.Exec(ctx,
		`INSERT INTO projects (id, name, description, ontology_config)
		 VALUES ($1, $2, $3, $4)
		 ON CONFLICT (id) DO UPDATE SET name = $2, description = $3, ontology_config = $4`,
		w.projectID, name, description, ontCfg,
	)
	return err
}

func (w *Writer) EnsureEntityType(ctx context.Context, slug, name, definition string) error {
	props := map[string]any{"name": name, "definition": definition}
	propsJSON, _ := json.Marshal(props)
	_, err := w.pool.Exec(ctx,
		`INSERT INTO nodes (slug, type, properties, project_id)
		 VALUES ($1, 'EntityType', $2, $3)
		 ON CONFLICT (slug) DO UPDATE SET properties = EXCLUDED.properties`,
		slug, propsJSON, w.projectID,
	)
	return err
}

// EnsureDocument creates a Document node for a source file path (idempotent).
func (w *Writer) EnsureDocument(ctx context.Context, filePath string) (string, error) {
	slug := "doc-" + makeSlugLong(filePath)
	props := map[string]any{
		"name": filePath,
		"path": filePath,
	}
	propsJSON, _ := json.Marshal(props)
	_, err := w.pool.Exec(ctx,
		`INSERT INTO nodes (slug, type, properties, project_id)
		 VALUES ($1, 'Document', $2, $3)
		 ON CONFLICT (slug) DO UPDATE SET properties = EXCLUDED.properties`,
		slug, propsJSON, w.projectID,
	)
	return slug, err
}

// findByAliasOverlap checks if an existing entity's name matches one of the
// new concept's aliases, or if any new alias matches an existing entity name.
// Returns the existing slug or "" if no match.
func (w *Writer) findByAliasOverlap(ctx context.Context, concept extract.Concept) string {
	if len(concept.Aliases) == 0 {
		return ""
	}
	lowerAliases := make([]string, len(concept.Aliases))
	for i, a := range concept.Aliases {
		lowerAliases[i] = strings.ToLower(strings.TrimSpace(a))
	}

	// Check if any existing entity name matches one of the new aliases.
	row := w.pool.QueryRow(ctx,
		`SELECT slug FROM nodes
		 WHERE type = 'Entity' AND project_id = $1
		   AND lower(properties->>'name') = ANY($2)
		 LIMIT 1`,
		w.projectID, lowerAliases,
	)
	var slug string
	if row.Scan(&slug) == nil && slug != "" {
		return slug
	}

	// Check if the new name matches any existing entity's aliases.
	lowerName := strings.ToLower(strings.TrimSpace(concept.Name))
	row = w.pool.QueryRow(ctx,
		`SELECT slug FROM nodes
		 WHERE type = 'Entity' AND project_id = $1
		   AND lower(properties->>'aliases') LIKE '%' || $2 || '%'
		 LIMIT 1`,
		w.projectID, lowerName,
	)
	if row.Scan(&slug) == nil && slug != "" {
		return slug
	}
	return ""
}

// findByEmbedding embeds the concept text and searches for a near-duplicate
// in the vectors table. Returns the existing slug and similarity, or "" if
// no match above threshold.
func (w *Writer) findByEmbedding(ctx context.Context, concept extract.Concept) (string, float64) {
	if w.embedURL == "" {
		return "", 0
	}

	text := concept.Name + ": " + concept.Definition
	vec, err := w.embed(ctx, text)
	if err != nil {
		slog.Debug("dedup embed failed", "name", concept.Name, "err", err)
		return "", 0
	}

	vecStr := pgvectorString(vec)
	row := w.pool.QueryRow(ctx, `
		SELECT v.slug, 1 - (v.embedding <=> $1::vector) AS sim
		FROM vectors v
		JOIN nodes n ON n.slug = v.slug AND n.type = 'Entity' AND n.project_id = $2
		WHERE v.chunk_index = 0 AND v.source = 'entity'
		ORDER BY v.embedding <=> $1::vector
		LIMIT 1`,
		vecStr, w.projectID,
	)

	var matchSlug string
	var sim float64
	if row.Scan(&matchSlug, &sim) == nil && sim >= w.simThreshold {
		return matchSlug, sim
	}
	return "", 0
}

func (w *Writer) embed(ctx context.Context, text string) ([]float32, error) {
	body, _ := json.Marshal(map[string]any{"texts": []string{text}})
	req, err := http.NewRequestWithContext(ctx, "POST", w.embedURL+"/embed", bytes.NewReader(body))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	resp, err := w.httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("embed HTTP %d: %s", resp.StatusCode, respBody)
	}
	var result struct {
		Embeddings [][]float32 `json:"embeddings"`
	}
	if err := json.Unmarshal(respBody, &result); err != nil {
		return nil, err
	}
	if len(result.Embeddings) == 0 {
		return nil, fmt.Errorf("empty embeddings response")
	}
	return result.Embeddings[0], nil
}

// formatPropertyValue converts a dynamic property value to a storable string.
func formatPropertyValue(v any) string {
	switch val := v.(type) {
	case string:
		return val
	case []string:
		return strings.Join(val, ", ")
	case []any:
		var strs []string
		for _, item := range val {
			if s, ok := item.(string); ok {
				strs = append(strs, s)
			}
		}
		return strings.Join(strs, ", ")
	default:
		return fmt.Sprintf("%v", v)
	}
}

// mergeIntoExisting updates an existing entity with new aliases, evidence,
// and a longer definition if applicable.
func (w *Writer) mergeIntoExisting(ctx context.Context, existingSlug string, concept extract.Concept, sourceFile string) error {
	// Fetch current properties.
	var propsRaw []byte
	err := w.pool.QueryRow(ctx,
		`SELECT properties FROM nodes WHERE slug = $1`, existingSlug,
	).Scan(&propsRaw)
	if err != nil {
		return fmt.Errorf("read existing entity %s: %w", existingSlug, err)
	}
	var props map[string]any
	json.Unmarshal(propsRaw, &props)
	if props == nil {
		props = map[string]any{}
	}

	// Merge aliases: union existing + new.
	existingAliases := ""
	if a, ok := props["aliases"].(string); ok {
		existingAliases = a
	}
	aliasSet := map[string]bool{}
	for _, a := range strings.Split(existingAliases, ", ") {
		a = strings.TrimSpace(a)
		if a != "" {
			aliasSet[strings.ToLower(a)] = true
		}
	}
	for _, a := range concept.Aliases {
		a = strings.TrimSpace(a)
		if a != "" {
			aliasSet[strings.ToLower(a)] = true
		}
	}
	// Add the new name as an alias if different from existing name.
	existingName, _ := props["name"].(string)
	if !strings.EqualFold(concept.Name, existingName) {
		aliasSet[strings.ToLower(concept.Name)] = true
	}
	var allAliases []string
	for a := range aliasSet {
		allAliases = append(allAliases, a)
	}
	props["aliases"] = strings.Join(allAliases, ", ")

	// Keep longer definition.
	existingDef, _ := props["definition"].(string)
	if len(concept.Definition) > len(existingDef) {
		props["definition"] = concept.Definition
	}

	// Merge dynamic properties from concept.Properties.
	mergeCSV := func(key string, newVals []string) {
		existing, _ := props[key].(string)
		set := map[string]bool{}
		for _, v := range strings.Split(existing, ", ") {
			v = strings.TrimSpace(v)
			if v != "" {
				set[v] = true
			}
		}
		for _, v := range newVals {
			v = strings.TrimSpace(v)
			if v != "" {
				set[v] = true
			}
		}
		if len(set) > 0 {
			var all []string
			for v := range set {
				all = append(all, v)
			}
			props[key] = strings.Join(all, ", ")
		}
	}

	for k, v := range concept.Properties {
		switch val := v.(type) {
		case []any, []string:
			mergeCSV(k, toStringSlice(v))
		case string:
			if val == "" {
				continue
			}
			existing, _ := props[k].(string)
			if existing == "" {
				props[k] = val
			} else if !strings.Contains(existing, val) {
				props[k] = existing + "; " + val
			}
		default:
			if v != nil {
				props[k] = v
			}
		}
	}

	propsJSON, _ := json.Marshal(props)
	_, err = w.pool.Exec(ctx,
		`UPDATE nodes SET properties = $1 WHERE slug = $2`,
		propsJSON, existingSlug,
	)
	if err != nil {
		return fmt.Errorf("merge into %s: %w", existingSlug, err)
	}

	// Add evidence from the new source file.
	evParts := formatEvidence(concept)
	if evParts != "" && sourceFile != "" {
		evSlug := "ev-" + existingSlug + "-" + makeSlug(filepath.Base(sourceFile))
		evProps := map[string]any{
			"name":        concept.Name + " — evidence",
			"definition":  evParts,
			"source_file": sourceFile,
		}
		evJSON, _ := json.Marshal(evProps)
		w.pool.Exec(ctx,
			`INSERT INTO nodes (slug, type, properties, project_id)
			 VALUES ($1, 'Evidence', $2, $3)
			 ON CONFLICT (slug) DO UPDATE SET properties = EXCLUDED.properties`,
			evSlug, evJSON, w.projectID,
		)
		w.pool.Exec(ctx,
			`INSERT INTO edges (from_slug, to_slug, type, properties)
			 VALUES ($1, $2, 'hasEvidence', '{}') ON CONFLICT DO NOTHING`,
			existingSlug, evSlug,
		)
		docSlug := "doc-" + makeSlugLong(sourceFile)
		w.pool.Exec(ctx,
			`INSERT INTO edges (from_slug, to_slug, type, properties)
			 VALUES ($1, $2, 'evidenceFrom', '{}') ON CONFLICT DO NOTHING`,
			evSlug, docSlug,
		)
	}

	return nil
}

func (w *Writer) WriteEntity(ctx context.Context, concept extract.Concept, sourceFile string) error {
	w.DedupStats.NewEntities++
	slug := makeSlug(concept.Name)

	props := map[string]any{
		"name":       concept.Name,
		"definition": concept.Definition,
		"source":     "distill",
	}
	if concept.Domain != "" {
		props["domain"] = concept.Domain
	}
	if len(concept.Aliases) > 0 {
		props["aliases"] = strings.Join(concept.Aliases, ", ")
	}
	// Dynamic properties from ontology.
	for k, v := range concept.Properties {
		formatted := formatPropertyValue(v)
		if formatted != "" {
			props[k] = formatted
		}
	}
	for k, v := range concept.Tags {
		props["tag_"+k] = v
	}

	propsJSON, _ := json.Marshal(props)

	tx, err := w.pool.Begin(ctx)
	if err != nil {
		return err
	}
	defer tx.Rollback(ctx)

	// Entity node
	_, err = tx.Exec(ctx,
		`INSERT INTO nodes (slug, type, properties, project_id)
		 VALUES ($1, 'Entity', $2, $3)
		 ON CONFLICT (slug) DO UPDATE SET properties = EXCLUDED.properties, project_id = EXCLUDED.project_id`,
		slug, propsJSON, w.projectID,
	)
	if err != nil {
		return fmt.Errorf("insert entity %s: %w", slug, err)
	}

	// Evidence node — one per entity per source file
	evParts := formatEvidence(concept)
	if evParts != "" {
		evSlug := "ev-" + slug
		if sourceFile != "" {
			evSlug = "ev-" + slug + "-" + makeSlug(filepath.Base(sourceFile))
		}
		evProps := map[string]any{
			"name":       concept.Name + " — evidence",
			"definition": evParts,
		}
		if sourceFile != "" {
			evProps["source_file"] = sourceFile
		}
		evJSON, _ := json.Marshal(evProps)
		_, err = tx.Exec(ctx,
			`INSERT INTO nodes (slug, type, properties, project_id)
			 VALUES ($1, 'Evidence', $2, $3)
			 ON CONFLICT (slug) DO UPDATE SET properties = EXCLUDED.properties, project_id = EXCLUDED.project_id`,
			evSlug, evJSON, w.projectID,
		)
		if err != nil {
			return fmt.Errorf("insert evidence %s: %w", evSlug, err)
		}

		_, err = tx.Exec(ctx,
			`INSERT INTO edges (from_slug, to_slug, type, properties)
			 VALUES ($1, $2, 'hasEvidence', '{}')
			 ON CONFLICT DO NOTHING`,
			slug, evSlug,
		)
		if err != nil {
			return fmt.Errorf("insert hasEvidence edge for %s: %w", slug, err)
		}

		if sourceFile != "" {
			docSlug := "doc-" + makeSlugLong(sourceFile)
			_, err = tx.Exec(ctx,
				`INSERT INTO edges (from_slug, to_slug, type, properties)
				 VALUES ($1, $2, 'evidenceFrom', '{}')
				 ON CONFLICT DO NOTHING`,
				evSlug, docSlug,
			)
			if err != nil {
				return fmt.Errorf("insert evidenceFrom edge for %s: %w", evSlug, err)
			}
		}
	}

	if err := tx.Commit(ctx); err != nil {
		return err
	}

	// Store embedding so future entities can dedup against this one.
	if w.embedURL != "" {
		text := concept.Name + ": " + concept.Definition
		if vec, err := w.embed(ctx, text); err == nil {
			vecStr := pgvectorString(vec)
			w.pool.Exec(ctx,
				`INSERT INTO vectors (slug, chunk_index, source, name, description, embedding)
				 VALUES ($1, 0, 'entity', $2, $3, $4)
				 ON CONFLICT (slug, chunk_index) DO UPDATE SET
				   name = EXCLUDED.name, description = EXCLUDED.description, embedding = EXCLUDED.embedding`,
				slug, concept.Name, concept.Definition, vecStr,
			)
		}
	}

	return nil
}

func (w *Writer) ListExistingEntities(ctx context.Context) ([]string, error) {
	rows, err := w.pool.Query(ctx,
		`SELECT properties->>'name' FROM nodes WHERE type = 'Entity' AND project_id = $1`,
		w.projectID,
	)
	if err != nil {
		return nil, err
	}
	defer rows.Close()

	var names []string
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			continue
		}
		names = append(names, name)
	}
	return names, nil
}

var slugRe = regexp.MustCompile(`[^a-z0-9-]+`)

func makeSlug(name string) string {
	return makeSlugMax(name, 80)
}

func makeSlugLong(name string) string {
	return makeSlugMax(name, 200)
}

func makeSlugMax(name string, maxLen int) string {
	s := strings.ToLower(name)
	s = strings.ReplaceAll(s, "/", "-")
	s = strings.ReplaceAll(s, " ", "-")
	s = slugRe.ReplaceAllString(s, "")
	s = regexp.MustCompile(`-+`).ReplaceAllString(s, "-")
	s = strings.Trim(s, "-")
	if len(s) > maxLen {
		s = s[:maxLen]
	}
	return s
}

func formatEvidence(c extract.Concept) string {
	var parts []string
	if c.Definition != "" {
		parts = append(parts, c.Definition)
	}
	// Dynamic properties in sorted order for determinism.
	for _, k := range c.SortedPropertyKeys() {
		v := c.Properties[k]
		label := strings.ToUpper(k[:1]) + k[1:]
		formatted := formatPropertyValue(v)
		if formatted != "" {
			parts = append(parts, label+": "+formatted)
		}
	}
	if len(c.Aliases) > 0 {
		parts = append(parts, "Aliases: "+strings.Join(c.Aliases, ", "))
	}
	return strings.Join(parts, "\n")
}

// toStringSlice converts []any or []string to []string.
func toStringSlice(v any) []string {
	switch val := v.(type) {
	case []string:
		return val
	case []any:
		var out []string
		for _, item := range val {
			if s, ok := item.(string); ok {
				out = append(out, s)
			}
		}
		return out
	}
	return nil
}

// EnsureTables creates Table entities from DDL files and from entity properties,
// then creates belongsTo edges from column entities to their tables.
func (w *Writer) EnsureTables(ctx context.Context, ddlPaths []string) (int, error) {
	tables := map[string][]string{} // table name → column names from DDL

	// Parse DDL files for CREATE TABLE statements.
	ddlRe := regexp.MustCompile(`(?i)CREATE\s+TABLE\s+(?:\w+\.)?"?(\w+)"?\s*\(([^;]+)\)`)
	colRe := regexp.MustCompile(`(?i)^\s*"?(\w+)"?\s+(text|real|bigint|integer|date|timestamp|jsonb|boolean)`)
	for _, path := range ddlPaths {
		content, err := os.ReadFile(path)
		if err != nil {
			continue
		}
		for _, match := range ddlRe.FindAllStringSubmatch(string(content), -1) {
			tableName := match[1]
			var cols []string
			for _, line := range strings.Split(match[2], "\n") {
				if cm := colRe.FindStringSubmatch(line); cm != nil {
					cols = append(cols, cm[1])
				}
			}
			tables[tableName] = cols
		}
	}

	// Also collect tables from entity properties.
	rows, err := w.pool.Query(ctx,
		`SELECT slug, properties->>'tables' FROM nodes
		 WHERE type = 'Entity' AND project_id = $1 AND properties->>'tables' IS NOT NULL AND properties->>'tables' != ''`,
		w.projectID,
	)
	if err != nil {
		return 0, err
	}
	defer rows.Close()

	type entityTable struct {
		entitySlug string
		tables     []string
	}
	var ets []entityTable
	for rows.Next() {
		var slug, tablesStr string
		if err := rows.Scan(&slug, &tablesStr); err != nil {
			continue
		}
		var tableNames []string
		for _, t := range strings.Split(tablesStr, ",") {
			t = strings.TrimSpace(t)
			if t != "" {
				tableNames = append(tableNames, t)
				if _, ok := tables[t]; !ok {
					tables[t] = nil
				}
			}
		}
		ets = append(ets, entityTable{entitySlug: slug, tables: tableNames})
	}

	// Create Table entities.
	created := 0
	for tableName, cols := range tables {
		slug := "table-" + makeSlug(tableName)
		def := fmt.Sprintf("Database table: %s", tableName)
		if len(cols) > 0 {
			def = fmt.Sprintf("Database table %s with columns: %s", tableName, strings.Join(cols, ", "))
		}
		tableProps := map[string]any{
			"name":       tableName,
			"definition": def,
			"source":     "distill-table-ensure",
		}
		if len(cols) > 0 {
			tableProps["columns"] = strings.Join(cols, ", ")
		}
		propsJSON, _ := json.Marshal(tableProps)
		tag, err := w.pool.Exec(ctx,
			`INSERT INTO nodes (slug, type, properties, project_id)
			 VALUES ($1, 'Entity', $2, $3)
			 ON CONFLICT (slug) DO NOTHING`,
			slug, propsJSON, w.projectID,
		)
		if err != nil {
			slog.Warn("ensure table entity", "table", tableName, "err", err)
			continue
		}
		if tag.RowsAffected() > 0 {
			created++
		}
	}

	// Create belongsTo edges from entities that reference tables.
	edges := 0
	for _, et := range ets {
		for _, tableName := range et.tables {
			tableSlug := "table-" + makeSlug(tableName)
			propsJSON, _ := json.Marshal(map[string]any{"source": "distill-table-ensure"})
			_, err := w.pool.Exec(ctx,
				`INSERT INTO edges (from_slug, to_slug, type, properties)
				 VALUES ($1, $2, 'belongsTo', $3)
				 ON CONFLICT DO NOTHING`,
				et.entitySlug, tableSlug, propsJSON,
			)
			if err == nil {
				edges++
			}
		}
	}

	// Also link column entities (by matching column names in properties) to tables.
	colEdges := 0
	for tableName, cols := range tables {
		tableSlug := "table-" + makeSlug(tableName)
		for _, col := range cols {
			// Find entities whose slug or columns property mentions this column.
			cRows, err := w.pool.Query(ctx,
				`SELECT slug FROM nodes
				 WHERE type = 'Entity' AND project_id = $1
				   AND (properties->>'columns' ILIKE '%' || $2 || '%'
				    OR  properties->>'name' ILIKE '%' || $3 || '%')`,
				w.projectID, tableName+"."+col, col,
			)
			if err != nil {
				continue
			}
			for cRows.Next() {
				var entSlug string
				if err := cRows.Scan(&entSlug); err != nil {
					continue
				}
				if entSlug == tableSlug {
					continue
				}
				propsJSON, _ := json.Marshal(map[string]any{"source": "distill-table-ensure", "column": col})
				w.pool.Exec(ctx,
					`INSERT INTO edges (from_slug, to_slug, type, properties)
					 VALUES ($1, $2, 'belongsTo', $3)
					 ON CONFLICT DO NOTHING`,
					entSlug, tableSlug, propsJSON,
				)
				colEdges++
			}
			cRows.Close()
		}
	}

	slog.Info("ensure tables", "tables_created", created, "belongsTo_edges", edges, "column_edges", colEdges)
	return created, nil
}

// LinkEntities does deterministic text matching between all entities in the project.
func (w *Writer) LinkEntities(ctx context.Context, ontology *schema.Ontology) (int, error) {
	rows, err := w.pool.Query(ctx,
		`SELECT slug,
		        COALESCE(properties->>'name', ''),
		        COALESCE(properties->>'definition', ''),
		        COALESCE(properties->>'aliases', '')
		 FROM nodes WHERE type = 'Entity' AND project_id = $1`,
		w.projectID,
	)
	if err != nil {
		return 0, err
	}
	defer rows.Close()

	type ent struct {
		slug, name, definition, aliases string
		searchText                       string
	}
	var entities []ent
	for rows.Next() {
		var e ent
		if err := rows.Scan(&e.slug, &e.name, &e.definition, &e.aliases); err != nil {
			continue
		}
		e.searchText = strings.ToLower(e.name + " " + e.definition + " " + e.aliases)
		entities = append(entities, e)
	}

	// Load entity type assignments from isA edges.
	typeOf := map[string]string{} // slug → EntityType name
	tRows, err := w.pool.Query(ctx,
		`SELECT e.from_slug, COALESCE(n.properties->>'name', '')
		 FROM edges e
		 JOIN nodes n ON n.slug = e.to_slug AND n.type = 'EntityType'
		 JOIN nodes src ON src.slug = e.from_slug AND src.project_id = $1
		 WHERE e.type = 'isA'`,
		w.projectID,
	)
	if err != nil {
		return 0, err
	}
	for tRows.Next() {
		var slug, typeName string
		tRows.Scan(&slug, &typeName)
		typeOf[slug] = typeName
	}
	tRows.Close()

	// Build edge type lookup from ontology: (fromType, toType) → edge type name.
	type typePair struct{ from, to string }
	edgeLookup := map[typePair]string{}
	if ontology != nil {
		allTypes := ontology.AllEntityTypeNames()
		for _, et := range ontology.EdgeTypes {
			fromTypes := et.FromTypes
			toTypes := et.ToTypes
			if len(fromTypes) == 0 {
				fromTypes = allTypes
			}
			if len(toTypes) == 0 {
				toTypes = allTypes
			}
			for _, f := range fromTypes {
				for _, t := range toTypes {
					if _, exists := edgeLookup[typePair{f, t}]; !exists {
						edgeLookup[typePair{f, t}] = et.Name
					}
				}
			}
		}
	}

	skip := map[string]bool{
		"the": true, "a": true, "an": true, "of": true, "in": true, "for": true,
		"and": true, "or": true, "is": true, "to": true, "by": true, "at": true,
		"on": true, "as": true, "it": true, "if": true, "no": true, "not": true,
	}

	linked := 0
	for i := range entities {
		a := &entities[i]
		for j := range entities {
			if i == j {
				continue
			}
			b := &entities[j]

			bNameLower := strings.ToLower(b.name)
			if len(bNameLower) < 4 || skip[bNameLower] {
				continue
			}
			if !strings.Contains(a.searchText, bNameLower) {
				continue
			}

			aType := typeOf[a.slug]
			bType := typeOf[b.slug]
			edgeType := edgeLookup[typePair{aType, bType}]
			if edgeType == "" {
				edgeType = "associatedWith"
			}

			propsJSON, _ := json.Marshal(map[string]any{"source": "distill-text-match"})
			_, err := w.pool.Exec(ctx,
				`INSERT INTO edges (from_slug, to_slug, type, properties)
				 VALUES ($1, $2, $3, $4)
				 ON CONFLICT DO NOTHING`,
				a.slug, b.slug, edgeType, propsJSON,
			)
			if err == nil {
				linked++
			}
		}
	}

	slog.Info("link entities", "text_match_edges", linked)
	return linked, nil
}

// GraphSummary holds final stats about the project's graph state.
type GraphSummary struct {
	TotalEntities  int
	TotalEvidence  int
	TotalDocuments int
	EntityTypes    map[string]int      // type name → entity count
	EdgeTypes      map[string]int      // edge type → count
	SampleEntities map[string][]string // type name → up to 3 entity names
}

// Summary queries the graph for a snapshot of the project's current state.
func (w *Writer) Summary(ctx context.Context) (*GraphSummary, error) {
	s := &GraphSummary{
		EntityTypes:    map[string]int{},
		EdgeTypes:      map[string]int{},
		SampleEntities: map[string][]string{},
	}

	row := w.pool.QueryRow(ctx,
		`SELECT count(*) FROM nodes WHERE type = 'Entity' AND project_id = $1`, w.projectID)
	row.Scan(&s.TotalEntities)

	row = w.pool.QueryRow(ctx,
		`SELECT count(*) FROM nodes WHERE type = 'Evidence' AND project_id = $1`, w.projectID)
	row.Scan(&s.TotalEvidence)

	row = w.pool.QueryRow(ctx,
		`SELECT count(*) FROM nodes WHERE type = 'Document' AND project_id = $1`, w.projectID)
	row.Scan(&s.TotalDocuments)

	// Entities per type
	typeRows, err := w.pool.Query(ctx, `
		SELECT coalesce(et.properties->>'name', et.slug) AS type_name, count(*)
		FROM edges e
		JOIN nodes et ON et.slug = e.to_slug AND et.type = 'EntityType'
		JOIN nodes n ON n.slug = e.from_slug AND n.type = 'Entity' AND n.project_id = $1
		WHERE e.type = 'isA'
		GROUP BY type_name ORDER BY count(*) DESC`,
		w.projectID)
	if err == nil {
		defer typeRows.Close()
		for typeRows.Next() {
			var name string
			var cnt int
			if typeRows.Scan(&name, &cnt) == nil {
				s.EntityTypes[name] = cnt
			}
		}
	}

	// Sample entities per type (up to 3)
	sampleRows, err := w.pool.Query(ctx, `
		WITH ranked AS (
			SELECT coalesce(et.properties->>'name', et.slug) AS type_name,
			       coalesce(n.properties->>'name', n.slug) AS entity_name,
			       ROW_NUMBER() OVER (PARTITION BY et.slug ORDER BY n.slug) AS rn
			FROM edges e
			JOIN nodes et ON et.slug = e.to_slug AND et.type = 'EntityType'
			JOIN nodes n ON n.slug = e.from_slug AND n.type = 'Entity' AND n.project_id = $1
			WHERE e.type = 'isA'
		)
		SELECT type_name, entity_name FROM ranked WHERE rn <= 3`,
		w.projectID)
	if err == nil {
		defer sampleRows.Close()
		for sampleRows.Next() {
			var typeName, entityName string
			if sampleRows.Scan(&typeName, &entityName) == nil {
				s.SampleEntities[typeName] = append(s.SampleEntities[typeName], entityName)
			}
		}
	}

	// Edge type counts (excluding internal edges)
	edgeRows, err := w.pool.Query(ctx, `
		SELECT e.type, count(*)
		FROM edges e
		JOIN nodes nf ON nf.slug = e.from_slug AND nf.type = 'Entity' AND nf.project_id = $1
		JOIN nodes nt ON nt.slug = e.to_slug AND nt.project_id = $1
		WHERE e.type NOT IN ('hasEvidence', 'evidenceFrom')
		GROUP BY e.type ORDER BY count(*) DESC`,
		w.projectID)
	if err == nil {
		defer edgeRows.Close()
		for edgeRows.Next() {
			var edgeType string
			var cnt int
			if edgeRows.Scan(&edgeType, &cnt) == nil {
				s.EdgeTypes[edgeType] = cnt
			}
		}
	}

	return s, nil
}

