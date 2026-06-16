package classify

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/collibra/distill/prompts"
)

const distillWorkers = 10

const DefaultUseCaseDescription = "general enterprise knowledge management"

// DistillConfig holds parameters for the distill phase.
type DistillConfig struct {
	UseCaseDescription string // the lens to distill through
	BatchSize          int    // subjects per LLM call (default 40)
	MaxEvidence        int    // evidence statements to sample per subject (default 5)
	SubCurateThreshold int    // if a type has more than this many entities, sub-curate (default 50)
	MinBucketSize      int    // don't create sub-types smaller than this (default 10)
	MaxDepth           int    // max recursion depth for sub-curation (default 3)
}

// DefaultDistillConfig returns sensible defaults.
func DefaultDistillConfig() DistillConfig {
	return DistillConfig{
		UseCaseDescription: DefaultUseCaseDescription,
		BatchSize:          40,
		MaxEvidence:        5,
		SubCurateThreshold: 50,
		MinBucketSize:      10,
		MaxDepth:           3,
	}
}

// EntitySummary is a subject grouped from extracted facts, ready for distillation.
type EntitySummary struct {
	Slug        string
	Name        string
	EntityClass string
	Evidence    []string // sampled statements
	FactCount   int      // total facts for this subject
	Degree      int      // total edge count (graph centrality signal)
	Neighbors   []string // top connected entity names (graph context)
}

// DistillDecision is the LLM's classification of a single entity.
type DistillDecision struct {
	Slug       string `json:"slug"`
	EntityType string `json:"entity_type"` // new use-case-specific type, or "irrelevant"
	Reason     string `json:"reason"`
}

// DistillResult tracks what the distill phase did.
type DistillResult struct {
	SubjectsReviewed int
	Kept             int
	Dropped          int
	FactsKept        int
	FactsDropped     int
	NewEntityTypes   map[string]int // type name → count
}

// Distiller reorganizes extracted facts through a use case lens.
type Distiller struct {
	apiURL    string
	apiKey    string
	model     string
	anthropic bool
	client    *http.Client
	cfg       DistillConfig
}

// NewDistiller creates a distiller backed by an LLM API.
func NewDistiller(apiURL, apiKey, model string, cfg DistillConfig) *Distiller {
	anthropic := strings.HasPrefix(apiKey, "sk-ant-")
	apiURL = strings.TrimRight(apiURL, "/")
	if apiURL == "" && anthropic {
		apiURL = "https://api.anthropic.com/v1/messages"
	}
	if !anthropic && strings.Contains(apiURL, "anthropic.com") {
		anthropic = true
	}
	return &Distiller{
		apiURL:    apiURL,
		apiKey:    apiKey,
		model:     model,
		anthropic: anthropic,
		client:    &http.Client{Timeout: 120 * time.Second},
		cfg:       cfg,
	}
}

// Config returns the current distill configuration.
func (d *Distiller) Config() DistillConfig { return d.cfg }

// SetConfig updates the distill configuration.
func (d *Distiller) SetConfig(cfg DistillConfig) { d.cfg = cfg }

// SummarizeSubjects groups extracted facts by subject and produces entity summaries.
func SummarizeSubjects(facts []ExtractedFact, maxEvidence int) []EntitySummary {
	type subjectInfo struct {
		name        string
		entityClass string
		statements  []string
		count       int
	}

	bySubject := map[string]*subjectInfo{}
	for _, f := range facts {
		key := strings.ToLower(strings.TrimSpace(f.Fact.Subject))
		if key == "" {
			continue
		}
		info, ok := bySubject[key]
		if !ok {
			info = &subjectInfo{
				name:        f.Fact.Subject,
				entityClass: f.Fact.SubjectType,
			}
			bySubject[key] = info
		}
		info.count++
		if len(info.statements) < maxEvidence {
			info.statements = append(info.statements, f.Fact.Statement)
		}
	}

	summaries := make([]EntitySummary, 0, len(bySubject))
	for _, info := range bySubject {
		slug := slugFromSubject(info.name)
		summaries = append(summaries, EntitySummary{
			Slug:        slug,
			Name:        info.name,
			EntityClass: info.entityClass,
			Evidence:    info.statements,
			FactCount:   info.count,
		})
	}

	// Sort by fact count descending so the LLM sees the most important entities first.
	sort.Slice(summaries, func(i, j int) bool {
		return summaries[i].FactCount > summaries[j].FactCount
	})

	return summaries
}

