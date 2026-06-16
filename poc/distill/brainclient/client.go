package brainclient

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"time"
)

type Client struct {
	baseURL  string
	secret   string
	tenantID string
	client   *http.Client
}

func NewClient(baseURL, secret, tenantID string) *Client {
	return &Client{
		baseURL:  baseURL,
		secret:   secret,
		tenantID: tenantID,
		client:   &http.Client{Timeout: 30 * time.Second},
	}
}

// Note is the Brain note shape.
type Note struct {
	ID          string         `json:"id"`
	ProjectID   string         `json:"project_id"`
	Type        string         `json:"type"`
	Title       string         `json:"title"`
	Body        string         `json:"body"`
	Frontmatter map[string]any `json:"frontmatter"`
	Aliases     []string       `json:"aliases"`
	AuthorType  string         `json:"author_type,omitempty"`
	AuthorID    string         `json:"author_id,omitempty"`
	CreatedAt   string         `json:"created_at"`
	UpdatedAt   string         `json:"updated_at"`
}

type CreateNoteRequest struct {
	Title       string         `json:"title"`
	Body        string         `json:"body"`
	Type        string         `json:"type,omitempty"`
	Aliases     []string       `json:"aliases,omitempty"`
	Frontmatter map[string]any `json:"frontmatter,omitempty"`
	AuthorType  string         `json:"author_type,omitempty"`
	AuthorID    string         `json:"author_id,omitempty"`
}

type Edge struct {
	ID        string `json:"id"`
	ProjectID string `json:"project_id"`
	FromNote  string `json:"from_note"`
	ToNote    string `json:"to_note"`
	RelType   string `json:"rel_type"`
	CreatedAt string `json:"created_at"`
}

type SearchResult struct {
	NoteID  string  `json:"note_id"`
	Title   string  `json:"title"`
	Score   float64 `json:"score"`
	Snippet string  `json:"snippet"`
}

type SearchResponse struct {
	Results []SearchResult `json:"results"`
}

type ReferencesResponse struct {
	Edges []Edge `json:"edges"`
	Total int    `json:"total"`
}

type NotesResponse struct {
	Notes []Note `json:"notes"`
}

func (c *Client) do(ctx context.Context, method, path string, body any) ([]byte, int, error) {
	var reqBody io.Reader
	if body != nil {
		b, err := json.Marshal(body)
		if err != nil {
			return nil, 0, fmt.Errorf("marshal body: %w", err)
		}
		reqBody = bytes.NewReader(b)
	}

	req, err := http.NewRequestWithContext(ctx, method, c.baseURL+path, reqBody)
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("Authorization", "Bearer "+c.secret)
	req.Header.Set("X-Finch-Tenant", c.tenantID)

	resp, err := c.client.Do(req)
	if err != nil {
		return nil, 0, err
	}
	defer resp.Body.Close()

	respBody, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, resp.StatusCode, err
	}
	return respBody, resp.StatusCode, nil
}

func (c *Client) CreateNote(ctx context.Context, projectID string, req CreateNoteRequest) (*Note, error) {
	body, status, err := c.do(ctx, "POST", "/v1/projects/"+projectID+"/notes", req)
	if err != nil {
		return nil, err
	}
	if status != http.StatusCreated {
		return nil, fmt.Errorf("create note: HTTP %d: %s", status, body)
	}
	var note Note
	if err := json.Unmarshal(body, &note); err != nil {
		return nil, fmt.Errorf("decode note: %w", err)
	}
	return &note, nil
}

func (c *Client) CreateEdge(ctx context.Context, fromNoteID, toNoteID string) (*Edge, error) {
	payload := map[string]string{"to_note": toNoteID}
	body, status, err := c.do(ctx, "POST", "/v1/notes/"+fromNoteID+"/links", payload)
	if err != nil {
		return nil, err
	}
	if status == http.StatusConflict {
		return nil, nil // edge already exists
	}
	if status != http.StatusCreated {
		return nil, fmt.Errorf("create edge: HTTP %d: %s", status, body)
	}
	var edge Edge
	if err := json.Unmarshal(body, &edge); err != nil {
		return nil, fmt.Errorf("decode edge: %w", err)
	}
	return &edge, nil
}

func (c *Client) GetNote(ctx context.Context, noteID string) (*Note, error) {
	body, status, err := c.do(ctx, "GET", "/v1/notes/"+noteID, nil)
	if err != nil {
		return nil, err
	}
	if status == http.StatusNotFound {
		return nil, nil
	}
	if status != http.StatusOK {
		return nil, fmt.Errorf("get note: HTTP %d: %s", status, body)
	}
	var note Note
	if err := json.Unmarshal(body, &note); err != nil {
		return nil, fmt.Errorf("decode note: %w", err)
	}
	return &note, nil
}

func (c *Client) Search(ctx context.Context, projectID, query string, noteType string, limit int) ([]SearchResult, error) {
	params := url.Values{}
	params.Set("q", query)
	if noteType != "" {
		params.Set("type", noteType)
	}
	if limit > 0 {
		params.Set("limit", strconv.Itoa(limit))
	}
	body, status, err := c.do(ctx, "GET", "/v1/projects/"+projectID+"/search?"+params.Encode(), nil)
	if err != nil {
		return nil, err
	}
	if status != http.StatusOK {
		return nil, fmt.Errorf("search: HTTP %d: %s", status, body)
	}
	var resp SearchResponse
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("decode search: %w", err)
	}
	return resp.Results, nil
}

func (c *Client) ListReferences(ctx context.Context, noteID string) ([]Edge, error) {
	body, status, err := c.do(ctx, "GET", "/v1/notes/"+noteID+"/references", nil)
	if err != nil {
		return nil, err
	}
	if status == http.StatusNotFound {
		return nil, nil
	}
	if status != http.StatusOK {
		return nil, fmt.Errorf("list references: HTTP %d: %s", status, body)
	}
	var resp ReferencesResponse
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("decode references: %w", err)
	}
	return resp.Edges, nil
}

func (c *Client) ListNotes(ctx context.Context, projectID, noteType string, limit int) ([]Note, error) {
	params := url.Values{}
	if noteType != "" {
		params.Set("type", noteType)
	}
	if limit > 0 {
		params.Set("limit", strconv.Itoa(limit))
	}
	body, status, err := c.do(ctx, "GET", "/v1/projects/"+projectID+"/notes?"+params.Encode(), nil)
	if err != nil {
		return nil, err
	}
	if status != http.StatusOK {
		return nil, fmt.Errorf("list notes: HTTP %d: %s", status, body)
	}
	var resp NotesResponse
	if err := json.Unmarshal(body, &resp); err != nil {
		return nil, fmt.Errorf("decode notes: %w", err)
	}
	return resp.Notes, nil
}
