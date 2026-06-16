package assemble

import (
	"context"
	"fmt"
	"strings"

	"github.com/collibra/distill/brainclient"
)

// ContextBundle is a compact, assembled context unit for one search hit.
type ContextBundle struct {
	ConceptID  string   `json:"concept_id"`
	Name       string   `json:"name"`
	Type       string   `json:"type"`
	Domain     string   `json:"domain,omitempty"`
	Definition string   `json:"definition,omitempty"`
	SQLHint    string   `json:"sql_hint,omitempty"`
	Documents  []string `json:"documents,omitempty"`
	Score      float64  `json:"score"`
}

// DefaultHintFields is the fallback set of hint field names when no ontology is available.
var DefaultHintFields = []string{"formula", "columns", "tables", "filters", "thresholds"}

// Assembler builds compact context bundles from Brain search results.
type Assembler struct {
	client     *brainclient.Client
	hintFields []string
}

func NewAssembler(client *brainclient.Client, hintFields []string) *Assembler {
	if len(hintFields) == 0 {
		hintFields = DefaultHintFields
	}
	return &Assembler{client: client, hintFields: hintFields}
}

// SearchAndAssemble runs a search, then assembles context bundles for each hit.
func (a *Assembler) SearchAndAssemble(ctx context.Context, projectID, query string, limit int) ([]ContextBundle, error) {
	if limit <= 0 {
		limit = 10
	}

	results, err := a.client.Search(ctx, projectID, query, "", limit*3)
	if err != nil {
		return nil, fmt.Errorf("search: %w", err)
	}

	seen := make(map[string]bool)
	var bundles []ContextBundle

	for _, hit := range results {
		if seen[hit.NoteID] {
			continue
		}
		seen[hit.NoteID] = true

		note, err := a.client.GetNote(ctx, hit.NoteID)
		if err != nil || note == nil {
			continue
		}

		bundle := ContextBundle{
			ConceptID: note.ID,
			Name:      note.Title,
			Type:      note.Type,
			Score:     hit.Score,
		}

		if d, ok := note.Frontmatter["domain"].(string); ok {
			bundle.Domain = d
		}

		switch note.Type {
		case "ce:ConceptNote":
			bundle.SQLHint = a.buildHint(note)
			docs := a.linkedDocBodies(ctx, note.ID, seen)
			if len(docs) == 0 && bundle.SQLHint == "" {
				continue
			}
			bundle.Documents = docs
		default:
			bundle.Definition = note.Body
		}

		bundles = append(bundles, bundle)
		if len(bundles) >= limit {
			break
		}
	}

	return bundles, nil
}

// buildHint extracts actionable metadata from a concept note's frontmatter
// using the configured hint fields, producing a compact hint string.
func (a *Assembler) buildHint(note *brainclient.Note) string {
	var parts []string
	for _, field := range a.hintFields {
		if s, ok := note.Frontmatter[field].(string); ok && s != "" {
			label := strings.ToUpper(field[:1]) + field[1:]
			parts = append(parts, label+": "+s)
		} else if vals := fmStringSlice(note.Frontmatter, field); len(vals) > 0 {
			label := strings.ToUpper(field[:1]) + field[1:]
			parts = append(parts, label+": "+strings.Join(vals, "; "))
		}
	}
	return strings.Join(parts, " | ")
}

func fmStringSlice(fm map[string]any, key string) []string {
	raw, ok := fm[key]
	if !ok {
		return nil
	}
	switch v := raw.(type) {
	case []any:
		var out []string
		for _, item := range v {
			if s, ok := item.(string); ok {
				out = append(out, s)
			}
		}
		return out
	case []string:
		return v
	}
	return nil
}

// linkedDocBodies follows edges from a concept note to collect the body
// text of linked ce:Note documents (the original source docs).
func (a *Assembler) linkedDocBodies(ctx context.Context, noteID string, seen map[string]bool) []string {
	edges, err := a.client.ListReferences(ctx, noteID)
	if err != nil {
		return nil
	}

	var docs []string
	for _, edge := range edges {
		targetID := edge.ToNote
		if seen[targetID] {
			continue
		}

		target, err := a.client.GetNote(ctx, targetID)
		if err != nil || target == nil {
			continue
		}

		if target.Type == "ce:Note" {
			seen[targetID] = true
			docs = append(docs, target.Body)
		}
	}
	return docs
}

// FormatBundles renders context bundles as compact markdown for an LLM.
func FormatBundles(bundles []ContextBundle) string {
	if len(bundles) == 0 {
		return "No matching context found."
	}

	var sb strings.Builder
	for i, b := range bundles {
		if i > 0 {
			sb.WriteString("\n---\n")
		}
		fmt.Fprintf(&sb, "**%s**", b.Name)
		if b.Domain != "" {
			fmt.Fprintf(&sb, " (%s)", b.Domain)
		}
		sb.WriteString("\n")
		if b.SQLHint != "" {
			sb.WriteString(b.SQLHint)
			sb.WriteString("\n")
		}
		if b.Definition != "" {
			sb.WriteString(b.Definition)
			sb.WriteString("\n")
		}

		for _, doc := range b.Documents {
			sb.WriteString("\n")
			sb.WriteString(doc)
			sb.WriteString("\n")
		}
	}
	return sb.String()
}