// slugFromSubject mirrors facts.SlugFromSubject without importing the package.
func slugFromSubject(subject string) string {
	s := strings.ToLower(subject)
	s = strings.ReplaceAll(s, " ", "-")
	s = strings.ReplaceAll(s, "_", "-")
	var out []byte
	for _, r := range s {
		if (r >= 'a' && r <= 'z') || (r >= '0' && r <= '9') || r == '-' {
			out = append(out, byte(r))
		}
	}
	s = string(out)
	// Collapse hyphens.
	for strings.Contains(s, "--") {
		s = strings.ReplaceAll(s, "--", "-")
	}
	s = strings.Trim(s, "-")
	return s
}

// DistillFacts runs the distill phase on extracted facts.
// Returns the filtered/retyped facts and a result summary.
// Facts whose subjects are classified as "irrelevant" are dropped.
// Facts whose subjects are reclassified get their SubjectType updated.
func (d *Distiller) DistillFacts(ctx context.Context, facts []ExtractedFact) ([]ExtractedFact, *DistillResult, error) {
	result := &DistillResult{NewEntityTypes: map[string]int{}}

	if d.cfg.UseCaseDescription == "" || len(facts) == 0 {
		result.FactsKept = len(facts)
		return facts, result, nil
	}

	summaries := SummarizeSubjects(facts, d.cfg.MaxEvidence)
	slog.Info("distill: summarized subjects", "subjects", len(summaries), "facts", len(facts))

	// First pass: broad classification.
	allDecisions := d.ClassifyAll(ctx, summaries)

	// Recursive sub-curation for oversized types.
	allDecisions = d.SubCurate(ctx, summaries, allDecisions, 0)

	// Build decision map.
	decisionMap := map[string]*DistillDecision{}
	for idx := range allDecisions {
		dec := &allDecisions[idx]
		decisionMap[dec.Slug] = dec
		result.SubjectsReviewed++
		if strings.EqualFold(dec.EntityType, "irrelevant") {
			result.Dropped++
		} else {
			result.Kept++
			result.NewEntityTypes[dec.EntityType]++
		}
	}

	// Apply decisions: filter and retype facts.
	out := make([]ExtractedFact, 0, len(facts))
	for _, f := range facts {
		slug := slugFromSubject(f.Fact.Subject)
		dec, ok := decisionMap[slug]
		if !ok {
			// No decision (LLM batch failed) — keep as-is.
			out = append(out, f)
			result.FactsKept++
			continue
		}
		if strings.EqualFold(dec.EntityType, "irrelevant") {
			result.FactsDropped++
			continue
		}
		// Retype: use the distill-derived entity type as the new SubjectType.
		f.Fact.SubjectType = dec.EntityType
		out = append(out, f)
		result.FactsKept++
	}

	slog.Info("distill: complete",
		"subjects_reviewed", result.SubjectsReviewed,
		"kept", result.Kept,
		"dropped", result.Dropped,
		"facts_kept", result.FactsKept,
		"facts_dropped", result.FactsDropped,
		"entity_types", len(result.NewEntityTypes),
	)

	return out, result, nil
}

var distillSystemPrompt = prompts.DistillSystemPrompt
var distillUserPrompt = prompts.DistillUserPrompt

