package graph

import (
	"testing"

	"github.com/collibra/distill/extract"
)

func TestMakeSlug(t *testing.T) {
	tests := []struct {
		input string
		want  string
	}{
		{"Monthly Recurring Revenue", "monthly-recurring-revenue"},
		{"customer_segment", "customersegment"},
		{"Hello/World", "hello-world"},
		{"  spaces  ", "spaces"},
		{"UPPER CASE", "upper-case"},
		{"special!@#chars", "specialchars"},
		{"multiple---dashes", "multiple-dashes"},
	}
	for _, tt := range tests {
		got := makeSlug(tt.input)
		if got != tt.want {
			t.Errorf("makeSlug(%q) = %q, want %q", tt.input, got, tt.want)
		}
	}
}

func TestMakeSlug_Truncation(t *testing.T) {
	long := ""
	for i := 0; i < 100; i++ {
		long += "a"
	}
	got := makeSlug(long)
	if len(got) > 80 {
		t.Errorf("slug should be truncated to 80, got len=%d", len(got))
	}
}

func TestMakeSlugLong(t *testing.T) {
	long := ""
	for i := 0; i < 250; i++ {
		long += "b"
	}
	got := makeSlugLong(long)
	if len(got) > 200 {
		t.Errorf("long slug should be truncated to 200, got len=%d", len(got))
	}
}

func TestFormatPropertyValue(t *testing.T) {
	tests := []struct {
		input any
		want  string
	}{
		{"hello", "hello"},
		{[]string{"a", "b"}, "a, b"},
		{[]any{"x", "y"}, "x, y"},
		{42, "42"},
	}
	for _, tt := range tests {
		got := formatPropertyValue(tt.input)
		if got != tt.want {
			t.Errorf("formatPropertyValue(%v) = %q, want %q", tt.input, got, tt.want)
		}
	}
}

func TestFormatEvidence(t *testing.T) {
	c := extract.Concept{
		Name:       "test",
		Definition: "A test entity",
		Aliases:    extract.FlexStrings{"t", "tst"},
		Properties: map[string]any{"formula": "x + y"},
	}
	got := formatEvidence(c)
	if got == "" {
		t.Fatal("empty evidence")
	}
	if !containsStr(got, "A test entity") {
		t.Error("missing definition")
	}
	if !containsStr(got, "Formula: x + y") {
		t.Error("missing formula property")
	}
	if !containsStr(got, "Aliases: t, tst") {
		t.Error("missing aliases")
	}
}

func TestFormatEvidence_EmptyDefinition(t *testing.T) {
	c := extract.Concept{
		Name:       "test",
		Properties: map[string]any{"columns": "t.col"},
	}
	got := formatEvidence(c)
	if !containsStr(got, "Columns: t.col") {
		t.Errorf("got %q", got)
	}
}

func TestToStringSlice(t *testing.T) {
	got := toStringSlice([]any{"a", "b"})
	if len(got) != 2 || got[0] != "a" {
		t.Errorf("got %v", got)
	}

	got = toStringSlice([]string{"x"})
	if len(got) != 1 || got[0] != "x" {
		t.Errorf("got %v", got)
	}

	got = toStringSlice(42)
	if got != nil {
		t.Errorf("expected nil, got %v", got)
	}
}

func containsStr(s, substr string) bool {
	for i := 0; i <= len(s)-len(substr); i++ {
		if s[i:i+len(substr)] == substr {
			return true
		}
	}
	return false
}
