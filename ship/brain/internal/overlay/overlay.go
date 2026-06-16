package overlay

import (
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net/http"
	"strings"
	"sync"

	"github.com/go-chi/chi/v5"
	"github.com/google/uuid"

	"github.com/collibra/distill/classify"
	"github.com/collibra/distill/extract"
	"github.com/collibra/distill/schema"
	"github.com/collibra/finch/internal/api"
)

const (
	overlayNoteType   = api.ConceptNoteType
	overlayAuthorType = api.DistillAuthor
	overlayAuthorID   = "finch-distill:1.0.0"
	extractedFromRel  = api.RelExtractedFrom
)

type Note struct {
	ID   uuid.UUID
	Body string
}

type NoteInput struct {
	ProjectID   uuid.UUID
	Type        string
	Title       string
	Body        string
	Aliases     []string
	Frontmatter map[string]any
	AuthorType  string
	AuthorID    *string
}

type Edge struct {
	ID uuid.UUID
}

type ExistingNote struct {
	ID         uuid.UUID
	Title      string
	Body       string
	Aliases    []string
	EntityType string
}

type NoteStore interface {
	Get(ctx context.Context, tenantID, noteID uuid.UUID) (Note, error)
	Create(ctx context.Context, tenantID uuid.UUID, in NoteInput) (Note, error)
	Update(ctx context.Context, tenantID, noteID uuid.UUID, in NoteInput) (Note, error)
	Delete(ctx context.Context, tenantID, noteID uuid.UUID) error
	Link(ctx context.Context, tenantID, fromID, toID uuid.UUID, relType string) (Edge, error)
	LinkBatch(ctx context.Context, projectID uuid.UUID, fromIDs, toIDs []uuid.UUID, relType string) (int, error)
	ListConceptNotes(ctx context.Context, tenantID, projectID uuid.UUID) ([]ExistingNote, error)
}

type EntityExtractor interface {
	Extract(ctx context.Context, text string, existingConcepts []string) (*extract.ExtractionResult, error)
}

type ProjectGetter interface {
	Get(ctx context.Context, tenantID, id uuid.UUID) (api.Project, error)
}

// EmbedClient calls the embedding sidecar to produce vector embeddings.
type EmbedClient interface {
	EmbedBatch(ctx context.Context, texts []string) ([][]float32, error)
	Healthy(ctx context.Context) bool
}

// EmbeddingStore persists vector embeddings and runs hybrid similarity search.
type EmbeddingStore interface {
	UpdateEmbeddingsBatch(ctx context.Context, noteIDs []uuid.UUID, embeddings [][]float32) error
	FindSimilarByNoteID(ctx context.Context, tenantID, projectID, noteID uuid.UUID, threshold float64, limit int) ([]SimilarNote, error)
}

// SimilarNote is a concept note found via hybrid vector+keyword search.
type SimilarNote struct {
	ID         uuid.UUID
	Title      string
	Similarity float64
}

const defaultSimThreshold = 0.4

type Runner struct {
	store     NoteStore
	projects  ProjectGetter
	extractor EntityExtractor
	apiKey    string
	logger    *slog.Logger

	embedder   EmbedClient
	embedStore EmbeddingStore

	mu       sync.Mutex
	projLock map[uuid.UUID]*sync.Mutex
}

func NewRunner(store NoteStore, projects ProjectGetter, apiKey string, logger *slog.Logger) *Runner {
	ext := extract.NewExtractor(apiKey, "claude-haiku-4-5")
	ext.SetOntology(schema.DefaultOntology)
	return &Runner{
		store:     store,
		projects:  projects,
		extractor: ext,
		apiKey:    apiKey,
		logger:    logger.With("component", "overlay"),
		projLock:  make(map[uuid.UUID]*sync.Mutex),
	}
}

// SetEmbedder configures the embedding sidecar client and storage.
func (r *Runner) SetEmbedder(client EmbedClient, store EmbeddingStore) {
	r.embedder = client
	r.embedStore = store
}

