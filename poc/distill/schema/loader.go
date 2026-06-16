package schema

import (
	"embed"
	"fmt"
	"os"

	"gopkg.in/yaml.v3"
)

//go:embed ontologies/*.yaml
var embeddedOntologies embed.FS

// LoadOntologyBytes parses a YAML ontology definition from raw bytes.
func LoadOntologyBytes(data []byte) (*Ontology, error) {
	var ont Ontology
	if err := yaml.Unmarshal(data, &ont); err != nil {
		return nil, fmt.Errorf("parse ontology YAML: %w", err)
	}
	if err := ont.Validate(); err != nil {
		return nil, fmt.Errorf("invalid ontology: %w", err)
	}
	return &ont, nil
}

// LoadOntologyFile reads and parses a YAML ontology definition from a file path.
func LoadOntologyFile(path string) (*Ontology, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read ontology file: %w", err)
	}
	return LoadOntologyBytes(data)
}

// LoadBuiltinOntology loads a built-in ontology by name from embedded YAML files.
// Valid names: "analytics-agent", "default".
func LoadBuiltinOntology(name string) (*Ontology, error) {
	data, err := embeddedOntologies.ReadFile("ontologies/" + name + ".yaml")
	if err != nil {
		return nil, fmt.Errorf("builtin ontology %q: %w", name, err)
	}
	return LoadOntologyBytes(data)
}

// ListBuiltinOntologies returns the names of all embedded ontology files.
func ListBuiltinOntologies() ([]string, error) {
	entries, err := embeddedOntologies.ReadDir("ontologies")
	if err != nil {
		return nil, err
	}
	var names []string
	for _, e := range entries {
		n := e.Name()
		if len(n) > 5 && n[len(n)-5:] == ".yaml" {
			names = append(names, n[:len(n)-5])
		}
	}
	return names, nil
}

var (
	// AnalyticsOntology is the out-of-the-box ontology for analytics agents.
	AnalyticsOntology *Ontology

	// DefaultOntology is the generic enterprise context overlay (formerly "context").
	DefaultOntology *Ontology
)

func init() {
	var err error
	AnalyticsOntology, err = LoadBuiltinOntology("analytics-agent")
	if err != nil {
		panic("load analytics-agent ontology: " + err.Error())
	}
	DefaultOntology, err = LoadBuiltinOntology("default")
	if err != nil {
		panic("load default ontology: " + err.Error())
	}
}
