package api

import (
	"context"
	"errors"
	"strings"
	"testing"

	"github.com/collibra/context-engine/internal/models"
	"github.com/collibra/context-engine/internal/store"
)

// stubStore implements store.Store with in-memory maps for nodes and edges.
// Only the methods used by executeSkill and handleProjectGet are implemented;
// the rest panic so any unexpected call is visible immediately.
type stubStore struct {
	nodes map[string]*models.Node
	edges []*models.Edge

	// If set, these force errors on calls.
	edgesFromErr  error
	edgesToErr    error
	getNodeErr    error
	getProjectErr error

	projects map[string]*models.Project
}

func newStubStore() *stubStore {
	return &stubStore{
		nodes:    make(map[string]*models.Node),
		projects: make(map[string]*models.Project),
	}
}

func (s *stubStore) GetNode(_ context.Context, slug string) (*models.Node, error) {
	if s.getNodeErr != nil {
		return nil, s.getNodeErr
	}
	return s.nodes[slug], nil
}

func (s *stubStore) EdgesFrom(_ context.Context, slug string) ([]*models.Edge, error) {
	if s.edgesFromErr != nil {
		return nil, s.edgesFromErr
	}
	var out []*models.Edge
	for _, e := range s.edges {
		if e.From == slug {
			out = append(out, e)
		}
	}
	return out, nil
}

func (s *stubStore) EdgesTo(_ context.Context, slug string) ([]*models.Edge, error) {
	if s.edgesToErr != nil {
		return nil, s.edgesToErr
	}
	var out []*models.Edge
	for _, e := range s.edges {
		if e.To == slug {
			out = append(out, e)
		}
	}
	return out, nil
}

func (s *stubStore) GetProject(_ context.Context, id string) (*models.Project, error) {
	if s.getProjectErr != nil {
		return nil, s.getProjectErr
	}
	return s.projects[id], nil
}

// --- Unused interface methods (panic if called unexpectedly) ---

func (s *stubStore) PutNode(context.Context, *models.Node) error { panic("not implemented") }
func (s *stubStore) ListNodes(context.Context, models.NodeType, string) ([]*models.Node, error) {
	panic("not implemented")
}
func (s *stubStore) CountNodesByType(context.Context) (map[string]int, error) {
	panic("not implemented")
}
func (s *stubStore) RemoveNode(context.Context, string) (bool, error) { panic("not implemented") }
func (s *stubStore) UpdateNodeLayouts(context.Context, []store.NodeLayout) error {
	panic("not implemented")
}
func (s *stubStore) NodesInViewport(context.Context, store.ViewportRequest) ([]store.ViewportNode, error) {
	panic("not implemented")
}
func (s *stubStore) PutEdge(context.Context, *models.Edge) error { panic("not implemented") }
func (s *stubStore) ListEdges(context.Context, string) ([]*models.Edge, error) {
	panic("not implemented")
}
func (s *stubStore) RemoveEdge(context.Context, string, string, string) (bool, error) {
	panic("not implemented")
}
func (s *stubStore) PutAction(context.Context, *models.Action) error { panic("not implemented") }
func (s *stubStore) ActionsFor(context.Context, string) ([]*models.Action, error) {
	panic("not implemented")
}
func (s *stubStore) ListAllActions(context.Context) (map[string][]*models.Action, error) {
	panic("not implemented")
}
func (s *stubStore) RemoveAction(context.Context, string, string) (bool, error) {
	panic("not implemented")
}
func (s *stubStore) PutEmbedding(context.Context, string, int, string, string, string, []float32) error {
	panic("not implemented")
}
func (s *stubStore) GetEmbedding(context.Context, string, int) ([]float32, error) {
	panic("not implemented")
}
func (s *stubStore) SearchByVector(context.Context, []float32, int, string) ([]store.VectorResult, error) {
	panic("not implemented")
}
func (s *stubStore) PutProject(context.Context, *models.Project) error { panic("not implemented") }
func (s *stubStore) ListProjects(context.Context, string) ([]*models.Project, error) {
	panic("not implemented")
}
func (s *stubStore) DeleteProject(context.Context, string) error { panic("not implemented") }
func (s *stubStore) PutProjectSource(context.Context, *models.ProjectSource) (int64, error) {
	panic("not implemented")
}
func (s *stubStore) ListProjectSources(context.Context, string) ([]*models.ProjectSource, error) {
	panic("not implemented")
}
func (s *stubStore) UpdateProjectSourceCount(context.Context, int64, int) error {
	panic("not implemented")
}
func (s *stubStore) DeleteProjectSource(context.Context, int64) error   { panic("not implemented") }
func (s *stubStore) GetSetting(context.Context, string) (string, error) { panic("not implemented") }
func (s *stubStore) PutSetting(context.Context, string, string) error   { panic("not implemented") }
func (s *stubStore) SearchByText(context.Context, string, string, string, int, string) ([]store.TextSearchResult, error) {
	panic("not implemented")
}
func (s *stubStore) PurgeCurationForSlugs(context.Context, []string) (int, error) {
	panic("not implemented")
}

