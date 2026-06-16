package extract

import (
	"encoding/json"
	"testing"
)

func TestFlexStrings_Array(t *testing.T) {
	var fs FlexStrings
	if err := fs.UnmarshalJSON([]byte(`["a","b","c"]`)); err != nil {
		t.Fatal(err)
	}
	if len(fs) != 3 || fs[0] != "a" || fs[2] != "c" {
		t.Fatalf("got %v", fs)
	}
}

func TestFlexStrings_String(t *testing.T) {
	var fs FlexStrings
	if err := fs.UnmarshalJSON([]byte(`"single"`)); err != nil {
		t.Fatal(err)
	}
	if len(fs) != 1 || fs[0] != "single" {
		t.Fatalf("got %v", fs)
	}
}

func TestFlexStrings_EmptyString(t *testing.T) {
	var fs FlexStrings
	if err := fs.UnmarshalJSON([]byte(`""`)); err != nil {
		t.Fatal(err)
	}
	if len(fs) != 0 {
		t.Fatalf("expected empty, got %v", fs)
	}
}

func TestFlexStrings_Invalid(t *testing.T) {
	var fs FlexStrings
	if err := fs.UnmarshalJSON([]byte(`42`)); err == nil {
		t.Fatal("expected error for numeric input")
	}
	_ = fs
}

func TestConcept_UnmarshalJSON_CoreFields(t *testing.T) {
	raw := `{"name":"MRR","definition":"Monthly recurring revenue","domain":"billing","aliases":["monthly rev"],"formula":"SUM(amount)"}`
	var c Concept
	if err := json.Unmarshal([]byte(raw), &c); err != nil {
		t.Fatal(err)
	}
	if c.Name != "MRR" {
		t.Errorf("Name = %q", c.Name)
	}
	if c.Definition != "Monthly recurring revenue" {
		t.Errorf("Definition = %q", c.Definition)
	}
	if c.Domain != "billing" {
		t.Errorf("Domain = %q", c.Domain)
	}
	if len(c.Aliases) != 1 || c.Aliases[0] != "monthly rev" {
		t.Errorf("Aliases = %v", c.Aliases)
	}
	if c.PropString("formula") != "SUM(amount)" {
		t.Errorf("formula property = %q", c.PropString("formula"))
	}
}

func TestConcept_UnmarshalJSON_DynamicProperties(t *testing.T) {
	raw := `{"name":"x","definition":"d","columns":["a.b","c.d"],"thresholds":[">5"]}`
	var c Concept
	if err := json.Unmarshal([]byte(raw), &c); err != nil {
		t.Fatal(err)
	}
	cols := c.PropStringSlice("columns")
	if len(cols) != 2 || cols[0] != "a.b" {
		t.Errorf("columns = %v", cols)
	}
	thresh := c.PropStringSlice("thresholds")
	if len(thresh) != 1 || thresh[0] != ">5" {
		t.Errorf("thresholds = %v", thresh)
	}
}

func TestConcept_MarshalJSON_RoundTrip(t *testing.T) {
	c := Concept{
		Name:       "Churn Rate",
		Definition: "Rate of customer attrition",
		Domain:     "analytics",
		Aliases:    FlexStrings{"churn", "attrition rate"},
		Properties: map[string]any{"formula": "lost / total"},
		Tags:       map[string]any{"priority": "high"},
	}
	b, err := json.Marshal(c)
	if err != nil {
		t.Fatal(err)
	}
	var m map[string]any
	json.Unmarshal(b, &m)
	if m["name"] != "Churn Rate" {
		t.Errorf("name = %v", m["name"])
	}
	if m["formula"] != "lost / total" {
		t.Errorf("formula = %v", m["formula"])
	}
	if m["domain"] != "analytics" {
		t.Errorf("domain = %v", m["domain"])
	}
}

func TestConcept_PropStringSlice_SingleString(t *testing.T) {
	c := Concept{Properties: map[string]any{"tables": "users"}}
	got := c.PropStringSlice("tables")
	if len(got) != 1 || got[0] != "users" {
		t.Errorf("got %v", got)
	}
}

func TestConcept_PropStringSlice_Nil(t *testing.T) {
	c := Concept{}
	got := c.PropStringSlice("anything")
	if got != nil {
		t.Errorf("expected nil, got %v", got)
	}
}

func TestConcept_SortedPropertyKeys(t *testing.T) {
	c := Concept{Properties: map[string]any{"z": "1", "a": "2", "m": "3"}}
	keys := c.SortedPropertyKeys()
	if len(keys) != 3 || keys[0] != "a" || keys[1] != "m" || keys[2] != "z" {
		t.Errorf("got %v", keys)
	}
}

func TestBriefTagsToPromptTags(t *testing.T) {
	tags := []BriefTag{
		{Name: "severity", Description: "Issue severity", Type: "string"},
		{Name: "components", Description: "Affected components", Type: "string[]"},
	}
	got := briefTagsToPromptTags(tags)
	if len(got) != 2 {
		t.Fatalf("got %d tags", len(got))
	}
	if got[0].Name != "severity" || got[1].Type != "string[]" {
		t.Errorf("got %+v", got)
	}
}

func TestBriefTagsToPromptTags_Nil(t *testing.T) {
	got := briefTagsToPromptTags(nil)
	if got != nil {
		t.Errorf("expected nil, got %v", got)
	}
}
