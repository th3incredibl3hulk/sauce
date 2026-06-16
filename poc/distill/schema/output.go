package schema

// Node types in the graph.
const (
	NodeTypeEntity     = "Entity"
	NodeTypeEvidence   = "Evidence"
	NodeTypeEntityType = "EntityType"
	NodeTypeDocument   = "Document"
)

// Structural edge types (graph plumbing — always present).
const (
	EdgeTypeIsA          = "isA"          // Entity -> EntityType
	EdgeTypeHasEvidence  = "hasEvidence"  // Entity -> Evidence
	EdgeTypeEvidenceFrom = "evidenceFrom" // Evidence -> Document
)
