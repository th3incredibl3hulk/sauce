package models

// Project is a scoped subset of the graph for a specific use case.
type Project struct {
	ID             string          `json:"id"`
	DomainSlug     string          `json:"domainSlug,omitempty"`
	Name           string          `json:"name"`
	Description    string          `json:"description,omitempty"`
	OntologyConfig *OntologyConfig `json:"ontologyConfig,omitempty"`
}

// OntologyConfig describes the ontology used to ingest this project.
// The search/traverse API uses it to format output per use case.
type OntologyConfig struct {
	Name           string         `json:"name"`
	PropertyFields []string       `json:"propertyFields"`
	HintFields     []string       `json:"hintFields"`
	ContextFields  []ContextField `json:"contextFields"`
	EntityTypes    []string       `json:"entityTypes"`
	EdgeTypes      []string       `json:"edgeTypes"`
	Skills         []Skill        `json:"skills,omitempty"`
}

// ContextField defines a field to render in context text output.
type ContextField struct {
	Key   string `json:"key"`
	Label string `json:"label"`
}

// TraversalPath defines one step of a graph traversal in a skill.
type TraversalPath struct {
	EdgeType    string   `json:"edgeType"`
	Direction   string   `json:"direction"`
	TargetTypes []string `json:"targetTypes"`
	Label       string   `json:"label"`
	SourceLabel string   `json:"sourceLabel,omitempty"`
	Depth       int      `json:"depth"`
}

// Skill is a graph-aware retrieval plan bound to entity types.
// At serve time the graph API executes traversal paths and assembles context.
type Skill struct {
	Name           string          `json:"name"`
	Description    string          `json:"description"`
	Trigger        string          `json:"trigger"`
	EntryTypes     []string        `json:"entryTypes"`
	TraversalPaths []TraversalPath `json:"traversalPaths"`
	AssemblyRule   string          `json:"assemblyRule"`
}
