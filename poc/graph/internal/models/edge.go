package models

// EdgeType identifies the kind of relationship between two nodes.
type EdgeType = string

const (
	EdgeTypeRelated             EdgeType = "related"
	EdgeTypeRelatedTo           EdgeType = "relatedTo"
	EdgeTypeSourceDocument      EdgeType = "sourceDocument"
	EdgeTypeHasFact             EdgeType = "hasFact"
	EdgeTypeSemanticallySimilar EdgeType = "semanticallySimilar"
	EdgeTypeGroupedUnder        EdgeType = "groupedUnder"
	EdgeTypePartOf              EdgeType = "partOf"
	EdgeTypeVersionOf           EdgeType = "versionOf"
	EdgeTypeCreatedBy           EdgeType = "createdBy"
	EdgeTypeAssociatedWith      EdgeType = "associatedWith"
	EdgeTypeInfluences          EdgeType = "influences"
	EdgeTypePrecedes            EdgeType = "precedes"
	EdgeTypeDerivedFrom         EdgeType = "derivedFrom"
	EdgeTypeLocatedIn           EdgeType = "locatedIn"
	EdgeTypeInstanceOf          EdgeType = "instanceOf"
	EdgeTypeFeedbackOn          EdgeType = "feedbackOn"
	EdgeTypeIsA                 EdgeType = "isA"
	EdgeTypeHasEvidence         EdgeType = "hasEvidence"
	EdgeTypeEvidenceFrom        EdgeType = "evidenceFrom"
	EdgeTypeMemberOf            EdgeType = "memberOf"
	EdgeTypeNone                EdgeType = "none"
)

// ClassEdgeRule defines a directed relationship between entity classes.
type ClassEdgeRule struct {
	FromClass string `json:"from_class"`
	ToClass   string `json:"to_class"`
	EdgeType  string `json:"edge_type"`
	Label     string `json:"label,omitempty"`
}

// Edge is a typed, directed connection between two nodes in the knowledge graph.
type Edge struct {
	From       string         `json:"from"`
	To         string         `json:"to"`
	Type       string         `json:"type"`
	Properties map[string]any `json:"properties,omitempty"`
}