// --- Tests ---

func TestExecuteSkill_SQLContext(t *testing.T) {
	ss := newStubStore()

	// Set up graph: metric -> usesColumn -> column -> belongsTo -> table
	ss.nodes["churn-rate"] = &models.Node{Slug: "churn-rate", Type: models.NodeTypeEntity, Properties: map[string]any{"name": "Churn Rate", "definition": "Monthly churn"}}
	ss.nodes["col-status"] = &models.Node{Slug: "col-status", Type: models.NodeTypeEntity, Properties: map[string]any{"name": "subscriptions.status"}}
	ss.nodes["table-subs"] = &models.Node{Slug: "table-subs", Type: models.NodeTypeEntity, Properties: map[string]any{"name": "subscriptions"}}
	ss.nodes["et-metric"] = &models.Node{Slug: "et-metric", Type: models.NodeTypeEntityType, Properties: map[string]any{"name": "Metric"}}
	ss.nodes["et-column"] = &models.Node{Slug: "et-column", Type: models.NodeTypeEntityType, Properties: map[string]any{"name": "Column"}}
	ss.nodes["et-table"] = &models.Node{Slug: "et-table", Type: models.NodeTypeEntityType, Properties: map[string]any{"name": "Table"}}

	ss.edges = []*models.Edge{
		{From: "churn-rate", To: "et-metric", Type: models.EdgeTypeIsA},
		{From: "churn-rate", To: "col-status", Type: "usesColumn"},
		{From: "col-status", To: "et-column", Type: models.EdgeTypeIsA},
		{From: "col-status", To: "table-subs", Type: "belongsTo"},
		{From: "table-subs", To: "et-table", Type: models.EdgeTypeIsA},
	}

	skills := []models.Skill{{
		Name:       "text-to-sql",
		EntryTypes: []string{"Metric"},
		TraversalPaths: []models.TraversalPath{
			{EdgeType: "usesColumn", Direction: "outgoing", TargetTypes: []string{"Column"}, Label: "columns", Depth: 1},
			{EdgeType: "belongsTo", Direction: "outgoing", TargetTypes: []string{"Table"}, Label: "tables", SourceLabel: "columns", Depth: 1},
		},
		AssemblyRule: "sql-context",
	}}

	var sb strings.Builder
	executeSkill(context.Background(), &sb, "churn-rate", "Metric", skills, ss)

	out := sb.String()
	if !strings.Contains(out, "[text-to-sql]") {
		t.Errorf("expected skill header, got: %s", out)
	}
	if !strings.Contains(out, "subscriptions.status") {
		t.Errorf("expected column name in output, got: %s", out)
	}
	if !strings.Contains(out, "subscriptions") {
		t.Errorf("expected table name in output, got: %s", out)
	}
}

func TestExecuteSkill_EntryTypeFiltering(t *testing.T) {
	ss := newStubStore()
	ss.nodes["some-entity"] = &models.Node{Slug: "some-entity", Type: models.NodeTypeEntity, Properties: map[string]any{"name": "Some Entity"}}

	skills := []models.Skill{{
		Name:       "text-to-sql",
		EntryTypes: []string{"Metric"},
		TraversalPaths: []models.TraversalPath{
			{EdgeType: "usesColumn", Direction: "outgoing", Label: "columns", Depth: 1},
		},
		AssemblyRule: "sql-context",
	}}

	var sb strings.Builder
	executeSkill(context.Background(), &sb, "some-entity", "Table", skills, ss)

	if sb.Len() != 0 {
		t.Errorf("expected no output for non-matching entity type, got: %s", sb.String())
	}
}

