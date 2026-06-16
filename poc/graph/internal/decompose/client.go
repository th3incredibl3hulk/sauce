package decompose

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
)

const decomposeSystem = `You decompose user questions into 2-4 short knowledge graph search queries. Each query should target ONE concept from the question. Output ONLY a JSON array of strings, nothing else. Example: ["revenue loss projection", "warranty claim risk"]`

type Client struct {
	apiKey     string
	model      string
	httpClient *http.Client
}

func NewClient(apiKey string) *Client {
	return &Client{
		apiKey:     apiKey,
		model:      "claude-haiku-4-5-20251001",
		httpClient: &http.Client{Timeout: 10 * time.Second},
	}
}

func (c *Client) Decompose(ctx context.Context, query string) ([]string, error) {
	if c == nil || c.apiKey == "" {
		return []string{query}, nil
	}

	body, _ := json.Marshal(map[string]any{
		"model":      c.model,
		"max_tokens": 200,
		"system":     decomposeSystem,
		"messages": []map[string]string{
			{"role": "user", "content": query},
		},
	})

	req, err := http.NewRequestWithContext(ctx, "POST", "https://api.anthropic.com/v1/messages", bytes.NewReader(body))
	if err != nil {
		return []string{query}, nil
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("x-api-key", c.apiKey)
	req.Header.Set("anthropic-version", "2023-06-01")

	resp, err := c.httpClient.Do(req)
	if err != nil {
		slog.Warn("decompose LLM call failed", "err", err)
		return []string{query}, nil
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return []string{query}, nil
	}
	if resp.StatusCode != 200 {
		slog.Warn("decompose LLM non-200", "status", resp.StatusCode, "body", string(respBody[:min(len(respBody), 200)]))
		return []string{query}, nil
	}

	var result struct {
		Content []struct {
			Text string `json:"text"`
		} `json:"content"`
	}
	if err := json.Unmarshal(respBody, &result); err != nil || len(result.Content) == 0 {
		return []string{query}, nil
	}

	text := strings.TrimSpace(result.Content[0].Text)
	// Strip markdown fences if present
	text = strings.TrimPrefix(text, "```json")
	text = strings.TrimPrefix(text, "```")
	text = strings.TrimSuffix(text, "```")
	text = strings.TrimSpace(text)

	var queries []string
	if err := json.Unmarshal([]byte(text), &queries); err != nil {
		slog.Warn("decompose parse failed", "text", text, "err", err)
		return []string{query}, nil
	}

	if len(queries) == 0 {
		return []string{query}, nil
	}

	slog.Debug("query decomposed", "original", query, "sub_queries", queries)
	return queries, nil
}

// Short queries (1-2 words) don't need decomposition.
func NeedsDecomposition(query string) bool {
	return len(strings.Fields(query)) > 2
}

func (c *Client) Enabled() bool {
	return c != nil && c.apiKey != ""
}

func Disabled() string {
	return fmt.Sprintf("query decomposition disabled (no ANTHROPIC_API_KEY)")
}
