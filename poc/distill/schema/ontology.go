package schema

import (
	"fmt"
	"strings"
)

const (
	FieldName       = "name"
	FieldDefinition = "definition"
	FieldAliases    = "aliases"
	FieldDomain     = "domain"
	FieldTags       = "tags"
)

// EntityTypeDef defines an entity type.
// Maps to owl:Class in the OWL/SHACL Turtle export.
type EntityTypeDef struct {
	Name       string `yaml:"name"`
	Definition string `yaml:"definition"`
}

// TraversalPath defines one step of a graph traversal in a skill.
// At serve time the graph API follows the edge from source nodes,
// collects target nodes, and stores them under Label.
type TraversalPath struct {
	EdgeType    string   `yaml:"edgeType"`              // edge type to follow (e.g. "usesColumn")
	Direction   string   `yaml:"direction"`             // "outgoing" or "incoming"
	TargetTypes []string `yaml:"targetTypes"`           // expected entity types at the other end
	Label       string   `yaml:"label"`                 // collector label (e.g. "columns", "tables")
	SourceLabel string   `yaml:"sourceLabel,omitempty"` // chain from nodes collected under this label; empty = entry entity
	Depth       int      `yaml:"depth"`                 // hops (usually 1)
}

// SkillDef defines a graph-aware retrieval plan bound to entity types.
// At serve time the graph API executes the traversal paths from a matched
// entity and assembles collected nodes into a structured context block.
// Maps to ce:Skill in the OWL/SHACL Turtle export.
type SkillDef struct {
	Name           string          `yaml:"name"`
	Description    string          `yaml:"description"`
	Trigger        string          `yaml:"trigger"`        // e.g. "text-to-sql", "exploration"
	EntryTypes     []string        `yaml:"entryTypes"`     // entity types that activate this skill (empty = all)
	TraversalPaths []TraversalPath `yaml:"traversalPaths"` // ordered graph traversal steps
	AssemblyRule   string          `yaml:"assemblyRule"`   // how to format results: "sql-context", "definition-bundle"
}

// EdgeTypeDef defines a relationship type between entity types.
// Maps to owl:ObjectProperty in the OWL/SHACL Turtle export.
type EdgeTypeDef struct {
	Name       string   `yaml:"name"`
	Definition string   `yaml:"definition"`
	FromTypes  []string `yaml:"from"` // entity types this edge can originate from (empty = any)
	ToTypes    []string `yaml:"to"`   // entity types this edge can point to (empty = any)
}

// Ontology defines entity types, edge types, skills, and metadata fields
// for a domain. Loaded from YAML files aligned with OWL/RDFS + SHACL.
// Export to standard Turtle with ToTurtle().
type Ontology struct {
	Prefixes        map[string]string `yaml:"@context,omitempty"`
	ID              string            `yaml:"id,omitempty"`
	Version         string            `yaml:"version,omitempty"`
	Name            string            `yaml:"name"`
	EntityTypes     []EntityTypeDef   `yaml:"entityTypes,omitempty"`
	EdgeTypes       []EdgeTypeDef     `yaml:"edgeTypes,omitempty"`
	Skills          []SkillDef        `yaml:"skills,omitempty"`
	MetadataFields  []MetadataField   `yaml:"metadataFields"`
	ExtractionRules string            `yaml:"extractionRules,omitempty"`
}

// Validate checks that the ontology has the minimum required fields.
func (o *Ontology) Validate() error {
	if o.Name == "" {
		return fmt.Errorf("name is required")
	}
	if len(o.MetadataFields) == 0 {
		return fmt.Errorf("at least one metadataField is required")
	}
	for _, et := range o.EdgeTypes {
		if et.Name == "" {
			return fmt.Errorf("edge type name is required")
		}
	}
	for _, sk := range o.Skills {
		if sk.Name == "" {
			return fmt.Errorf("skill name is required")
		}
		for _, tp := range sk.TraversalPaths {
			if tp.EdgeType == "" {
				return fmt.Errorf("skill %q: traversal path edgeType is required", sk.Name)
			}
			if tp.Label == "" {
				return fmt.Errorf("skill %q: traversal path label is required", sk.Name)
			}
			if tp.Direction != "outgoing" && tp.Direction != "incoming" {
				return fmt.Errorf("skill %q: traversal path direction must be \"outgoing\" or \"incoming\", got %q", sk.Name, tp.Direction)
			}
		}
	}
	return nil
}

// EntityTypeNames returns a comma-separated lowercase list of entity type names
// for use in prompts (e.g. "metrics, conditions, columns, tables").
func (o *Ontology) EntityTypeNames() string {
	if len(o.EntityTypes) == 0 {
		return "metrics, conditions, terms, concepts"
	}
	names := make([]string, len(o.EntityTypes))
	for i, t := range o.EntityTypes {
		names[i] = strings.ToLower(t.Name)
	}
	return strings.Join(names, ", ")
}

// AllEntityTypeNames returns all entity type names (used for edge type wildcard expansion).
func (o *Ontology) AllEntityTypeNames() []string {
	names := make([]string, len(o.EntityTypes))
	for i, t := range o.EntityTypes {
		names[i] = t.Name
	}
	return names
}

// PromptFieldList formats the ontology's metadata field definitions as a prompt fragment.
// When entity types are defined, an entityType instruction is prepended.
func (o *Ontology) PromptFieldList() string {
	s := PromptFieldListFrom(o.MetadataFields)
	if len(o.EntityTypes) > 0 {
		s = "- entityType: classify each entity as exactly one of: " + o.EntityTypeNames() + "\n" + s
	}
	return s
}