func formatEntityBatch(entities []EntitySummary) string {
	var sb strings.Builder
	for _, e := range entities {
		fmt.Fprintf(&sb, "\n--- %s (class: %s, facts: %d, connections: %d) ---\n", e.Name, e.EntityClass, e.FactCount, e.Degree)
		fmt.Fprintf(&sb, "slug: %s\n", e.Slug)
		if len(e.Neighbors) > 0 {
			fmt.Fprintf(&sb, "connected to: %s\n", strings.Join(e.Neighbors, ", "))
		}
		if len(e.Evidence) > 0 {
			sb.WriteString("evidence:\n")
			for _, ev := range e.Evidence {
				fmt.Fprintf(&sb, "  - %s\n", ev)
			}
		}
	}
	return sb.String()
}

// callLLM sends a user prompt to the LLM and parses the decisions response.
func (d *Distiller) callLLM(ctx context.Context, userPrompt string) ([]DistillDecision, error) {
	var body map[string]any
	if d.anthropic {
		body = map[string]any{
			"model":       d.model,
			"max_tokens":  8192,
			"system":      distillSystemPrompt,
			"messages":    []map[string]string{{"role": "user", "content": userPrompt}},
			"temperature": 0,
			"tool_choice": map[string]string{"type": "tool", "name": "classify_entities"},
			"tools": []map[string]any{
				{
					"name":        "classify_entities",
					"description": "Classify entities into use-case-specific types",
					"input_schema": map[string]any{
						"type": "object",
						"properties": map[string]any{
							"decisions": map[string]any{
								"type": "array",
								"items": map[string]any{
									"type": "object",
									"properties": map[string]any{
										"slug":        map[string]any{"type": "string"},
										"entity_type": map[string]any{"type": "string", "description": "Use-case-specific type name, or 'irrelevant'"},
										"reason":      map[string]any{"type": "string"},
									},
									"required": []string{"slug", "entity_type", "reason"},
								},
							},
						},
						"required": []string{"decisions"},
					},
				},
			},
		}
	} else {
		body = map[string]any{
			"model": d.model,
			"messages": []map[string]string{
				{"role": "system", "content": distillSystemPrompt},
				{"role": "user", "content": userPrompt},
			},
			"temperature":     0.1,
			"response_format": map[string]string{"type": "json_object"},
		}
	}

	bodyBytes, err := json.Marshal(body)
	if err != nil {
		return nil, err
	}

	req, err := http.NewRequestWithContext(ctx, "POST", d.apiURL, bytes.NewReader(bodyBytes))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	if d.anthropic {
		req.Header.Set("x-api-key", d.apiKey)
		req.Header.Set("anthropic-version", "2023-06-01")
	} else if d.apiKey != "" {
		req.Header.Set("Authorization", "Bearer "+d.apiKey)
	}

	resp, err := d.client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("distill LLM error: HTTP %d: %s", resp.StatusCode, string(respBody))
	}

	var result struct {
		Decisions []DistillDecision `json:"decisions"`
	}

	if d.anthropic {
		var anthropicResp struct {
			Content []struct {
				Type  string          `json:"type"`
				Input json.RawMessage `json:"input"`
			} `json:"content"`
		}
		if err := json.Unmarshal(respBody, &anthropicResp); err != nil {
			return nil, fmt.Errorf("decode anthropic response: %w", err)
		}
		for _, block := range anthropicResp.Content {
			if block.Type == "tool_use" && block.Input != nil {
				if err := json.Unmarshal(block.Input, &result); err != nil {
					return nil, fmt.Errorf("tool_use input parse: %w", err)
				}
				break
			}
		}
	} else {
		var openaiResp struct {
			Choices []struct {
				Message struct {
					Content string `json:"content"`
				} `json:"message"`
			} `json:"choices"`
		}
		if err := json.Unmarshal(respBody, &openaiResp); err != nil {
			return nil, fmt.Errorf("decode openai response: %w", err)
		}
		if len(openaiResp.Choices) > 0 {
			if err := json.Unmarshal([]byte(openaiResp.Choices[0].Message.Content), &result); err != nil {
				return nil, fmt.Errorf("parse distill result: %w", err)
			}
		}
	}

	return result.Decisions, nil
}