func (r *Runner) extractorForConfig(cfg extractConfig) EntityExtractor {
	if cfg.useCase == "" && cfg.ontology == nil {
		return r.extractor
	}
	if r.apiKey == "" {
		return r.extractor
	}
	ext := extract.NewExtractor(r.apiKey, "claude-haiku-4-5")
	if cfg.ontology != nil {
		ext.SetOntology(cfg.ontology)
	} else {
		ext.SetOntology(schema.DefaultOntology)
	}
	if cfg.useCase != "" {
		ext.SetIntent(cfg.useCase)
	}
	return ext
}

func NewRunnerWithExtractor(store NoteStore, ext EntityExtractor, logger *slog.Logger) *Runner {
	return &Runner{
		store:     store,
		extractor: ext,
		logger:    logger.With("component", "overlay"),
		projLock:  make(map[uuid.UUID]*sync.Mutex),
	}
}

func (r *Runner) projectLock(projectID uuid.UUID) *sync.Mutex {
	r.mu.Lock()
	defer r.mu.Unlock()
	m, ok := r.projLock[projectID]
	if !ok {
		m = &sync.Mutex{}
		r.projLock[projectID] = m
	}
	return m
}

type extractConfig struct {
	useCase      string
	ontology     *schema.Ontology
	ontologyName string
}

type ExtractOption func(*extractConfig)

func WithUseCase(uc string) ExtractOption {
	return func(c *extractConfig) { c.useCase = uc }
}

func WithOntology(o *schema.Ontology) ExtractOption {
	return func(c *extractConfig) { c.ontology = o }
}

func WithOntologyName(name string) ExtractOption {
	return func(c *extractConfig) { c.ontologyName = name }
}

type Result struct {
	SourceNoteID uuid.UUID   `json:"source_note_id"`
	NotesCreated int         `json:"notes_created"`
	NoteIDs      []uuid.UUID `json:"note_ids"`
}

func normalizeDomain(raw string) string {
	s := strings.TrimSpace(raw)
	s = strings.ToLower(s)
	s = strings.ReplaceAll(s, " ", "-")
	return s
}

// verbatimNameTypes are entity types whose names must be verbatim database
// identifiers (snake_case), not human-friendly Title Case labels.
var verbatimNameTypes = map[string]bool{
	"Column": true, "Table": true, "EnumValue": true, "DataSource": true,
}

// normalizeConceptName converts Title Case names back to snake_case for
// entity types that require verbatim database identifiers per the ontology.
func normalizeConceptName(name, entityType string) string {
	if !verbatimNameTypes[entityType] {
		return name
	}
	if strings.Contains(name, "_") || strings.Contains(name, ".") {
		return name
	}
	var b strings.Builder
	for i, r := range name {
		if r >= 'A' && r <= 'Z' {
			if i > 0 && b.Len() > 0 {
				prev := []rune(name)[i-1]
				if prev != ' ' && prev != '_' && prev != '.' {
					b.WriteRune('_')
				}
			}
			b.WriteRune(r - 'A' + 'a')
		} else if r == ' ' {
			b.WriteRune('_')
		} else {
			b.WriteRune(r)
		}
	}
	return b.String()
}

func mergeAliases(existing, incoming []string) []string {
	seen := make(map[string]bool, len(existing))
	for _, a := range existing {
		seen[strings.ToLower(a)] = true
	}
	merged := append([]string{}, existing...)
	for _, a := range incoming {
		if !seen[strings.ToLower(a)] {
			merged = append(merged, a)
			seen[strings.ToLower(a)] = true
		}
	}
	return merged
}

// findMatchingNote returns the best fuzzy match among existing concept notes.
// Uses classify.SubjectsSimilar (Jaro-Winkler + token heuristics) with the
// entity type to tune thresholds (Person: 0.88, Organization: 0.90, etc.).
func findMatchingNote(name, entityType string, existing []ExistingNote) (ExistingNote, bool) {
	norm := classify.NormalizeForMatching(name)
	for _, en := range existing {
		enNorm := classify.NormalizeForMatching(en.Title)
		if classify.SubjectsSimilar(norm, enNorm, entityType) {
			return en, true
		}
	}
	return ExistingNote{}, false
}

