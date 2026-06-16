package schema

import (
	"fmt"
	"strings"
)

// MetadataField defines a single property that can be extracted per entity.
// Maps to sh:PropertyShape in the OWL/SHACL Turtle export.
type MetadataField struct {
	Name        string `yaml:"name"`                  // JSON key and property name (e.g. "columns")
	Description string `yaml:"description"`           // what this field captures
	Type        string `yaml:"type"`                  // "string", "string[]", or "object"
	Required    bool   `yaml:"required"`              // must the LLM always emit this?
	PromptHint  string `yaml:"promptHint"`            // instruction shown to the LLM for this field
	HintField   bool   `yaml:"hintField,omitempty"`   // if true, included in assembled SQL/context hints
}

// PromptFieldListFrom formats the field definitions as a prompt fragment.
func PromptFieldListFrom(fields []MetadataField) string {
	var sb strings.Builder
	for _, f := range fields {
		if f.PromptHint != "" {
			fmt.Fprintf(&sb, "- %s\n", f.PromptHint)
		}
	}
	return sb.String()
}

// CoreFieldNamesFrom returns the names of fields always extracted (for brief generation).
func CoreFieldNamesFrom(fields []MetadataField) []string {
	var names []string
	for _, f := range fields {
		if f.Name != "tags" {
			names = append(names, f.Name)
		}
	}
	return names
}

// RequiredFieldNamesFrom returns names of required fields (for JSON schema).
func RequiredFieldNamesFrom(fields []MetadataField) []string {
	var names []string
	for _, f := range fields {
		if f.Required {
			names = append(names, f.Name)
		}
	}
	return names
}

// HintFieldNamesFrom returns names of fields marked as hint fields.
func HintFieldNamesFrom(fields []MetadataField) []string {
	var names []string
	for _, f := range fields {
		if f.HintField {
			names = append(names, f.Name)
		}
	}
	return names
}

// JSONSchemaPropertiesFrom builds the "properties" map for an LLM tool schema,
// derived from the given fields so it never drifts.
func JSONSchemaPropertiesFrom(fields []MetadataField) map[string]any {
	strArray := map[string]any{"type": "array", "items": map[string]any{"type": "string"}}
	props := map[string]any{}
	for _, f := range fields {
		switch f.Type {
		case "string":
			props[f.Name] = map[string]any{"type": "string"}
		case "string[]":
			props[f.Name] = strArray
		case "object":
			props[f.Name] = map[string]any{"type": "object"}
		}
	}
	return props
}