// classifyBatch sends a batch of entity summaries to the LLM for classification.
func (d *Distiller) classifyBatch(ctx context.Context, entities []EntitySummary) ([]DistillDecision, error) {
	if len(entities) == 0 {
		return nil, nil
	}
	prompt := distillUserPrompt(d.cfg.UseCaseDescription) + formatEntityBatch(entities)
	return d.callLLM(ctx, prompt)
}

// ClassifyAll runs classifyBatch across all entities in concurrent batches.
func (d *Distiller) ClassifyAll(ctx context.Context, entities []EntitySummary) []DistillDecision {
	type indexedResult struct {
		idx       int
		decisions []DistillDecision
	}

	var batches [][]EntitySummary
	for i := 0; i < len(entities); i += d.cfg.BatchSize {
		end := i + d.cfg.BatchSize
		if end > len(entities) {
			end = len(entities)
		}
		batches = append(batches, entities[i:end])
	}

	results := make(chan indexedResult, len(batches))
	sem := make(chan struct{}, distillWorkers)
	var wg sync.WaitGroup

	for i, batch := range batches {
		wg.Add(1)
		go func(idx int, b []EntitySummary) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()

			slog.Info("distill: classifying batch", "offset", idx*d.cfg.BatchSize, "size", len(b), "total", len(entities))
			decs, err := d.classifyBatch(ctx, b)
			if err != nil {
				slog.Error("distill: batch failed", "offset", idx*d.cfg.BatchSize, "error", err)
				return
			}
			results <- indexedResult{idx: idx, decisions: decs}
		}(i, batch)
	}

	go func() { wg.Wait(); close(results) }()

	ordered := make([][]DistillDecision, len(batches))
	for r := range results {
		ordered[r.idx] = r.decisions
	}
	var allDecisions []DistillDecision
	for _, decs := range ordered {
		allDecisions = append(allDecisions, decs...)
	}
	return allDecisions
}

var subCurateUserPrompt = prompts.SubCurateUserPrompt

// subCurateBatch sends a batch to the LLM for sub-type classification.
func (d *Distiller) subCurateBatch(ctx context.Context, entities []EntitySummary, parentType string) ([]DistillDecision, error) {
	if len(entities) == 0 {
		return nil, nil
	}
	prompt := subCurateUserPrompt(d.cfg.UseCaseDescription, parentType) + formatEntityBatch(entities)
	return d.callLLM(ctx, prompt)
}

