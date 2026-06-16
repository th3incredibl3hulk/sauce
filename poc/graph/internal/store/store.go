package store

import (
	"context"

	"github.com/collibra/context-engine/internal/models"
)

// VectorResult is a single result from a vector similarity search.
type VectorResult struct {
	Slug       string
	ChunkIndex int
	Source     string
	Score      float64
}

// SimilarPair is a pair of slugs with their cosine similarity.
type SimilarPair struct {
	SlugA      string
	SlugB      string
	Similarity float64
}

// NodeLayout is a slug → (x, y) pair for batch layout updates.
type NodeLayout struct {
	Slug string
	X    float64
	Y    float64
}

// ViewportNode is a node returned by a viewport query.
type ViewportNode struct {
	Slug       string         `json:"slug"`
	Type       string         `json:"type"`
	Properties map[string]any `json:"properties"`
	X          float64        `json:"x"`
	Y          float64        `json:"y"`
	ChildCount int            `json:"childCount,omitempty"`
}

// ViewportRequest defines the parameters for a spatial graph query.
type ViewportRequest struct {
	ProjectID string
	MinX      float64
	MaxX      float64
	MinY      float64
	MaxY      float64
	Zoom      float64
}

// TextSearchResult is a candidate node returned by a text search.
type TextSearchResult struct {
	Slug       string
	Name       string
	Definition string
	Domain     string
	Status     string
	Type       string
	Properties map[string]any
	Score      float64
}

// EntitySummary is a single entity returned in a paginated list.
type EntitySummary struct {
	Slug          string         `json:"slug"`
	Name          string         `json:"name"`
	Definition    string         `json:"definition,omitempty"`
	Properties    map[string]any `json:"properties,omitempty"`
	LinkCount     int            `json:"linkCount"`
	EvidenceCount int            `json:"evidenceCount"`
}

// EntityPage is a paginated list of entities of a given type.
type EntityPage struct {
	Entities []EntitySummary `json:"entities"`
	Total    int             `json:"total"`
}

// Store is the persistence interface for the knowledge graph.
type Store interface {
	// Nodes
	PutNode(ctx context.Context, node *models.Node) error
	GetNode(ctx context.Context, slug string) (*models.Node, error)
	ListNodes(ctx context.Context, nodeType models.NodeType, projectID string) ([]*models.Node, error)
	CountNodesByType(ctx context.Context) (map[string]int, error)
	RemoveNode(ctx context.Context, slug string) (bool, error)

	// Layout
	UpdateNodeLayouts(ctx context.Context, layouts []NodeLayout) error
	NodesInViewport(ctx context.Context, req ViewportRequest) ([]ViewportNode, error)

	// Edges
	PutEdge(ctx context.Context, edge *models.Edge) error
	EdgesFrom(ctx context.Context, slug string) ([]*models.Edge, error)
	EdgesTo(ctx context.Context, slug string) ([]*models.Edge, error)
	ListEdges(ctx context.Context, projectID string) ([]*models.Edge, error)
	RemoveEdge(ctx context.Context, from, to, edgeType string) (bool, error)

	// Actions
	PutAction(ctx context.Context, action *models.Action) error
	ActionsFor(ctx context.Context, conceptSlug string) ([]*models.Action, error)
	ListAllActions(ctx context.Context) (map[string][]*models.Action, error)
	RemoveAction(ctx context.Context, conceptSlug, actionName string) (bool, error)

	// Vectors
	PutEmbedding(ctx context.Context, slug string, chunkIndex int, source, name, description string, vec []float32) error
	GetEmbedding(ctx context.Context, slug string, chunkIndex int) ([]float32, error)
	SearchByVector(ctx context.Context, query []float32, limit int, projectID string) ([]VectorResult, error)

	// Projects
	PutProject(ctx context.Context, project *models.Project) error
	GetProject(ctx context.Context, id string) (*models.Project, error)
	ListProjects(ctx context.Context, domainSlug string) ([]*models.Project, error)
	DeleteProject(ctx context.Context, id string) error

	// Project Sources
	PutProjectSource(ctx context.Context, source *models.ProjectSource) (int64, error)
	ListProjectSources(ctx context.Context, projectID string) ([]*models.ProjectSource, error)
	UpdateProjectSourceCount(ctx context.Context, id int64, documentCount int) error
	DeleteProjectSource(ctx context.Context, id int64) error

	// Settings
	GetSetting(ctx context.Context, key string) (string, error)
	PutSetting(ctx context.Context, key, value string) error

	// Text search
	SearchByText(ctx context.Context, query, domain, status string, limit int, projectID string) ([]TextSearchResult, error)

	// Curation
	PurgeCurationForSlugs(ctx context.Context, slugs []string) (int, error)
}
