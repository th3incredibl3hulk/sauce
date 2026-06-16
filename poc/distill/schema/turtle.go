package schema

import (
	"fmt"
	"sort"
	"strings"
)

var defaultPrefixes = map[string]string{
	"ce":   "https://schema.collibra.com/ce/v1#",
	"owl":  "http://www.w3.org/2002/07/owl#",
	"rdf":  "http://www.w3.org/1999/02/22-rdf-syntax-ns#",
	"rdfs": "http://www.w3.org/2000/01/rdf-schema#",
	"sh":   "http://www.w3.org/ns/shacl#",
	"xsd":  "http://www.w3.org/2001/XMLSchema#",
	"skos": "http://www.w3.org/2004/02/skos/core#",
}

// ToTurtle serializes the ontology as an OWL/RDFS + SHACL Turtle document.
func (o *Ontology) ToTurtle() string {
	prefixes := o.Prefixes
	if len(prefixes) == 0 {
		prefixes = defaultPrefixes
	}

	var sb strings.Builder

	// Prefixes (sorted for deterministic output)
	prefixKeys := make([]string, 0, len(prefixes))
	for k := range prefixes {
		prefixKeys = append(prefixKeys, k)
	}
	sort.Strings(prefixKeys)
	for _, prefix := range prefixKeys {
		fmt.Fprintf(&sb, "@prefix %s: <%s> .\n", prefix, prefixes[prefix])
	}
	sb.WriteString("\n")

	// Ontology declaration
	if o.ID != "" {
		fmt.Fprintf(&sb, "<%s> a owl:Ontology ;\n", o.ID)
		fmt.Fprintf(&sb, "    rdfs:label %q ;\n", o.Name)
		if o.Version != "" {
			fmt.Fprintf(&sb, "    owl:versionInfo %q .\n", o.Version)
		} else {
			sb.WriteString("    .\n")
		}
		sb.WriteString("\n")
	}

	// Entity types → owl:Class
	if len(o.EntityTypes) > 0 {
		sb.WriteString("# Entity Types\n\n")
		for _, et := range o.EntityTypes {
			fmt.Fprintf(&sb, "ce:%s a owl:Class ;\n", et.Name)
			fmt.Fprintf(&sb, "    rdfs:label %q ;\n", et.Name)
			fmt.Fprintf(&sb, "    rdfs:comment %q .\n\n", et.Definition)
		}
	}

	// Edge types → owl:ObjectProperty
	if len(o.EdgeTypes) > 0 {
		sb.WriteString("# Edge Types\n\n")
		for _, et := range o.EdgeTypes {
			fmt.Fprintf(&sb, "ce:%s a owl:ObjectProperty ;\n", et.Name)
			fmt.Fprintf(&sb, "    rdfs:label %q ;\n", et.Name)
			fmt.Fprintf(&sb, "    rdfs:comment %q ;\n", et.Definition)
			if len(et.FromTypes) == 1 {
				fmt.Fprintf(&sb, "    rdfs:domain ce:%s ;\n", et.FromTypes[0])
			} else if len(et.FromTypes) > 1 {
				fmt.Fprintf(&sb, "    rdfs:domain [ a owl:Class ; owl:unionOf ( %s ) ] ;\n", ceList(et.FromTypes))
			}
			if len(et.ToTypes) == 1 {
				fmt.Fprintf(&sb, "    rdfs:range ce:%s .\n\n", et.ToTypes[0])
			} else if len(et.ToTypes) > 1 {
				fmt.Fprintf(&sb, "    rdfs:range [ a owl:Class ; owl:unionOf ( %s ) ] .\n\n", ceList(et.ToTypes))
			} else {
				sb.WriteString("    .\n\n")
			}
		}
	}

	// Metadata fields → SHACL NodeShape with PropertyShapes
	if len(o.MetadataFields) > 0 {
		sb.WriteString("# Metadata Fields (SHACL)\n\n")
		fmt.Fprintf(&sb, "ce:%sShape a sh:NodeShape ;\n", capitalize(o.Name))
		fmt.Fprintf(&sb, "    sh:targetClass ce:Entity ;\n")
		for i, f := range o.MetadataFields {
			last := i == len(o.MetadataFields)-1
			fmt.Fprintf(&sb, "    sh:property [\n")
			fmt.Fprintf(&sb, "        sh:path ce:%s ;\n", f.Name)
			if isList(f.Type) {
				fmt.Fprintf(&sb, "        sh:nodeKind sh:Literal ;\n")
			} else {
				fmt.Fprintf(&sb, "        sh:datatype %s ;\n", xsdType(f.Type))
			}
			if f.Required {
				fmt.Fprintf(&sb, "        sh:minCount 1 ;\n")
			}
			fmt.Fprintf(&sb, "        rdfs:comment %q ;\n", f.Description)
			if last {
				sb.WriteString("    ] .\n\n")
			} else {
				sb.WriteString("    ] ;\n")
			}
		}
	}

	// Skills → ce:Skill instances
	if len(o.Skills) > 0 {
		sb.WriteString("# Skills\n\n")
		for _, sk := range o.Skills {
			id := toCamelCase(sk.Name) + "Skill"
			fmt.Fprintf(&sb, "ce:%s a ce:Skill ;\n", id)
			fmt.Fprintf(&sb, "    rdfs:label %q ;\n", sk.Name)
			if sk.Description != "" {
				fmt.Fprintf(&sb, "    rdfs:comment %q ;\n", sk.Description)
			}
			fmt.Fprintf(&sb, "    ce:trigger %q ;\n", sk.Trigger)
			fmt.Fprintf(&sb, "    ce:assemblyRule %q ;\n", sk.AssemblyRule)
			if len(sk.EntryTypes) > 0 {
				for _, et := range sk.EntryTypes {
					fmt.Fprintf(&sb, "    ce:entryType ce:%s ;\n", et)
				}
			}
			if len(sk.TraversalPaths) == 0 {
				// Close the skill statement when there are no traversal paths.
				// Replace trailing ";\n" with ".\n".
				s := sb.String()
				if len(s) >= 2 && s[len(s)-2] == ';' {
					sb.Reset()
					sb.WriteString(s[:len(s)-2])
					sb.WriteString(".\n\n")
				} else {
					sb.WriteString("    .\n\n")
				}
			}
			for i, tp := range sk.TraversalPaths {
				last := i == len(sk.TraversalPaths)-1
				fmt.Fprintf(&sb, "    ce:hasTraversalPath [\n")
				fmt.Fprintf(&sb, "        ce:edgeType ce:%s ;\n", tp.EdgeType)
				fmt.Fprintf(&sb, "        ce:direction %q ;\n", tp.Direction)
				for _, tt := range tp.TargetTypes {
					fmt.Fprintf(&sb, "        ce:targetType ce:%s ;\n", tt)
				}
				fmt.Fprintf(&sb, "        ce:pathLabel %q ;\n", tp.Label)
				if tp.SourceLabel != "" {
					fmt.Fprintf(&sb, "        ce:sourceLabel %q ;\n", tp.SourceLabel)
				}
				fmt.Fprintf(&sb, "        ce:depth %d ;\n", tp.Depth)
				if last {
					sb.WriteString("    ] .\n\n")
				} else {
					sb.WriteString("    ] ;\n")
				}
			}
		}
	}

	return sb.String()
}

func ceList(types []string) string {
	parts := make([]string, len(types))
	for i, t := range types {
		parts[i] = "ce:" + t
	}
	return strings.Join(parts, " ")
}

func xsdType(fieldType string) string {
	switch fieldType {
	case "string":
		return "xsd:string"
	case "string[]":
		return "xsd:string"
	case "object":
		return "rdf:JSON"
	default:
		return "xsd:string"
	}
}

func isList(fieldType string) bool {
	return fieldType == "string[]"
}

func capitalize(s string) string {
	if s == "" {
		return s
	}
	return strings.ToUpper(s[:1]) + s[1:]
}

func toCamelCase(s string) string {
	parts := strings.Split(s, "-")
	for i := range parts {
		if len(parts[i]) > 0 {
			parts[i] = strings.ToUpper(parts[i][:1]) + parts[i][1:]
		}
	}
	result := strings.Join(parts, "")
	if len(result) > 0 {
		result = strings.ToLower(result[:1]) + result[1:]
	}
	return result
}
