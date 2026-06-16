package assemble

import "testing"

func TestFormatBundles_Empty(t *testing.T) {
	got := FormatBundles(nil)
	if got != "No matching context found." {
		t.Errorf("got %q", got)
	}
}

func TestFormatBundles_Single(t *testing.T) {
	bundles := []ContextBundle{{
		Name:      "MRR",
		Domain:    "billing",
		SQLHint:   "Formula: SUM(amount)",
		Documents: []string{"MRR is calculated monthly."},
	}}
	got := FormatBundles(bundles)
	if got == "" {
		t.Fatal("empty output")
	}
	assertContains(t, got, "**MRR**")
	assertContains(t, got, "(billing)")
	assertContains(t, got, "Formula: SUM(amount)")
	assertContains(t, got, "MRR is calculated monthly.")
}

func TestFormatBundles_Multiple(t *testing.T) {
	bundles := []ContextBundle{
		{Name: "A", Definition: "first"},
		{Name: "B", Definition: "second"},
	}
	got := FormatBundles(bundles)
	assertContains(t, got, "**A**")
	assertContains(t, got, "---")
	assertContains(t, got, "**B**")
}

func TestFormatBundles_NoDomain(t *testing.T) {
	bundles := []ContextBundle{{Name: "X", SQLHint: "hint"}}
	got := FormatBundles(bundles)
	assertContains(t, got, "**X**\n")
	if contains(got, "(") {
		t.Errorf("should not have domain parens: %q", got)
	}
}

func TestFmStringSlice_Array(t *testing.T) {
	fm := map[string]any{"items": []any{"a", "b"}}
	got := fmStringSlice(fm, "items")
	if len(got) != 2 || got[0] != "a" {
		t.Errorf("got %v", got)
	}
}

func TestFmStringSlice_StringSlice(t *testing.T) {
	fm := map[string]any{"items": []string{"x", "y"}}
	got := fmStringSlice(fm, "items")
	if len(got) != 2 || got[0] != "x" {
		t.Errorf("got %v", got)
	}
}

func TestFmStringSlice_Missing(t *testing.T) {
	fm := map[string]any{}
	got := fmStringSlice(fm, "nope")
	if got != nil {
		t.Errorf("expected nil, got %v", got)
	}
}

func TestFmStringSlice_WrongType(t *testing.T) {
	fm := map[string]any{"items": 42}
	got := fmStringSlice(fm, "items")
	if got != nil {
		t.Errorf("expected nil, got %v", got)
	}
}

func assertContains(t *testing.T, s, substr string) {
	t.Helper()
	if !contains(s, substr) {
		t.Errorf("expected %q to contain %q", s, substr)
	}
}

func contains(s, substr string) bool {
	return len(s) >= len(substr) && (s == substr || len(substr) == 0 || findSubstring(s, substr))
}

func findSubstring(s, substr string) bool {
	for i := 0; i <= len(s)-len(substr); i++ {
		if s[i:i+len(substr)] == substr {
			return true
		}
	}
	return false
}