func (r *Runner) ExtractOverlays(ctx context.Context, tenantID, projectID, noteID uuid.UUID, opts ...ExtractOption) (*Result, error) {
	var cfg extractConfig
	for _, o := range opts {
		o(&cfg)
	}

	pl := r.projectLock(projectID)
	pl.Lock()
	defer pl.Unlock()

	note, err := r.store.Get(ctx, tenantID, noteID)
	if err != nil {
		return nil, err
	}

	r.logger.Info("extracting overlays",
		"note_id", noteID,
		"project_id", projectID,
		"body_len", len(note.Body),
		"use_case", cfg.useCase,
	)

	existing, err := r.store.ListConceptNotes(ctx, tenantID, projectID)
	if err != nil {
		r.logger.Warn("failed to list existing concept notes, proceeding without dedup", "error", err)
		existing = nil
	}
	r.logger.Info("dedup: loaded existing concepts",
		"project_id", projectID,
		"existing_count", len(existing),
	)

	ext := r.extractorForConfig(cfg)
	extraction, err := ext.Extract(ctx, note.Body, nil)
	if err != nil {
		return nil, err
	}

	r.logger.Info("extraction complete",
		"note_id", noteID,
		"concepts", len(extraction.Concepts),
		"edges", len(extraction.Edges),
	)

	authorID := overlayAuthorID
	var noteIDs []uuid.UUID
	nameToID := map[string]uuid.UUID{}
	merged := 0

	for i := range extraction.Concepts {
		concept := &extraction.Concepts[i]
		concept.Name = normalizeConceptName(concept.Name, concept.EntityType)

		fm := map[string]any{
			"sourceNote": noteID.String(),
			"overlay":    cfg.ontologyName,
		}
		if concept.EntityType != "" {
			fm["entityType"] = concept.EntityType
		}
		if concept.Domain != "" {
			fm["domain"] = normalizeDomain(concept.Domain)
		}
		for k, v := range concept.Properties {
			fm[k] = v
		}

		newAliases := []string(concept.Aliases)

		if ex, ok := findMatchingNote(concept.Name, concept.EntityType, existing); ok {
			mergedAliases := mergeAliases(ex.Aliases, newAliases)
			body := concept.Definition
			if len(body) < len(ex.Body) {
				body = ex.Body
			}

			updated, err := r.store.Update(ctx, tenantID, ex.ID, NoteInput{
				ProjectID:   projectID,
				Type:        overlayNoteType,
				Title:       concept.Name,
				Body:        body,
				Aliases:     mergedAliases,
				Frontmatter: fm,
				AuthorType:  overlayAuthorType,
				AuthorID:    &authorID,
			})
			if err != nil {
				r.logger.Warn("failed to update existing concept note",
					"concept", concept.Name,
					"existing_id", ex.ID,
					"error", err,
				)
				continue
			}

			if _, err := r.store.Link(ctx, tenantID, updated.ID, noteID, extractedFromRel); err != nil {
				r.logger.Warn("failed to link updated concept to source",
					"concept_note_id", updated.ID,
					"source_note_id", noteID,
					"error", err,
				)
			}

			nameToID[strings.ToLower(concept.Name)] = updated.ID
			noteIDs = append(noteIDs, updated.ID)
			for i := range existing {
				if existing[i].ID == ex.ID {
					existing[i].Title = concept.Name
					existing[i].Body = body
					existing[i].Aliases = mergedAliases
					break
				}
			}
			merged++
			continue
		}

		created, err := r.store.Create(ctx, tenantID, NoteInput{
			ProjectID:   projectID,
			Type:        overlayNoteType,
			Title:       concept.Name,
			Body:        concept.Definition,
			Aliases:     newAliases,
			Frontmatter: fm,
			AuthorType:  overlayAuthorType,
			AuthorID:    &authorID,
		})
		if err != nil {
			r.logger.Warn("failed to create overlay note",
				"concept", concept.Name,
				"error", err,
			)
			continue
		}

		if _, err := r.store.Link(ctx, tenantID, created.ID, noteID, extractedFromRel); err != nil {
			r.logger.Warn("failed to link overlay note to source",
				"concept_note_id", created.ID,
				"source_note_id", noteID,
				"error", err,
			)
		}

		nameToID[strings.ToLower(concept.Name)] = created.ID
		noteIDs = append(noteIDs, created.ID)
		existing = append(existing, ExistingNote{
			ID:         created.ID,
			Title:      concept.Name,
			Body:       concept.Definition,
			Aliases:    newAliases,
			EntityType: concept.EntityType,
		})
	}

	edgesCreated := 0
	edgesSkipped := 0
	for _, edge := range extraction.Edges {
		fromID, fromOK := resolveEdgeEndpoint(edge.From, nameToID, existing)
		toID, toOK := resolveEdgeEndpoint(edge.To, nameToID, existing)
		if !fromOK || !toOK {
			r.logger.Debug("edge skipped: endpoint not found",
				"from", edge.From, "from_ok", fromOK,
				"to", edge.To, "to_ok", toOK,
			)
			edgesSkipped++
			continue
		}
		relType := api.OntologyPrefix + edge.Type
		if _, err := r.store.Link(ctx, tenantID, fromID, toID, relType); err != nil {
			r.logger.Warn("failed to create edge",
				"from", edge.From, "to", edge.To, "type", edge.Type, "error", err,
			)
			continue
		}
		edgesCreated++
	}

	embEdges := r.embedAndDiscover(ctx, tenantID, projectID, noteIDs, nameToID, existing)
	edgesCreated += embEdges

	r.logger.Info("overlays created",
		"note_id", noteID,
		"notes_created", len(noteIDs),
		"merged", merged,
		"edges_created", edgesCreated,
		"edges_skipped", edgesSkipped,
	)

	return &Result{
		SourceNoteID: noteID,
		NotesCreated: len(noteIDs),
		NoteIDs:      noteIDs,
	}, nil
}

