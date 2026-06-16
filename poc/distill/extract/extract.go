package extract

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"sort"
	"strings"
	"sync/atomic"
	"time"

	"github.com/collibra/distill/prompts"
	"github.com/collibra/distill/schema"
)

// FlexStrings unmarshals from either a JSON string or a JSON array of strings.
type FlexStrings []string

func (f *FlexStrings) UnmarshalJSON(data []byte) error {
	var arr []string
	if err := json.Unmarshal(data, &arr); err == nil {
		*f = arr
		return nil
	}
	var s string
	if err := json.Unmarshal(data, &s); err == nil {
		if s != "" {
			*f = []string{s}
		}
		return nil
	}
	return fmt.Errorf("FlexStrings: expected string or []string, got %s", string(data))
}

// Concept is the extraction output. Universal fields (Name, Definition, Aliases,
// Domain, Tags) are typed. All ontology-specific fields (formula, columns, tables,
// filters, thresholds, etc.) land in Properties — driven by the ontology's
// MetadataFields at extraction time.
type Concept struct {
	Name       string         `json:"name"`
	Definition string         `json:"definition"`
	EntityType string         `json:"entityType,omitempty"`
	Domain     string         `json:"domain,omitempty"`
	Aliases    FlexStrings    `json:"aliases"`
	Properties map[string]any `json:"-"`
	Tags       map[string]any `json:"tags,omitempty"`
}

// UnmarshalJSON decodes a Concept from JSON produced by the extraction LLM.
// Universal fields go into typed struct fields; everything else goes into Properties.
func (c *Concept) UnmarshalJSON(data []byte) error {
	var raw map[string]json.RawMessage
	if err := json.Unmarshal(data, &raw); err != nil {
		return err
	}

	if v, ok := raw["name"]; ok {
		json.Unmarshal(v, &c.Name)
	}
	if v, ok := raw["definition"]; ok {
		json.Unmarshal(v, &c.Definition)
	}
	if v, ok := raw["entityType"]; ok {
		json.Unmarshal(v, &c.EntityType)
	}
	if v, ok := raw["domain"]; ok {
		json.Unmarshal(v, &c.Domain)
	}
	if v, ok := raw["aliases"]; ok {
		if err := c.Aliases.UnmarshalJSON(v); err != nil {
			c.Aliases = nil
		}
	}
	if v, ok := raw["tags"]; ok {
		json.Unmarshal(v, &c.Tags)
	}

	core := map[string]bool{"name": true, "definition": true, "entityType": true, "domain": true, "aliases": true, "tags": true}
	c.Properties = map[string]any{}
	for k, v := range raw {
		if core[k] {
			continue
		}
		var val any
		json.Unmarshal(v, &val)
		if val != nil {
			c.Properties[k] = val
		}
	}
	return nil
}

// MarshalJSON encodes a Concept back to JSON, merging Properties into the output.
func (c Concept) MarshalJSON() ([]byte, error) {
	m := map[string]any{
		"name":       c.Name,
		"definition": c.Definition,
		"aliases":    []string(c.Aliases),
	}
	if c.EntityType != "" {
		m["entityType"] = c.EntityType
	}
	if c.Domain != "" {
		m["domain"] = c.Domain
	}
	if len(c.Tags) > 0 {
		m["tags"] = c.Tags
	}
	for k, v := range c.Properties {
		m[k] = v
	}
	return json.Marshal(m)
}

// PropString returns a string property value or "".
func (c *Concept) PropString(key string) string {
	if c.Properties == nil {
		return ""
	}
	s, _ := c.Properties[key].(string)
	return s
}

// PropStringSlice returns a string slice property value. Handles both
// []string and []any (as produced by JSON unmarshaling).
func (c *Concept) PropStringSlice(key string) []string {
	if c.Properties == nil {
		return nil
	}
	v := c.Properties[key]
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
	case string:
		if val != "" {
			return []string{val}
		}
	}
	return nil
}

// SortedPropertyKeys returns Properties keys in sorted order.
func (c *Concept) SortedPropertyKeys() []string {
	keys := make([]string, 0, len(c.Properties))
	for k := range c.Properties {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	return keys
}

// ExtractedEdge is a relationship between two extracted concepts, identified by name.
type ExtractedEdge struct {
	From string `json:"from"`
	To   string `json:"to"`
	Type string `json:"type"`
}

type ExtractionResult struct {
	Concepts []Concept       `json:"concepts"`
	Edges    []ExtractedEdge `json:"edges,omitempty"`
}

type provider interface {
	extract(ctx context.Context, model string, client *http.Client, systemPrompt, userMsg string, toolSchema map[string]any) (*ExtractionResult, error)
	rawComplete(ctx context.Context, model string, client *http.Client, systemPrompt, userMsg string) (string, error)
	name() string
}

// BriefTag defines a custom metadata field to extract per entity.
type BriefTag struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	Type        string `json:"type"` // "string", "string[]"
}

