package schema

import (
	"os"
	"testing"
)

func TestDefaultOntology_EntityTypeNames(t *testing.T) {
	got := DefaultOntology.EntityTypeNames()
	if got != "metrics, conditions, terms, concepts" {
		t.Errorf("got %q", got)
	}
}

func TestAnalyticsOntology_EntityTypeNames(t *testing.T) {
	got := AnalyticsOntology.EntityTypeNames()
	if got == "" {
		t.Fatal("empty")
	}
	for _, want := range []string{"metric", "column", "table", "condition"} {
		if !containsStr(got, want) {
			t.Errorf("missing %q in %q", want, got)
		}
	}
}

func TestAnalyticsOntology_CoreFieldNames(t *testing.T) {
	names := AnalyticsOntology.CoreFieldNames()
	has := map[string]bool{}
	for _, n := range names {
		has[n] = true
	}
	for _, want := range []string{"name", "definition", "aliases", "domain", "columns", "formula"} {
		if !has[want] {
			t.Errorf("missing %q", want)
		}
	}
	if has["tags"] {
		t.Error("tags should be excluded from core fields")
	}
}

func TestAnalyticsOntology_RequiredFieldNames(t *testing.T) {
	names := AnalyticsOntology.RequiredFieldNames()
	has := map[string]bool{}
	for _, n := range names {
		has[n] = true
	}
	if !has["name"] || !has["definition"] || !has["aliases"] {
		t.Errorf("missing required fields: %v", names)
	}
	if has["formula"] || has["columns"] {
		t.Error("optional fields should not be required")
	}
}

func TestAnalyticsOntology_HintFieldNames(t *testing.T) {
	names := AnalyticsOntology.HintFieldNames()
	has := map[string]bool{}
	for _, n := range names {
		has[n] = true
	}
	for _, want := range []string{"columns", "formula", "filters", "thresholds", "tables"} {
		if !has[want] {
			t.Errorf("missing hint field %q", want)
		}
	}
}

func TestAnalyticsOntology_DynamicFieldNames(t *testing.T) {
	names := AnalyticsOntology.DynamicFieldNames()
	has := map[string]bool{}
	for _, n := range names {
		has[n] = true
	}
	if has["name"] || has["definition"] || has["aliases"] || has["domain"] || has["tags"] {
		t.Errorf("core fields should not be in dynamic: %v", names)
	}
	if !has["formula"] || !has["columns"] {
		t.Errorf("dynamic fields should include ontology-specific: %v", names)
	}
}

func TestJSONSchemaPropertiesFrom(t *testing.T) {
	props := AnalyticsOntology.JSONSchemaProperties()
	if _, ok := props["name"]; !ok {
		t.Error("missing name")
	}
	if _, ok := props["aliases"]; !ok {
		t.Error("missing aliases")
	}
	nameType := props["name"].(map[string]any)["type"]
	if nameType != "string" {
		t.Errorf("name type = %v", nameType)
	}
}

func TestPromptFieldListFrom(t *testing.T) {
	got := AnalyticsOntology.PromptFieldList()
	if got == "" {
		t.Fatal("empty prompt field list")
	}
	if !containsStr(got, "name:") {
		t.Error("should contain name hint")
	}
	if !containsStr(got, "definition:") {
		t.Error("should contain definition hint")
	}
}

func TestAllEntityTypeNames(t *testing.T) {
	names := AnalyticsOntology.AllEntityTypeNames()
	if len(names) != len(AnalyticsOntology.EntityTypes) {
		t.Errorf("got %d names, want %d", len(names), len(AnalyticsOntology.EntityTypes))
	}
	if names[0] != "Metric" {
		t.Errorf("first type = %q, want Metric", names[0])
	}
}