// resolveEdgeEndpoint looks up a concept by name for edge creation.
// First checks nameToID (current extraction), then falls back to
// existing concepts by title and aliases.
func resolveEdgeEndpoint(name string, nameToID map[string]uuid.UUID, existing []ExistingNote) (uuid.UUID, bool) {
	norm := strings.ToLower(strings.TrimSpace(name))
	if id, ok := nameToID[norm]; ok {
		return id, true
	}
	for _, en := range existing {
		if strings.ToLower(en.Title) == norm {
			return en.ID, true
		}
		for _, alias := range en.Aliases {
			if strings.ToLower(alias) == norm {
				return en.ID, true
			}
		}
	}
	return uuid.Nil, false
}

// embedAndDiscover embeds newly created/updated concept notes and discovers
// relations via vector similarity. Returns the number of edges created.
// No-op when the embedding sidecar is not configured.
func (r *Runner) embedAndDiscover(ctx context.Context, tenantID, projectID uuid.UUID, conceptIDs []uuid.UUID, nameToID map[string]uuid.UUID, existing []ExistingNote) int {
	if r.embedder == nil || r.embedStore == nil || len(conceptIDs) == 0 {
		return 0
	}

	// Build texts for embedding: "Title: Definition"
	type conceptInfo struct {
		id    uuid.UUID
		title string
		text  string
	}
	var concepts []conceptInfo
	for _, en := range existing {
		if !containsUUID(conceptIDs, en.ID) {
			continue
		}
		text := en.Title
		if en.Body != "" {
			text += ": " + en.Body
		}
		concepts = append(concepts, conceptInfo{id: en.ID, title: en.Title, text: text})
	}

	if len(concepts) == 0 {
		return 0
	}

	// Phase 1: embed and store in Postgres.
	const batchSize = 64
	for i := 0; i < len(concepts); i += batchSize {
		end := i + batchSize
		if end > len(concepts) {
			end = len(concepts)
		}
		batch := concepts[i:end]
		texts := make([]string, len(batch))
		ids := make([]uuid.UUID, len(batch))
		for j, c := range batch {
			texts[j] = c.text
			ids[j] = c.id
		}

		vectors, err := r.embedder.EmbedBatch(ctx, texts)
		if err != nil {
			r.logger.Warn("embed batch failed", "offset", i, "error", err)
			return 0
		}
		if err := r.embedStore.UpdateEmbeddingsBatch(ctx, ids, vectors); err != nil {
			r.logger.Warn("store embeddings failed", "error", err)
			return 0
		}
	}

	r.logger.Info("concepts embedded", "count", len(concepts))

	// Phase 2: hybrid ANN+BM25 discovery — runs entirely in Postgres.
	// Collect all candidate edges, then batch-insert in one round-trip.
	var fromIDs, toIDs []uuid.UUID
	for _, c := range concepts {
		similar, err := r.embedStore.FindSimilarByNoteID(ctx, tenantID, projectID, c.id, defaultSimThreshold, 10)
		if err != nil {
			r.logger.Warn("find similar failed", "note_id", c.id, "error", err)
			continue
		}
		for _, s := range similar {
			fromIDs = append(fromIDs, c.id)
			toIDs = append(toIDs, s.ID)
		}
	}

	edgesCreated := 0
	if len(fromIDs) > 0 {
		n, err := r.store.LinkBatch(ctx, projectID, fromIDs, toIDs, api.RelRelatedTo)
		if err != nil {
			r.logger.Warn("batch link failed", "count", len(fromIDs), "error", err)
		} else {
			edgesCreated = n
		}
	}

	r.logger.Info("embedding discovery complete",
		"concepts_embedded", len(concepts),
		"edges_discovered", edgesCreated,
	)
	return edgesCreated
}