// Brief is a structured expansion of a use case into concrete extraction guidance.
type Brief struct {
	UseCase    string     `json:"use_case"`
	Extract    []string   `json:"extract"`
	Ignore     []string   `json:"ignore"`
	Tags       []BriefTag `json:"tags"`
	DomainSlug string     `json:"domain_slug"`
}

type Extractor struct {
	provider provider
	model    string
	intent   string
	brief    *Brief
	ontology *schema.Ontology
	client   *http.Client
}

func NewExtractor(apiKey, model string) *Extractor {
	return newExtractor(&anthropicProvider{apiKey: apiKey}, model)
}

func NewOpenAIExtractor(apiKey, model string) *Extractor {
	if model == "" {
		model = "gpt-4.1-mini"
	}
	return newExtractor(&openaiProvider{apiKey: apiKey}, model)
}

func newExtractor(p provider, model string) *Extractor {
	if model == "" {
		model = "claude-haiku-4-5-20251001"
	}
	return &Extractor{
		provider: p,
		model:    model,
		client:   &http.Client{Timeout: 300 * time.Second},
	}
}

func (e *Extractor) SetIntent(intent string)         { e.intent = intent }
func (e *Extractor) SetBrief(b *Brief)               { e.brief = b }
func (e *Extractor) SetOntology(o *schema.Ontology)   { e.ontology = o }

func (e *Extractor) getOntology() *schema.Ontology {
	if e.ontology != nil {
		return e.ontology
	}
	return schema.DefaultOntology
}

// Pool round-robins extraction across multiple Extractors.
type Pool struct {
	extractors []*Extractor
	next       atomic.Uint64
}

func NewPool(extractors []*Extractor) *Pool {
	return &Pool{extractors: extractors}
}

func (p *Pool) Pick() *Extractor {
	i := p.next.Add(1) - 1
	return p.extractors[i%uint64(len(p.extractors))]
}

func (p *Pool) Len() int { return len(p.extractors) }

func (p *Pool) SetIntent(intent string) {
	for _, e := range p.extractors {
		e.SetIntent(intent)
	}
}

func (p *Pool) SetBrief(b *Brief) {
	for _, e := range p.extractors {
		e.SetBrief(b)
	}
}

func (p *Pool) SetOntology(o *schema.Ontology) {
	for _, e := range p.extractors {
		e.SetOntology(o)
	}
}

// GenerateBrief makes one LLM call to expand a use case into concrete extraction guidance.
func (p *Pool) GenerateBrief(ctx context.Context, useCase string) (*Brief, error) {
	ex := p.Pick()
	return ex.generateBrief(ctx, useCase)
}

func (e *Extractor) buildSystemPrompt() string {
	ont := e.getOntology()
	entityTypes := ont.EntityTypeNames()

	var bp *prompts.BriefParams
	if e.brief != nil && len(e.brief.Extract) > 0 {
		bp = &prompts.BriefParams{
			UseCase: e.brief.UseCase,
			Extract: e.brief.Extract,
			Ignore:  e.brief.Ignore,
			Tags:    briefTagsToPromptTags(e.brief.Tags),
		}
	}
	return prompts.ExtractionSystemPrompt(bp, e.intent, entityTypes)
}

func (e *Extractor) buildUserPrompt() string {
	ont := e.getOntology()

	var bp *prompts.BriefParams
	if e.brief != nil && len(e.brief.Extract) > 0 {
		bp = &prompts.BriefParams{
			UseCase:    e.brief.UseCase,
			Extract:    e.brief.Extract,
			Ignore:     e.brief.Ignore,
			Tags:       briefTagsToPromptTags(e.brief.Tags),
			DomainSlug: e.brief.DomainSlug,
		}
	}
	return prompts.ExtractionUserPrompt(ont, bp)
}

// briefTagsToPromptTags converts extract.BriefTag to prompts.BriefTag.
func briefTagsToPromptTags(tags []BriefTag) []prompts.BriefTag {
	if len(tags) == 0 {
		return nil
	}
	out := make([]prompts.BriefTag, len(tags))
	for i, t := range tags {
		out[i] = prompts.BriefTag{Name: t.Name, Description: t.Description, Type: t.Type}
	}
	return out
}

