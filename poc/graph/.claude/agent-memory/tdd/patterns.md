# Test Patterns

Patterns observed in existing code. Follow these in new tests.

## Graph Unit Test Pattern
- Files: `internal/graph/graph.go`, `internal/graph/execute.go`, `internal/graph/filter.go`
- Description: Test graph operations by constructing a minimal graph with `graph.New()`, adding specific nodes/edges/actions, then asserting on method return values.
- Key elements:
  - Create graph: `g := graph.New()`
  - Add node: `g.AddNode(&models.Node{Slug: "test", Type: models.NodeTypeConcept, Properties: map[string]any{"name": "Test"}})`
  - Add edge: `g.AddEdge(&models.Edge{From: "a", To: "b", Type: "related", DirectionAffinity: "segments"})`
  - Assert: use `t.Errorf` / `t.Fatalf` with clear messages

## HTTP Handler Test Pattern
- Files: `internal/api/handlers.go`, `internal/api/router.go`
- Description: Test HTTP handlers using `httptest.NewRecorder` and the chi router. Seed a graph, create the router, send requests, assert on status codes and JSON bodies.
- Key elements:
  - Setup: `g := graph.New(); seed minimal data; r := api.NewRouter(g)`
  - Request: `req := httptest.NewRequest("GET", "/api/v1/concepts/test-slug", nil)`
  - Record: `w := httptest.NewRecorder(); r.ServeHTTP(w, req)`
  - Assert: check `w.Code`, decode `w.Body` as JSON, check fields

## Consumer Filter Test Pattern
- Files: `internal/graph/filter.go`
- Description: Test that `graph.Filter()` correctly hides technical properties/actions/links from the analyst role while showing everything to the engineer role.
- Key elements:
  - Build a `models.ResolveResponse` with both technical and business properties
  - Call `graph.Filter(resp, graph.RoleAnalyst)` and `graph.Filter(resp, graph.RoleEngineer)`
  - Assert analyst response excludes `calculationSpec`, `sourceSystem`, `pipeline`, etc.
  - Assert engineer response includes everything

## Table-Driven Test Pattern
- Description: Standard Go table-driven test structure for parameterized testing.
- Key elements:
  - Define `tests := []struct{ name string; input ...; want ... }{ ... }`
  - Loop with `for _, tc := range tests { t.Run(tc.name, func(t *testing.T) { ... }) }`
  - Good for: search filters, slug generation, content negotiation, error cases