// Handler returns an HTTP handler for POST /v1/projects/{pid}/notes/{nid}/distill.
// Must be mounted behind RequireSharedSecret + RequireTenant middleware.
func (r *Runner) Handler() http.HandlerFunc {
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
		noteID, err := uuid.Parse(chi.URLParam(req, "nid"))
		if err != nil || noteID == uuid.Nil {
			api.RespondError(w, http.StatusBadRequest, "invalid note id", "invalid_request")
			return
		}

		var opts []ExtractOption
		if r.projects != nil {
			if proj, err := r.projects.Get(req.Context(), tenantID, projectID); err == nil && proj.UseCase != "" {
				opts = append(opts, WithUseCase(proj.UseCase))
			}
		}
		ontName := req.URL.Query().Get("ontology")
		if ontName == "" {
			ontName = "default"
		}
		if ontName != "default" {
			ont, err := schema.LoadBuiltinOntology(ontName)
			if err != nil {
				api.RespondError(w, http.StatusBadRequest, "unknown ontology: "+ontName, "invalid_request")
				return
			}
			opts = append(opts, WithOntology(ont))
		}
		opts = append(opts, WithOntologyName(ontName))

		result, err := r.ExtractOverlays(req.Context(), tenantID, projectID, noteID, opts...)
		if err != nil {
			if errors.Is(err, ErrNoteNotFound) {
				api.RespondError(w, http.StatusNotFound, "note not found", "not_found")
				return
			}
			r.logger.Error("distill extraction failed", "error", err)
			api.RespondError(w, http.StatusInternalServerError, "distill extraction failed", "internal")
			return
		}

		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_ = json.NewEncoder(w).Encode(result)
	}
}

var ErrNoteNotFound = errors.New("note not found")

const maxConcurrentExtractions = 10

type BatchResult struct {
	SourceNoteIDs []uuid.UUID  `json:"source_note_ids"`
	NotesCreated  int          `json:"notes_created"`
	NoteIDs       []uuid.UUID  `json:"note_ids"`
	Errors        []BatchError `json:"errors,omitempty"`
}

type BatchError struct {
	NoteID  uuid.UUID `json:"note_id"`
	Message string    `json:"message"`
}

type noteExtraction struct {
	noteID uuid.UUID
	result *extract.ExtractionResult
	err    error
}