func (e *Extractor) buildToolSchema() map[string]any {
	ont := e.getOntology()
	props := map[string]any{
		"concepts": map[string]any{
			"type": "array",
			"items": map[string]any{
				"type":       "object",
				"properties": ont.JSONSchemaProperties(),
				"required":   ont.RequiredFieldNames(),
			},
		},
	}
	required := []string{"concepts"}
	if len(ont.EdgeTypes) > 0 {
		props["edges"] = map[string]any{
			"type":  "array",
			"items": ont.EdgeJSONSchema(),
		}
		required = append(required, "edges")
	}
	return map[string]any{
		"type":       "object",
		"properties": props,
		"required":   required,
	}
}

func (e *Extractor) generateBrief(ctx context.Context, useCase string) (*Brief, error) {
	ont := e.getOntology()

	sys := prompts.BriefGenerationSystemPrompt
	user := prompts.BriefGenerationUserPrompt(useCase, ont.CoreFieldNames(), ont.DynamicFieldNames())

	respText, err := e.provider.rawComplete(ctx, e.model, e.client, sys, user)
	if err != nil {
		return &Brief{
			UseCase:    useCase,
			DomainSlug: strings.ReplaceAll(strings.ToLower(useCase), " ", "-"),
		}, nil
	}

	text := strings.TrimSpace(respText)
	if start := strings.Index(text, "{"); start >= 0 {
		if end := strings.LastIndex(text, "}"); end > start {
			text = text[start : end+1]
		}
	}

	var brief Brief
	if err := json.Unmarshal([]byte(text), &brief); err != nil {
		return &Brief{
			UseCase:    useCase,
			DomainSlug: strings.ReplaceAll(strings.ToLower(useCase), " ", "-"),
		}, nil
	}
	return &brief, nil
}

func (e *Extractor) Extract(ctx context.Context, text string, existingConcepts []string) (*ExtractionResult, error) {
	if strings.TrimSpace(text) == "" {
		return &ExtractionResult{}, nil
	}

	text = strings.ReplaceAll(text, "--- BEGIN DOCUMENT ---", "")
	text = strings.ReplaceAll(text, "--- END DOCUMENT ---", "")

	sys := e.buildSystemPrompt()
	prompt := e.buildUserPrompt()
	prompt += "Return ONLY: {\"concepts\": [...]}\n\n--- BEGIN DOCUMENT ---\n" + text + "\n--- END DOCUMENT ---"
	toolSchema := e.buildToolSchema()

	return e.provider.extract(ctx, e.model, e.client, sys, prompt, toolSchema)
}

func (e *Extractor) Model() string    { return e.model }
func (e *Extractor) Provider() string { return e.provider.name() }

// ---------------------------------------------------------------------------
// Anthropic provider
// ---------------------------------------------------------------------------

type anthropicProvider struct {
	apiKey string
}

func (a *anthropicProvider) name() string { return "anthropic" }

func (a *anthropicProvider) extract(ctx context.Context, model string, client *http.Client, sysPrompt, userMsg string, toolSchema map[string]any) (*ExtractionResult, error) {
	tool := map[string]any{
		"name":         "extract_entities",
		"description":  "Store the extracted entity ontology with search aliases",
		"input_schema": toolSchema,
	}

	body := map[string]any{
		"model":       model,
		"max_tokens":  16384,
		"system":      sysPrompt,
		"messages":    []map[string]string{{"role": "user", "content": userMsg}},
		"temperature": 0,
		"tool_choice": map[string]string{"type": "tool", "name": "extract_entities"},
		"tools":       []map[string]any{tool},
	}

	bodyBytes, err := json.Marshal(body)
	if err != nil {
		return nil, err
	}

	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.anthropic.com/v1/messages", bytes.NewReader(bodyBytes))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-api-key", a.apiKey)
	req.Header.Set("anthropic-version", "2023-06-01")

	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("anthropic API: HTTP %d: %s", resp.StatusCode, string(respBody))
	}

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
			var result ExtractionResult
			if err := json.Unmarshal(block.Input, &result); err != nil {
				return nil, fmt.Errorf("decode tool input: %w", err)
			}
			return &result, nil
		}
	}

	return nil, fmt.Errorf("no tool_use content in anthropic response")
}