func TestAnalyticsOntology_Skills(t *testing.T) {
	if len(AnalyticsOntology.Skills) == 0 {
		t.Fatal("analytics ontology should have at least one skill")
	}
	sk := AnalyticsOntology.Skills[0]
	if sk.Name != "text-to-sql" {
		t.Errorf("first skill name = %q, want text-to-sql", sk.Name)
	}
	if sk.Trigger != "text-to-sql" {
		t.Errorf("trigger = %q, want text-to-sql", sk.Trigger)
	}
	if sk.AssemblyRule != "sql-context" {
		t.Errorf("assemblyRule = %q, want sql-context", sk.AssemblyRule)
	}
	if len(sk.TraversalPaths) < 3 {
		t.Errorf("text-to-sql skill should have multiple traversal paths, got %d", len(sk.TraversalPaths))
	}
	if len(sk.EntryTypes) == 0 {
		t.Error("text-to-sql skill should be bound to entry types")
	}
	// Verify chaining: tables path should source from columns
	var tablesPath *TraversalPath
	for i := range sk.TraversalPaths {
		if sk.TraversalPaths[i].Label == "tables" {
			tablesPath = &sk.TraversalPaths[i]
			break
		}
	}
	if tablesPath == nil {
		t.Fatal("missing tables traversal path")
	}
	if tablesPath.SourceLabel != "columns" {
		t.Errorf("tables path sourceLabel = %q, want columns", tablesPath.SourceLabel)
	}
}

func TestSkillsForEntityType(t *testing.T) {
	matched := AnalyticsOntology.SkillsForEntityType("Metric")
	if len(matched) == 0 {
		t.Fatal("Metric should match text-to-sql skill")
	}
	if matched[0].Name != "text-to-sql" {
		t.Errorf("matched skill = %q, want text-to-sql", matched[0].Name)
	}

	noMatch := AnalyticsOntology.SkillsForEntityType("Term")
	if len(noMatch) != 0 {
		t.Errorf("Term should not match text-to-sql skill, got %d matches", len(noMatch))
	}
}

func TestSkillsForEntityType_CaseInsensitive(t *testing.T) {
	matched := AnalyticsOntology.SkillsForEntityType("metric")
	if len(matched) == 0 {
		t.Fatal("case-insensitive match should work")
	}
}

func TestSkillsForEntityType_WildcardSkill(t *testing.T) {
	ont := &Ontology{
		Skills: []SkillDef{
			{Name: "universal", EntryTypes: nil, TraversalPaths: []TraversalPath{
				{EdgeType: "relatedTo", Direction: "outgoing", Label: "related", Depth: 1},
			}},
		},
	}
	matched := ont.SkillsForEntityType("anything")
	if len(matched) != 1 || matched[0].Name != "universal" {
		t.Errorf("wildcard skill should match any entity type, got %v", matched)
	}
}

func TestOutputConfig_IncludesSkills(t *testing.T) {
	cfg := AnalyticsOntology.OutputConfig()
	skills, ok := cfg["skills"]
	if !ok {
		t.Fatal("OutputConfig should include skills")
	}
	skillSlice, ok := skills.([]map[string]any)
	if !ok {
		t.Fatalf("skills should be []map[string]any, got %T", skills)
	}
	if len(skillSlice) == 0 {
		t.Fatal("skills should not be empty")
	}
	sk := skillSlice[0]
	if sk["name"] != "text-to-sql" {
		t.Errorf("first skill name = %v, want text-to-sql", sk["name"])
	}
	if sk["trigger"] != "text-to-sql" {
		t.Errorf("trigger = %v, want text-to-sql", sk["trigger"])
	}
	if sk["assemblyRule"] != "sql-context" {
		t.Errorf("assemblyRule = %v, want sql-context", sk["assemblyRule"])
	}
	paths, ok := sk["traversalPaths"].([]map[string]any)
	if !ok {
		t.Fatalf("traversalPaths should be []map[string]any, got %T", sk["traversalPaths"])
	}
	if len(paths) < 3 {
		t.Errorf("should have multiple traversal paths, got %d", len(paths))
	}
	if paths[0]["edgeType"] != "usesColumn" {
		t.Errorf("first path edgeType = %v, want usesColumn", paths[0]["edgeType"])
	}
}

func TestDefaultOntology_NoSkills(t *testing.T) {
	cfg := DefaultOntology.OutputConfig()
	skills := cfg["skills"]
	if skills != nil {
		skillSlice, ok := skills.([]map[string]any)
		if ok && len(skillSlice) > 0 {
			t.Errorf("default ontology should have no skills, got %d", len(skillSlice))
		}
	}
}