func (r *Runner) ExtractOverlaysBatch(ctx context.Context, tenantID, projectID uuid.UUID, noteIDs []uuid.UUID, opts ...ExtractOption) (*BatchResult, error) {
	var cfg extractConfig
	for _, o := range opts {
		o(&cfg)
	}

	if len(noteIDs) == 0 {
		return &BatchResult{}, nil
	}

	r.logger.Info("batch distill starting",
		"project_id", projectID,
		"note_count", len(noteIDs),
	)

	ext := r.extractorForConfig(cfg)

	sem := make(chan struct{}, maxConcurrentExtractions)
	resultsCh := make(chan noteExtraction, len(noteIDs))

	for _, nid := range noteIDs {
		go func(id uuid.UUID) {
			sem <- struct{}{}
			defer func() { <-sem }()

			note, err := r.store.Get(ctx, tenantID, id)
			if err != nil {
				resultsCh <- noteExtraction{noteID: id, err: err}
				return
			}

			extraction, err := ext.Extract(ctx, note.Body, nil)
			resultsCh <- noteExtraction{noteID: id, result: extraction, err: err}
		}(nid)
	}

	extractions := make([]noteExtraction, 0, len(noteIDs))
	for range noteIDs {
		extractions = append(extractions, <-resultsCh)
	}

	r.logger.Info("batch LLM extraction complete",
		"project_id", projectID,
		"extracted", len(extractions),
	)

	pl := r.projectLock(projectID)
	pl.Lock()
	defer pl.Unlock()

	existing, err := r.store.ListConceptNotes(ctx, tenantID, projectID)
	if err != nil {
		r.logger.Warn("failed to list existing concept notes, proceeding without dedup", "error", err)
		existing = nil
	}

	authorID := overlayAuthorID
	var allNoteIDs []uuid.UUID
	var batchErrors []BatchError
	nameToID := map[string]uuid.UUID{}
	merged := 0

	for _, ne := range extractions {
		if ne.err != nil {
			batchErrors = append(batchErrors, BatchError{NoteID: ne.noteID, Message: ne.err.Error()})
			continue
		}

		for ci := range ne.result.Concepts {
			concept := &ne.result.Concepts[ci]
			concept.Name = normalizeConceptName(concept.Name, concept.EntityType)

			fm := map[string]any{
				"sourceNote": ne.noteID.String(),
				"overlay":    cfg.ontologyName,
			}
			if concept.EntityType != "" {
				fm["entityType"] = concept.EntityType
			}
			if concept.Domain != "" {
				fm["domain"] = normalizeDomain(concept.Domain)
			}
			for k, v := range concept.Properties {
				fm[k] = v
			}

			newAliases := []string(concept.Aliases)

			if ex, ok := findMatchingNote(concept.Name, concept.EntityType, existing); ok {
				mergedAliases := mergeAliases(ex.Aliases, newAliases)
				body := concept.Definition
				if len(body) < len(ex.Body) {
					body = ex.Body
				}

				updated, err := r.store.Update(ctx, tenantID, ex.ID, NoteInput{
					ProjectID:   projectID,
					Type:        overlayNoteType,
					Title:       concept.Name,
					Body:        body,
					Aliases:     mergedAliases,
					Frontmatter: fm,
					AuthorType:  overlayAuthorType,
					AuthorID:    &authorID,
				})
				if err != nil {
					r.logger.Warn("batch: failed to update existing concept note",
						"concept", concept.Name, "existing_id", ex.ID, "error", err)
					continue
				}

				if _, err := r.store.Link(ctx, tenantID, updated.ID, ne.noteID, extractedFromRel); err != nil {
					r.logger.Warn("batch: failed to link updated concept to source",
						"concept_note_id", updated.ID, "source_note_id", ne.noteID, "error", err)
				}

				nameToID[strings.ToLower(concept.Name)] = updated.ID
				if !containsUUID(allNoteIDs, updated.ID) {
					allNoteIDs = append(allNoteIDs, updated.ID)
				}
				merged++
				continue
			}

			created, err := r.store.Create(ctx, tenantID, NoteInput{
				ProjectID:   projectID,
				Type:        overlayNoteType,
				Title:       concept.Name,
				Body:        concept.Definition,
				Aliases:     newAliases,
				Frontmatter: fm,
				AuthorType:  overlayAuthorType,
				AuthorID:    &authorID,
			})
			if err != nil {
				r.logger.Warn("batch: failed to create overlay note",
					"concept", concept.Name, "error", err)
				continue
			}

			if _, err := r.store.Link(ctx, tenantID, created.ID, ne.noteID, extractedFromRel); err != nil {
				r.logger.Warn("batch: failed to link overlay note to source",
					"concept_note_id", created.ID, "source_note_id", ne.noteID, "error", err)
			}

			nameToID[strings.ToLower(concept.Name)] = created.ID
			allNoteIDs = append(allNoteIDs, created.ID)
			existing = append(existing, ExistingNote{
				ID:         created.ID,
				Title:      concept.Name,
				Body:       concept.Definition,
				Aliases:    newAliases,
				EntityType: concept.EntityType,
			})
		}

		edgesCreated := 0
		edgesSkipped := 0
		for _, edge := range ne.result.Edges {
			fromID, fromOK := resolveEdgeEndpoint(edge.From, nameToID, existing)
			toID, toOK := resolveEdgeEndpoint(edge.To, nameToID, existing)
			if !fromOK || !toOK {
				r.logger.Debug("batch: edge skipped: endpoint not found",
					"from", edge.From, "from_ok", fromOK,
					"to", edge.To, "to_ok", toOK,
				)
				edgesSkipped++
				continue
			}
			relType := api.OntologyPrefix + edge.Type
			if _, err := r.store.Link(ctx, tenantID, fromID, toID, relType); err != nil {
				r.logger.Warn("batch: failed to create edge",
					"from", edge.From, "to", edge.To, "type", edge.Type, "error", err)
				continue
			}
			edgesCreated++
		}
	}

	embEdges := r.embedAndDiscover(ctx, tenantID, projectID, allNoteIDs, nameToID, existing)

	r.logger.Info("batch distill complete",
		"project_id", projectID,
		"notes_created", len(allNoteIDs),
		"merged", merged,
		"embed_edges", embEdges,
		"errors", len(batchErrors),
	)

	sourceIDs := make([]uuid.UUID, 0, len(noteIDs))
	for _, ne := range extractions {
		if ne.err == nil {
			sourceIDs = append(sourceIDs, ne.noteID)
		}
	}

	return &BatchResult{
		SourceNoteIDs: sourceIDs,
		NotesCreated:  len(allNoteIDs),
		NoteIDs:       allNoteIDs,
		Errors:        batchErrors,
	}, nil
}