// SubCurate recursively refines entity type buckets that exceed the threshold.
// It takes the initial decisions, groups by type, and for any type with too many
// entities, calls the LLM again to split into sub-types.
func (d *Distiller) SubCurate(ctx context.Context, entities []EntitySummary, decisions []DistillDecision, depth int) []DistillDecision {
	if depth >= d.cfg.MaxDepth {
		slog.Info("distill: max depth reached, stopping sub-curation", "depth", depth)
		return decisions
	}

	// Group decisions by entity type.
	byType := map[string][]DistillDecision{}
	for _, dec := range decisions {
		if !strings.EqualFold(dec.EntityType, "irrelevant") {
			byType[dec.EntityType] = append(byType[dec.EntityType], dec)
		}
	}

	// Find types that need sub-curation.
	var needsSplit []string
	for typeName, decs := range byType {
		if len(decs) > d.cfg.SubCurateThreshold {
			needsSplit = append(needsSplit, typeName)
		}
	}

	if len(needsSplit) == 0 {
		return decisions
	}

	// Build slug→EntitySummary lookup.
	entityBySlug := map[string]EntitySummary{}
	for _, e := range entities {
		entityBySlug[e.Slug] = e
	}

	// Sub-curate all oversized types concurrently.
	type typeResult struct {
		decisions []DistillDecision
	}
	typeResults := make(map[string]*typeResult, len(needsSplit))
	var mu sync.Mutex
	var wg sync.WaitGroup

	for _, typeName := range needsSplit {
		decs := byType[typeName]
		slog.Info("distill: sub-curating type", "type", typeName, "count", len(decs), "depth", depth+1)

		var subset []EntitySummary
		for _, dec := range decs {
			if e, ok := entityBySlug[dec.Slug]; ok {
				subset = append(subset, e)
			}
		}

		wg.Add(1)
		go func(typeName string, subset []EntitySummary) {
			defer wg.Done()

			// Run batches concurrently within this type.
			type batchResult struct {
				idx  int
				decs []DistillDecision
			}
			var batches [][]EntitySummary
			for i := 0; i < len(subset); i += d.cfg.BatchSize {
				end := i + d.cfg.BatchSize
				if end > len(subset) {
					end = len(subset)
				}
				batches = append(batches, subset[i:end])
			}

			batchResults := make(chan batchResult, len(batches))
			sem := make(chan struct{}, distillWorkers)
			var bwg sync.WaitGroup
			for i, batch := range batches {
				bwg.Add(1)
				go func(idx int, b []EntitySummary) {
					defer bwg.Done()
					sem <- struct{}{}
					defer func() { <-sem }()
					slog.Info("distill: sub-curate batch", "type", typeName, "offset", idx*d.cfg.BatchSize, "size", len(b))
					decs, err := d.subCurateBatch(ctx, b, typeName)
					if err != nil {
						slog.Error("distill: sub-curate batch failed", "type", typeName, "error", err)
						return
					}
					batchResults <- batchResult{idx: idx, decs: decs}
				}(i, batch)
			}
			go func() { bwg.Wait(); close(batchResults) }()

			ordered := make([][]DistillDecision, len(batches))
			for r := range batchResults {
				ordered[r.idx] = r.decs
			}
			var subDecisions []DistillDecision
			for _, decs := range ordered {
				subDecisions = append(subDecisions, decs...)
			}

			// Collapse sub-types that are too small back into the parent type.
			subTypeCounts := map[string]int{}
			for _, sd := range subDecisions {
				if !strings.EqualFold(sd.EntityType, "irrelevant") {
					subTypeCounts[sd.EntityType]++
				}
			}
			for i, sd := range subDecisions {
				if !strings.EqualFold(sd.EntityType, "irrelevant") && subTypeCounts[sd.EntityType] < d.cfg.MinBucketSize {
					subDecisions[i].EntityType = typeName
				}
			}

			// Recurse on the sub-decisions.
			subDecisions = d.SubCurate(ctx, subset, subDecisions, depth+1)

			mu.Lock()
			typeResults[typeName] = &typeResult{decisions: subDecisions}
			mu.Unlock()
		}(typeName, subset)
	}
	wg.Wait()

	// Build replacement map from all type results.
	replacements := map[string]DistillDecision{}
	for _, tr := range typeResults {
		for _, sd := range tr.decisions {
			replacements[sd.Slug] = sd
		}
	}

	// Merge: replace decisions for sub-curated entities.
	final := make([]DistillDecision, 0, len(decisions))
	for _, dec := range decisions {
		if replacement, ok := replacements[dec.Slug]; ok {
			final = append(final, replacement)
		} else {
			final = append(final, dec)
		}
	}

	return final
}

// DistillDryRun runs distillation on entity summaries without modifying facts.
// Includes recursive sub-curation for oversized types.
func (d *Distiller) DistillDryRun(ctx context.Context, entities []EntitySummary) (*DistillResult, []DistillDecision, error) {
	// First pass: broad classification.
	allDecisions := d.ClassifyAll(ctx, entities)

	// Recursive sub-curation.
	allDecisions = d.SubCurate(ctx, entities, allDecisions, 0)

	// Tally results.
	result := &DistillResult{NewEntityTypes: map[string]int{}}
	for _, dec := range allDecisions {
		result.SubjectsReviewed++
		if strings.EqualFold(dec.EntityType, "irrelevant") {
			result.Dropped++
		} else {
			result.Kept++
			result.NewEntityTypes[dec.EntityType]++
		}
	}

	return result, allDecisions, nil
}
