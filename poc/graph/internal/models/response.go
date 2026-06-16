package models

// APIError is the standard JSON error envelope.
type APIError struct {
	Error string `json:"error"`
	Code  string `json:"code,omitempty"`
}

// ResolveResponse is the canonical response shape for the resolve endpoint.
// It follows a SIREN-inspired hypermedia format with JSON+LD context.
type ResolveResponse struct {
	Context        string           `json:"@context"`
	ID             string           `json:"@id"`
	Type           string           `json:"@type"`
	Direction      *string          `json:"direction"`
	Properties     map[string]any   `json:"properties"`
	Links          []Link           `json:"links"`
	Actions        []ActionRef      `json:"actions"`
	RelatedContext []RelatedConcept `json:"relatedContext,omitempty"`
}

// RelatedConcept summarises a linked concept for enhanced resolve responses.
type RelatedConcept struct {
	Slug       string  `json:"slug"`
	Name       string  `json:"name"`
	Definition string  `json:"definition"`
	Relation   string  `json:"relation"`
	Similarity float64 `json:"similarity,omitempty"`
}

// ProposedEdge represents a relationship discovered by similarity analysis.
type ProposedEdge struct {
	FromSlug   string  `json:"fromSlug"`
	ToSlug     string  `json:"toSlug"`
	Similarity float64 `json:"similarity"`
	EdgeType   string  `json:"edgeType"`
}

// Link is a navigational reference to another addressable resource.
type Link struct {
	Rel   string  `json:"rel"`
	Href  string  `json:"href"`
	Title string  `json:"title,omitempty"`
	Score float64 `json:"score,omitempty"`
}

// ActionKind categorises what an action does.
type ActionKind = string

const (
	ActionKindQuery    ActionKind = "query"
	ActionKindNavigate ActionKind = "navigate"
	ActionKindExport   ActionKind = "export"
	ActionKindMutate   ActionKind = "mutate"
)

// ActionField describes one parameter of an action.
type ActionField struct {
	Name     string `json:"name"`
	Type     string `json:"type"`
	Required bool   `json:"required,omitempty"`
}

// Action is a terminal operation attached to a concept.
type Action struct {
	Name        string        `json:"name"`
	Title       string        `json:"title"`
	Kind        ActionKind    `json:"kind"`
	ConceptSlug string        `json:"conceptSlug,omitempty"`
	Target      string        `json:"target,omitempty"`
	Fields      []ActionField `json:"fields,omitempty"`
	Visibility  []string      `json:"visibility,omitempty"`
}

// ActionRef is an action entry in a resolve response. It mirrors Action but
// is shaped for the response (no conceptSlug, no visibility).
type ActionRef struct {
	Name   string        `json:"name"`
	Title  string        `json:"title"`
	Kind   ActionKind    `json:"kind"`
	Target string        `json:"target,omitempty"`
	Fields []ActionField `json:"fields,omitempty"`
}

// ExecutionPlan is the response shape for the execute endpoint.
type ExecutionPlan struct {
	Context    string             `json:"@context"`
	Type       string             `json:"@type"`
	Properties ExecutionPlanProps `json:"properties"`
	Plan       ExecutionPlanSpec  `json:"plan"`
	Links      []Link             `json:"links"`
	Actions    []ActionRef        `json:"actions"`
}

// ExecutionPlanProps holds metadata about the execution request.
type ExecutionPlanProps struct {
	ConceptSlug string         `json:"conceptSlug"`
	ActionName  string         `json:"actionName"`
	Parameters  map[string]any `json:"parameters"`
	Timestamp   string         `json:"timestamp"`
}

// ExecutionPlanSpec is the specification of what to execute against an external system.
type ExecutionPlanSpec struct {
	TargetSystem  string   `json:"targetSystem"`
	Protocol      string   `json:"protocol"`
	Specification any      `json:"specification"`
	Governance    []string `json:"governance,omitempty"`
	ExpectedShape any      `json:"expectedShape,omitempty"`
}

// PublishRequest holds one or more graph mutation operations.
type PublishRequest struct {
	Operations []Operation `json:"operations"`
	ProjectID  string      `json:"projectId,omitempty"`
	ProposedBy string      `json:"proposedBy,omitempty"`
	Source     string      `json:"source,omitempty"`
}

// OpType identifies a graph mutation operation.
type OpType = string

const (
	OpAddNode      OpType = "add-node"
	OpAddEdge      OpType = "add-edge"
	OpRemoveNode   OpType = "remove-node"
	OpRemoveEdge   OpType = "remove-edge"
	OpAddAction    OpType = "add-action"
	OpRemoveAction OpType = "remove-action"
	OpUpdateNode   OpType = "update-node"
)

// Operation is a single graph mutation.
type Operation struct {
	// Op is the operation type.
	Op OpType `json:"op"`

	// Node is set for "add-node" operations.
	Node *Node `json:"node,omitempty"`

	// Edge is set for "add-edge" and "remove-edge" operations.
	Edge *Edge `json:"edge,omitempty"`

	// Action is set for "add-action" and "remove-action" operations.
	Action *Action `json:"action,omitempty"`
}

// PublishResponse confirms the result of a publish request.
type PublishResponse struct {
	Applied int    `json:"applied"`
	Queued  int    `json:"queued,omitempty"`
	Status  string `json:"status"`
}

// SearchRequest holds search parameters.
type SearchRequest struct {
	Query       string   `json:"q"`
	Domain      string   `json:"domain,omitempty"`
	Type        string   `json:"type,omitempty"`
	Status      string   `json:"status,omitempty"`
	EntityClass string   `json:"entity_class,omitempty"` // filter concepts by entity class (e.g. "person", "metric")
	Limit       int      `json:"limit,omitempty"`
	Layer       int      `json:"layer,omitempty"`        // 1 = most-connected nodes, 2 = mid, 3 = least-connected; 0 = no filter
	SearchTypes []string `json:"search_types,omitempty"` // node types to search: "concept", "fact", "domain"; empty = concept only
	Fields      []string `json:"-"`                      // optional property filter — only include these keys in Properties
	ProjectID   string   `json:"project_id,omitempty"`   // filter results to nodes belonging to this project
}

// SearchResult is a single result in a search response.
type SearchResult struct {
	Slug       string         `json:"slug"`
	Name       string         `json:"name"`
	Type       string         `json:"type"`
	Score      float64        `json:"score"`
	Properties map[string]any `json:"properties,omitempty"`
	Directions []string       `json:"directions,omitempty"`
	Href       string         `json:"href,omitempty"`
	Sources    []string       `json:"sources,omitempty"`
}

// SearchResponse wraps search results.
type SearchResponse struct {
	Context string         `json:"@context,omitempty"`
	Type    string         `json:"@type,omitempty"`
	Query   string         `json:"query"`
	Results []SearchResult `json:"results"`
	Total   int            `json:"total"`
}
