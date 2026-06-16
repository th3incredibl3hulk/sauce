package models

// NodeType identifies the kind of node in the knowledge graph.
type NodeType string

const (
	NodeTypeConcept    NodeType = "Concept"
	NodeTypeFact       NodeType = "Fact"
	NodeTypePerson     NodeType = "Person"
	NodeTypeDocument   NodeType = "Document"
	NodeTypeClass      NodeType = "Class"
	NodeTypeDomain     NodeType = "Domain"
	NodeTypeEntity     NodeType = "Entity"
	NodeTypeEntityType NodeType = "EntityType"
	NodeTypeEvidence   NodeType = "Evidence"
)

// DomainFeedback is the well-known domain slug for user feedback nodes.
const DomainFeedback = "feedback"

// PropProjectID is the property key for the project a node belongs to.
const PropProjectID = "project_id"

// ConceptStatus represents the lifecycle state of a concept.
type ConceptStatus string

const (
	ConceptStatusCertified ConceptStatus = "Certified"
	ConceptStatusDraft     ConceptStatus = "Draft"
)

// Node is a vertex in the knowledge graph. Every entity (concept, person, class)
// is a node. Properties is an open key-value map whose keys depend on node type
// and the active direction.
type Node struct {
	// Slug is the URL-safe identifier (e.g., "customer-churn-rate").
	Slug string `json:"slug"`

	// Type distinguishes concepts, facts, documents, classes, and people.
	Type NodeType `json:"type"`

	// Properties is an open key-value map. Core keys for concepts:
	// name, definition, qualifiedName, domain, owner, status, score, freshness.
	// Additional keys depend on node type and direction context.
	Properties map[string]any `json:"properties"`
}

// Name returns the "name" property as a string, or the slug if unset.
func (n *Node) Name() string {
	if v, ok := n.Properties["name"].(string); ok {
		return v
	}
	return n.Slug
}