// JSONSchemaProperties builds the "properties" map for an LLM tool schema.
// When the ontology defines entity types, an "entityType" enum property is
// injected so the LLM classifies each extracted entity.
func (o *Ontology) JSONSchemaProperties() map[string]any {
	props := JSONSchemaPropertiesFrom(o.MetadataFields)
	if len(o.EntityTypes) > 0 {
		names := make([]any, len(o.EntityTypes))
		for i, t := range o.EntityTypes {
			names[i] = t.Name
		}
		props["entityType"] = map[string]any{
			"type": "string",
			"enum": names,
		}
	}
	return props
}

// EdgeTypeNames returns edge type names for use in prompt hints.
func (o *Ontology) EdgeTypeNames() []string {
	names := make([]string, len(o.EdgeTypes))
	for i, e := range o.EdgeTypes {
		names[i] = e.Name
	}
	return names
}

// EdgeJSONSchema returns the JSON schema for an extracted edge, including
// an enum of valid edge type names when edge types are defined.
func (o *Ontology) EdgeJSONSchema() map[string]any {
	props := map[string]any{
		"from": map[string]any{"type": "string"},
		"to":   map[string]any{"type": "string"},
	}
	if len(o.EdgeTypes) > 0 {
		names := make([]any, len(o.EdgeTypes))
		for i, e := range o.EdgeTypes {
			names[i] = e.Name
		}
		props["type"] = map[string]any{"type": "string", "enum": names}
	} else {
		props["type"] = map[string]any{"type": "string"}
	}
	return map[string]any{
		"type":       "object",
		"properties": props,
		"required":   []string{"from", "to", "type"},
	}
}

// CoreFieldNames returns names of all metadata fields except tags.
func (o *Ontology) CoreFieldNames() []string {
	return CoreFieldNamesFrom(o.MetadataFields)
}

// RequiredFieldNames returns names of required metadata fields.
// entityType is required when the ontology defines entity types.
func (o *Ontology) RequiredFieldNames() []string {
	names := RequiredFieldNamesFrom(o.MetadataFields)
	if len(o.EntityTypes) > 0 {
		names = append(names, "entityType")
	}
	return names
}

// HintFieldNames returns names of metadata fields marked as hint fields.
func (o *Ontology) HintFieldNames() []string {
	return HintFieldNamesFrom(o.MetadataFields)
}

// OutputConfig returns a serializable config the graph API uses to format
// search/traverse output per use case. This is the artifact from internal/schema
// that gets stored on the project record during ingest.
func (o *Ontology) OutputConfig() map[string]any {
	var entityTypes []string
	for _, et := range o.EntityTypes {
		entityTypes = append(entityTypes, et.Name)
	}
	var edgeTypes []string
	for _, et := range o.EdgeTypes {
		edgeTypes = append(edgeTypes, et.Name)
	}
	// contextFields: ordered list of fields to render in context output.
	// Each entry has "key" (property name) and "label" (display label).
	// This drives the formatted text output — nothing is hardcoded in the API.
	var contextFields []map[string]string
	for _, f := range o.MetadataFields {
		if f.Name == "" || f.Name == FieldName || f.Name == FieldAliases || f.Name == FieldTags {
			continue
		}
		label := strings.ToUpper(f.Name[:1]) + f.Name[1:]
		contextFields = append(contextFields, map[string]string{
			"key":   f.Name,
			"label": label,
		})
	}

	var skills []map[string]any
	for _, sk := range o.Skills {
		var paths []map[string]any
		for _, tp := range sk.TraversalPaths {
			p := map[string]any{
				"edgeType":    tp.EdgeType,
				"direction":   tp.Direction,
				"targetTypes": tp.TargetTypes,
				"label":       tp.Label,
				"depth":       tp.Depth,
			}
			if tp.SourceLabel != "" {
				p["sourceLabel"] = tp.SourceLabel
			}
			paths = append(paths, p)
		}
		skills = append(skills, map[string]any{
			"name":           sk.Name,
			"description":    sk.Description,
			"trigger":        sk.Trigger,
			"entryTypes":     sk.EntryTypes,
			"traversalPaths": paths,
			"assemblyRule":   sk.AssemblyRule,
		})
	}

	cfg := map[string]any{
		"name":           o.Name,
		"propertyFields": o.DynamicFieldNames(),
		"hintFields":     o.HintFieldNames(),
		"contextFields":  contextFields,
		"entityTypes":    entityTypes,
		"edgeTypes":      edgeTypes,
		"skills":         skills,
	}
	if o.ID != "" {
		cfg["id"] = o.ID
	}
	if o.Version != "" {
		cfg["version"] = o.Version
	}
	return cfg
}

// SkillsForEntityType returns all skills that apply to the given entity type.
func (o *Ontology) SkillsForEntityType(entityType string) []SkillDef {
	var matched []SkillDef
	for _, sk := range o.Skills {
		if len(sk.EntryTypes) == 0 {
			matched = append(matched, sk)
			continue
		}
		for _, et := range sk.EntryTypes {
			if strings.EqualFold(et, entityType) {
				matched = append(matched, sk)
				break
			}
		}
	}
	return matched
}

// DynamicFieldNames returns all metadata field names except the universal core
// (name, definition, aliases, domain, tags). These are the use-case-specific
// fields that go into Concept.Properties.
func (o *Ontology) DynamicFieldNames() []string {
	core := map[string]bool{FieldName: true, FieldDefinition: true, FieldAliases: true, FieldDomain: true, FieldTags: true}
	var names []string
	for _, f := range o.MetadataFields {
		if !core[f.Name] {
			names = append(names, f.Name)
		}
	}
	return names
}

// AnalyticsOntology and DefaultOntology are initialized from embedded YAML
// files in loader.go. See ontologies/*.yaml for the source definitions.