func TestExecuteSkill_EdgeErrorLogged(t *testing.T) {
	ss := newStubStore()
	ss.edgesFromErr = errors.New("db connection lost")

	skills := []models.Skill{{
		Name:       "generic",
		EntryTypes: []string{},
		TraversalPaths: []models.TraversalPath{
			{EdgeType: "relatedTo", Direction: "outgoing", Label: "related", Depth: 1},
		},
		AssemblyRule: "definition-bundle",
	}}

	var sb strings.Builder
	executeSkill(context.Background(), &sb, "some-slug", "Metric", skills, ss)

	if sb.Len() != 0 {
		t.Errorf("expected no output when store errors, got: %s", sb.String())
	}
}

func TestExecuteSkill_DepthMultiHop(t *testing.T) {
	ss := newStubStore()

	// Chain: a --rel--> b --rel--> c
	ss.nodes["a"] = &models.Node{Slug: "a", Type: models.NodeTypeEntity, Properties: map[string]any{"name": "A"}}
	ss.nodes["b"] = &models.Node{Slug: "b", Type: models.NodeTypeEntity, Properties: map[string]any{"name": "B"}}
	ss.nodes["c"] = &models.Node{Slug: "c", Type: models.NodeTypeEntity, Properties: map[string]any{"name": "C", "definition": "Node C"}}

	ss.edges = []*models.Edge{
		{From: "a", To: "b", Type: "relatedTo"},
		{From: "b", To: "c", Type: "relatedTo"},
	}

	skills := []models.Skill{{
		Name:       "deep-walk",
		EntryTypes: []string{},
		TraversalPaths: []models.TraversalPath{
			{EdgeType: "relatedTo", Direction: "outgoing", Label: "related", Depth: 2},
		},
		AssemblyRule: "definition-bundle",
	}}

	var sb strings.Builder
	executeSkill(context.Background(), &sb, "a", "Any", skills, ss)

	out := sb.String()
	if !strings.Contains(out, "B") {
		t.Errorf("expected depth-1 node B, got: %s", out)
	}
	if !strings.Contains(out, "C") {
		t.Errorf("expected depth-2 node C, got: %s", out)
	}
}

func TestAssembleSQLContext(t *testing.T) {
	collected := map[string][]collectedNode{
		"tables":   {{slug: "t1", name: "orders"}, {slug: "t2", name: "customers"}},
		"columns":  {{slug: "c1", name: "orders.total"}},
		"formulas": {{slug: "f1", name: "sum", properties: map[string]any{"formula": "SUM(orders.total)"}}},
	}

	var sb strings.Builder
	assembleSQLContext(&sb, "text-to-sql", collected)

	out := sb.String()
	if !strings.Contains(out, "Tables: orders, customers") {
		t.Errorf("expected tables line, got: %s", out)
	}
	if !strings.Contains(out, "Columns: orders.total") {
		t.Errorf("expected columns line, got: %s", out)
	}
	if !strings.Contains(out, "Formula: SUM(orders.total)") {
		t.Errorf("expected formula line, got: %s", out)
	}
}

func TestAssembleDefinitionBundle_Deterministic(t *testing.T) {
	collected := map[string][]collectedNode{
		"zebras":  {{slug: "z1", name: "Zebra", definition: "Striped animal"}},
		"alpacas": {{slug: "a1", name: "Alpaca", definition: "Fluffy animal"}},
	}

	var sb strings.Builder
	assembleDefinitionBundle(&sb, "test-skill", collected)

	out := sb.String()
	alpacaIdx := strings.Index(out, "alpacas:")
	zebraIdx := strings.Index(out, "zebras:")
	if alpacaIdx < 0 || zebraIdx < 0 {
		t.Fatalf("expected both labels in output, got: %s", out)
	}
	if alpacaIdx >= zebraIdx {
		t.Errorf("expected sorted label order (alpacas before zebras), got: %s", out)
	}
}

func TestHandleProjectGet_DBErrorReturns500(t *testing.T) {
	ss := newStubStore()
	ss.getProjectErr = errors.New("connection refused")

	handler := handleProjectGet(ss)

	// Use httptest to exercise the handler.
	req := httpRequestWithChiParam(t, "id", "proj-1")
	rr := executeHandler(t, handler, req)

	if rr.Code != 500 {
		t.Errorf("expected 500 for DB error, got %d", rr.Code)
	}
}

func TestHandleProjectGet_NotFoundReturns404(t *testing.T) {
	ss := newStubStore()

	handler := handleProjectGet(ss)
	req := httpRequestWithChiParam(t, "id", "nonexistent")
	rr := executeHandler(t, handler, req)

	if rr.Code != 404 {
		t.Errorf("expected 404 for missing project, got %d", rr.Code)
	}
}