func containsUUID(s []uuid.UUID, id uuid.UUID) bool {
	for _, v := range s {
		if v == id {
			return true
		}
	}
	return false
}

// BatchHandler returns an HTTP handler for POST /v1/projects/{pid}/distill-batch.
func (r *Runner) BatchHandler() http.HandlerFunc {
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

		const maxBatchBodyBytes = 1 << 20 // 1 MB
		const maxBatchNoteIDs = 500
		req.Body = http.MaxBytesReader(w, req.Body, maxBatchBodyBytes)

		var body struct {
			NoteIDs []uuid.UUID `json:"note_ids"`
		}
		if err := json.NewDecoder(req.Body).Decode(&body); err != nil {
			api.RespondError(w, http.StatusBadRequest, "invalid request body", "invalid_request")
			return
		}
		if len(body.NoteIDs) == 0 {
			api.RespondError(w, http.StatusBadRequest, "note_ids required", "invalid_request")
			return
		}
		if len(body.NoteIDs) > maxBatchNoteIDs {
			api.RespondError(w, http.StatusBadRequest, "too many note_ids (max 500)", "invalid_request")
			return
		}

		var opts []ExtractOption
		if r.projects != nil {
			if proj, err := r.projects.Get(req.Context(), tenantID, projectID); err == nil && proj.UseCase != "" {
				opts = append(opts, WithUseCase(proj.UseCase))
			}
		}
		ontName := req.URL.Query().Get("ontology")
		if ontName == "" {
			ontName = "default"
		}
		if ontName != "default" {
			ont, err := schema.LoadBuiltinOntology(ontName)
			if err != nil {
				api.RespondError(w, http.StatusBadRequest, "unknown ontology: "+ontName, "invalid_request")
				return
			}
			opts = append(opts, WithOntology(ont))
		}
		opts = append(opts, WithOntologyName(ontName))

		result, err := r.ExtractOverlaysBatch(req.Context(), tenantID, projectID, body.NoteIDs, opts...)
		if err != nil {
			r.logger.Error("batch distill failed", "error", err)
			api.RespondError(w, http.StatusInternalServerError, "batch distill failed", "internal")
			return
		}

		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusOK)
		_ = json.NewEncoder(w).Encode(result)
	}
}