func TestLoadBuiltinOntology(t *testing.T) {
	ont, err := LoadBuiltinOntology("analytics-agent")
	if err != nil {
		t.Fatal(err)
	}
	if ont.Name != "analytics-agent" {
		t.Errorf("name = %q", ont.Name)
	}
	if ont.ID == "" {
		t.Error("ID should be set")
	}
	if ont.Version == "" {
		t.Error("Version should be set")
	}
	if len(ont.Prefixes) == 0 {
		t.Error("Prefixes (@context) should be populated")
	}
	if _, ok := ont.Prefixes["ce"]; !ok {
		t.Error("ce prefix missing")
	}
}

func TestLoadBuiltinOntology_NotFound(t *testing.T) {
	_, err := LoadBuiltinOntology("nonexistent")
	if err == nil {
		t.Error("expected error for nonexistent ontology")
	}
}

func TestListBuiltinOntologies(t *testing.T) {
	names, err := ListBuiltinOntologies()
	if err != nil {
		t.Fatal(err)
	}
	has := map[string]bool{}
	for _, n := range names {
		has[n] = true
	}
	if !has["analytics-agent"] || !has["default"] {
		t.Errorf("expected analytics-agent and default, got %v", names)
	}
}

func TestToTurtle_ContainsOWLClasses(t *testing.T) {
	ttl := AnalyticsOntology.ToTurtle()
	if !containsStr(ttl, "owl:Ontology") {
		t.Error("missing owl:Ontology declaration")
	}
	if !containsStr(ttl, "ce:Metric a owl:Class") {
		t.Error("missing Metric class")
	}
	if !containsStr(ttl, "ce:usesColumn a owl:ObjectProperty") {
		t.Error("missing usesColumn property")
	}
	if !containsStr(ttl, "sh:NodeShape") {
		t.Error("missing SHACL shape")
	}
	if !containsStr(ttl, "ce:Skill") {
		t.Error("missing skill definition")
	}
}

func TestToTurtle_DefaultOntology(t *testing.T) {
	ttl := DefaultOntology.ToTurtle()
	if !containsStr(ttl, "owl:Ontology") {
		t.Error("missing owl:Ontology")
	}
	if !containsStr(ttl, "sh:path ce:name") {
		t.Error("missing name field shape")
	}
	if containsStr(ttl, "owl:Class") {
		t.Error("default ontology should have no entity type classes")
	}
}

func TestOntologyRoundTrip_YAML(t *testing.T) {
	data, err := embeddedOntologies.ReadFile("ontologies/analytics-agent.yaml")
	if err != nil {
		t.Fatal(err)
	}
	ont, err := LoadOntologyBytes(data)
	if err != nil {
		t.Fatal(err)
	}
	if len(ont.EntityTypes) != 9 {
		t.Errorf("entity types = %d, want 9", len(ont.EntityTypes))
	}
	if len(ont.EdgeTypes) != 10 {
		t.Errorf("edge types = %d, want 10", len(ont.EdgeTypes))
	}
	if len(ont.Skills) != 1 {
		t.Errorf("skills = %d, want 1", len(ont.Skills))
	}
	if ont.Skills[0].TraversalPaths[1].SourceLabel != "columns" {
		t.Errorf("tables path sourceLabel = %q, want columns", ont.Skills[0].TraversalPaths[1].SourceLabel)
	}
}

func TestLoadOntologyFile_CustomFile(t *testing.T) {
	yaml := `
name: test-ontology
version: "0.1.0"
entityTypes:
  - name: Widget
    definition: A test widget
edgeTypes:
  - name: partOf
    definition: This widget is part of this assembly
    from: [Widget]
    to: [Widget]
metadataFields:
  - name: name
    type: string
    required: true
    description: Widget name
    promptHint: "name: widget name"
`
	tmp := t.TempDir() + "/test.yaml"
	if err := writeTestFile(tmp, yaml); err != nil {
		t.Fatal(err)
	}
	ont, err := LoadOntologyFile(tmp)
	if err != nil {
		t.Fatal(err)
	}
	if ont.Name != "test-ontology" {
		t.Errorf("name = %q", ont.Name)
	}
	if len(ont.EntityTypes) != 1 || ont.EntityTypes[0].Name != "Widget" {
		t.Errorf("entity types: %v", ont.EntityTypes)
	}
	if len(ont.EdgeTypes) != 1 || ont.EdgeTypes[0].FromTypes[0] != "Widget" {
		t.Errorf("edge types: %v", ont.EdgeTypes)
	}
}