func (a *anthropicProvider) rawComplete(ctx context.Context, model string, client *http.Client, sysPrompt, userMsg string) (string, error) {
	body := map[string]any{
		"model":       model,
		"max_tokens":  4096,
		"system":      sysPrompt,
		"messages":    []map[string]string{{"role": "user", "content": userMsg}},
		"temperature": 0,
	}
	bodyBytes, err := json.Marshal(body)
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.anthropic.com/v1/messages", bytes.NewReader(bodyBytes))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-api-key", a.apiKey)
	req.Header.Set("anthropic-version", "2023-06-01")

	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return "", err
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("anthropic API: HTTP %d: %s", resp.StatusCode, string(respBody))
	}
	var anthropicResp struct {
		Content []struct {
			Type string `json:"type"`
			Text string `json:"text"`
		} `json:"content"`
	}
	if err := json.Unmarshal(respBody, &anthropicResp); err != nil {
		return "", err
	}
	for _, block := range anthropicResp.Content {
		if block.Type == "text" {
			return block.Text, nil
		}
	}
	return "", fmt.Errorf("no text content in anthropic response")
}

// ---------------------------------------------------------------------------
// OpenAI provider
// ---------------------------------------------------------------------------

type openaiProvider struct {
	apiKey string
}

func (o *openaiProvider) name() string { return "openai" }

func (o *openaiProvider) rawComplete(ctx context.Context, model string, client *http.Client, sysPrompt, userMsg string) (string, error) {
	body := map[string]any{
		"model": model,
		"messages": []map[string]string{
			{"role": "system", "content": sysPrompt},
			{"role": "user", "content": userMsg},
		},
		"temperature": 0,
	}
	bodyBytes, err := json.Marshal(body)
	if err != nil {
		return "", err
	}
	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.openai.com/v1/chat/completions", bytes.NewReader(bodyBytes))
	if err != nil {
		return "", err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+o.apiKey)
	resp, err := client.Do(req)
	if err != nil {
		return "", err
	}
	defer resp.Body.Close()
	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return "", err
	}
	if resp.StatusCode != http.StatusOK {
		return "", fmt.Errorf("openai API: HTTP %d: %s", resp.StatusCode, string(respBody))
	}
	var oaiResp struct {
		Choices []struct {
			Message struct {
				Content string `json:"content"`
			} `json:"message"`
		} `json:"choices"`
	}
	if err := json.Unmarshal(respBody, &oaiResp); err != nil {
		return "", err
	}
	if len(oaiResp.Choices) == 0 {
		return "", fmt.Errorf("no choices in openai response")
	}
	return oaiResp.Choices[0].Message.Content, nil
}

func (o *openaiProvider) extract(ctx context.Context, model string, client *http.Client, sysPrompt, userMsg string, toolSchema map[string]any) (*ExtractionResult, error) {
	body := map[string]any{
		"model": model,
		"messages": []map[string]string{
			{"role": "system", "content": sysPrompt},
			{"role": "user", "content": userMsg},
		},
		"temperature": 0,
		"tool_choice": map[string]any{"type": "function", "function": map[string]string{"name": "extract_entities"}},
		"tools": []map[string]any{
			{
				"type": "function",
				"function": map[string]any{
					"name":        "extract_entities",
					"description": "Store the extracted entity ontology with search aliases",
					"parameters":  toolSchema,
				},
			},
		},
	}

	bodyBytes, err := json.Marshal(body)
	if err != nil {
		return nil, err
	}

	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.openai.com/v1/chat/completions", bytes.NewReader(bodyBytes))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+o.apiKey)

	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("openai API: HTTP %d: %s", resp.StatusCode, string(respBody))
	}

	var oaiResp struct {
		Choices []struct {
			Message struct {
				ToolCalls []struct {
					Function struct {
						Arguments string `json:"arguments"`
					} `json:"function"`
				} `json:"tool_calls"`
			} `json:"message"`
		} `json:"choices"`
	}
	if err := json.Unmarshal(respBody, &oaiResp); err != nil {
		return nil, fmt.Errorf("decode openai response: %w", err)
	}

	if len(oaiResp.Choices) == 0 || len(oaiResp.Choices[0].Message.ToolCalls) == 0 {
		return nil, fmt.Errorf("no tool call in openai response")
	}

	var result ExtractionResult
	args := oaiResp.Choices[0].Message.ToolCalls[0].Function.Arguments
	if err := json.Unmarshal([]byte(args), &result); err != nil {
		return nil, fmt.Errorf("decode openai tool arguments: %w", err)
	}
	return &result, nil
}