func TestValidate_MissingName(t *testing.T) {
	ont := &Ontology{
		MetadataFields: []MetadataField{{Name: "name", Type: "string", Required: true}},
	}
	if err := ont.Validate(); err == nil {
		t.Error("expected error for missing name")
	}
}

func TestValidate_MissingMetadataFields(t *testing.T) {
	ont := &Ontology{Name: "test"}
	if err := ont.Validate(); err == nil {
		t.Error("expected error for missing metadata fields")
	}
}

func TestValidate_BadSkill(t *testing.T) {
	ont := &Ontology{
		Name:           "test",
		MetadataFields: []MetadataField{{Name: "name", Type: "string"}},
		Skills: []SkillDef{{
			TraversalPaths: []TraversalPath{{EdgeType: "rel", Label: "items", Depth: 1}},
		}},
	}
	if err := ont.Validate(); err == nil {
		t.Error("expected error for skill with empty name")
	}
}

func TestValidate_BadTraversalPath(t *testing.T) {
	ont := &Ontology{
		Name:           "test",
		MetadataFields: []MetadataField{{Name: "name", Type: "string"}},
		Skills: []SkillDef{{
			Name:           "test-skill",
			TraversalPaths: []TraversalPath{{Direction: "outgoing", Depth: 1}},
		}},
	}
	if err := ont.Validate(); err == nil {
		t.Error("expected error for traversal path with empty edgeType")
	}
}

func TestValidate_BadTraversalDirection(t *testing.T) {
	ont := &Ontology{
		Name:           "test",
		MetadataFields: []MetadataField{{Name: "name", Type: "string"}},
		Skills: []SkillDef{{
			Name: "test-skill",
			TraversalPaths: []TraversalPath{{EdgeType: "relatedTo", Direction: "Outgoing", Label: "related", Depth: 1}},
		}},
	}
	if err := ont.Validate(); err == nil {
		t.Error("expected error for traversal path with invalid direction")
	}
}

func TestToTurtle_SkillWithNoTraversalPaths(t *testing.T) {
	ont := &Ontology{
		Name: "test",
		MetadataFields: []MetadataField{
			{Name: "name", Type: "string", Required: true, Description: "label"},
		},
		Skills: []SkillDef{{
			Name:         "empty-skill",
			Trigger:      "test",
			EntryTypes:   []string{"Widget"},
			AssemblyRule: "definition-bundle",
		}},
	}
	ttl := ont.ToTurtle()
	if !containsStr(ttl, "ce:emptySkillSkill a ce:Skill") {
		t.Error("missing skill declaration")
	}
	// Must end with "." not ";" — valid Turtle
	if containsStr(ttl, "ce:Widget ;\n\n") {
		t.Error("skill with no traversal paths should end with . not ;")
	}
}

func TestToTurtle_DeterministicPrefixOrder(t *testing.T) {
	ttl1 := AnalyticsOntology.ToTurtle()
	ttl2 := AnalyticsOntology.ToTurtle()
	if ttl1 != ttl2 {
		t.Error("Turtle output should be deterministic across calls")
	}
}

func TestToTurtle_ListFieldsUseNodeKind(t *testing.T) {
	ttl := AnalyticsOntology.ToTurtle()
	if !containsStr(ttl, "sh:nodeKind sh:Literal") {
		t.Error("string[] fields should use sh:nodeKind sh:Literal instead of sh:datatype")
	}
}

func TestToTurtle_ObjectFieldUsesRdfJSON(t *testing.T) {
	ttl := AnalyticsOntology.ToTurtle()
	if !containsStr(ttl, "rdf:JSON") {
		t.Error("object fields should use rdf:JSON datatype")
	}
}

func writeTestFile(path, content string) error {
	return os.WriteFile(path, []byte(content), 0644)
}

func containsStr(s, substr string) bool {
	for i := 0; i <= len(s)-len(substr); i++ {
		if s[i:i+len(substr)] == substr {
			return true
		}
	}
	return false
}
