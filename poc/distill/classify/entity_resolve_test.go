package classify

import (
	"testing"
)

func TestIsGarbageEntity(t *testing.T) {
	garbage := []struct {
		subject     string
		subjectType string
	}{
		{"/Users/leo/file.pdf", "Document"},
		{"./relative/path", "Document"},
		{"https://example.com/page", "URL"},
		{"user@example.com", "Person"},
		{"550e8400-e29b-41d4-a716-446655440000", "Thing"},
		{"12345", "Number"},
		{"$1,234.56", "Number"},
		{"2024-01-15", "Date"},
		{"a", "Thing"},
		{"x", "Thing"},
		{"", "Thing"},
		{"a{b}c[d]e<f>g", "Thing"}, // too many specials
		{"C:\\Users\\path\\file", "Document"},
	}
	for _, tc := range garbage {
		if !isGarbageEntity(tc.subject, tc.subjectType) {
			t.Errorf("expected garbage: %q (type %s)", tc.subject, tc.subjectType)
		}
	}

	valid := []struct {
		subject     string
		subjectType string
	}{
		{"Leonard Platzer", "Person"},
		{"Collibra", "Organization"},
		{"Context Engine", "Product"},
		{"API Gateway", "Technology"},
		{"Go", "Technology"},
		{"AI", "Technology"},
	}
	for _, tc := range valid {
		if isGarbageEntity(tc.subject, tc.subjectType) {
			t.Errorf("expected valid: %q (type %s)", tc.subject, tc.subjectType)
		}
	}
}

func TestNormalizeForMatching(t *testing.T) {
	tests := []struct {
		input string
		want  string
	}{
		{"Leonard Platzer", "leonard platzer"},
		{"Dr. Jane Smith", "jane smith"},
		{"  Mr.  John   Doe  Jr. ", "john doe"},
		{"Company's", "company"},
		{"Prof. Marie Curie PhD", "marie curie"},
	}
	for _, tc := range tests {
		got := normalizeForMatching(tc.input)
		if got != tc.want {
			t.Errorf("normalizeForMatching(%q) = %q, want %q", tc.input, got, tc.want)
		}
	}
}

func TestJaroWinkler(t *testing.T) {
	// Identical strings
	if jw := jaroWinkler("test", "test"); jw != 1.0 {
		t.Errorf("identical strings: got %f, want 1.0", jw)
	}
	// Completely different
	if jw := jaroWinkler("abc", "xyz"); jw > 0.1 {
		t.Errorf("completely different: got %f, want near 0", jw)
	}
	// Similar strings should score high
	if jw := jaroWinkler("leonard", "leonardo"); jw < 0.9 {
		t.Errorf("leonard/leonardo: got %f, want >= 0.9", jw)
	}
	// Empty strings
	if jw := jaroWinkler("", "test"); jw != 0.0 {
		t.Errorf("empty string: got %f, want 0.0", jw)
	}
}

func TestSubjectsSimilar(t *testing.T) {
	tests := []struct {
		a, b, typ string
		want      bool
	}{
		// Person name variants
		{"leonard platzer", "leo", "Person", true},
		{"leonard platzer", "leonard", "Person", true},
		{"john smith", "j. smith", "Person", true},
		// Different people
		{"leonard platzer", "jane smith", "Person", false},
		// Organization variants
		{"collibra", "collibra inc", "Organization", true},
		// Exact match
		{"same thing", "same thing", "Technology", true},
		// Single-token concepts must NOT swallow multi-token concepts
		{"data", "data slice", "Technology", false},
		{"collibra", "collibra navigation", "Product", false},
		// Non-person token subsets are distinct concepts, not duplicates
		{"machine learning", "machine learning operations", "Technology", false},
		{"access control", "role-based access control", "Technology", false},
		// Person token subset IS valid — same person, different name forms
		{"john smith", "john william smith", "Person", true},
	}
	for _, tc := range tests {
		got := subjectsSimilar(tc.a, tc.b, tc.typ)
		if got != tc.want {
			t.Errorf("subjectsSimilar(%q, %q, %q) = %v, want %v", tc.a, tc.b, tc.typ, got, tc.want)
		}
	}
}

func TestResolveEntities_MergesPersonVariants(t *testing.T) {
	facts := []ExtractedFact{
		{Fact: FactResult{Subject: "Leonard Platzer", SubjectType: "Person", Statement: "is PM"}},
		{Fact: FactResult{Subject: "Leo Platzer", SubjectType: "Person", Statement: "works at Collibra"}},
		{Fact: FactResult{Subject: "Leo", SubjectType: "Person", Statement: "built the CE"}},
		{Fact: FactResult{Subject: "Leonard Platzer", SubjectType: "Person", Statement: "leads Deasy"}},
	}

	resolved, stats := ResolveEntities(facts)

	if stats.GarbageDrops != 0 {
		t.Errorf("expected 0 garbage drops, got %d", stats.GarbageDrops)
	}
	if stats.OutputFacts != 4 {
		t.Errorf("expected 4 output facts, got %d", stats.OutputFacts)
	}

	// All facts should have the same subject
	subjects := map[string]bool{}
	for _, f := range resolved {
		subjects[f.Fact.Subject] = true
	}
	if len(subjects) != 1 {
		t.Errorf("expected 1 unique subject after resolution, got %d: %v", len(subjects), subjects)
	}
	// Should pick "Leonard Platzer" as canonical (most frequent + longest)
	for subj := range subjects {
		if subj != "Leonard Platzer" {
			t.Errorf("expected canonical name 'Leonard Platzer', got %q", subj)
		}
	}
}

func TestResolveEntities_FiltersGarbage(t *testing.T) {
	facts := []ExtractedFact{
		{Fact: FactResult{Subject: "Leonard Platzer", SubjectType: "Person", Statement: "is PM"}},
		{Fact: FactResult{Subject: "/Users/leo/doc.pdf", SubjectType: "Document", Statement: "exists"}},
		{Fact: FactResult{Subject: "user@example.com", SubjectType: "Person", Statement: "sent email"}},
		{Fact: FactResult{Subject: "Collibra", SubjectType: "Organization", Statement: "makes software"}},
	}

	resolved, stats := ResolveEntities(facts)

	if stats.GarbageDrops != 2 {
		t.Errorf("expected 2 garbage drops, got %d", stats.GarbageDrops)
	}
	if stats.OutputFacts != 2 {
		t.Errorf("expected 2 output facts, got %d", stats.OutputFacts)
	}

	for _, f := range resolved {
		if f.Fact.Subject == "/Users/leo/doc.pdf" || f.Fact.Subject == "user@example.com" {
			t.Errorf("garbage subject should have been filtered: %q", f.Fact.Subject)
		}
	}
}

func TestResolveEntities_DifferentTypesNotMerged(t *testing.T) {
	facts := []ExtractedFact{
		{Fact: FactResult{Subject: "Mercury", SubjectType: "Planet", Statement: "is a planet"}},
		{Fact: FactResult{Subject: "Mercury", SubjectType: "Element", Statement: "is a metal"}},
	}

	resolved, stats := ResolveEntities(facts)

	if stats.MergeGroups != 0 {
		t.Errorf("expected 0 merge groups (different types), got %d", stats.MergeGroups)
	}
	if len(resolved) != 2 {
		t.Errorf("expected 2 facts, got %d", len(resolved))
	}
}

func TestPickCanonical(t *testing.T) {
	// "Leonard Platzer" appears 3x, "Leo" appears 5x — but Leonard Platzer is longest among frequent
	nameFreqs := map[string]int{
		"Leonard Platzer": 3,
		"Leo":             5,
		"Leo Platzer":     2,
	}
	got := pickCanonical(nameFreqs)
	// "Leo" is most frequent. Among names with >=50% of max freq (>=2): "Leo"(5), "Leonard Platzer"(3), "Leo Platzer"(2)
	// Longest among those is "Leonard Platzer"
	if got != "Leonard Platzer" {
		t.Errorf("pickCanonical = %q, want 'Leonard Platzer'", got)
	}
}

func TestResolveEntities_DifferentPeopleSameFirstName(t *testing.T) {
	facts := []ExtractedFact{
		{Fact: FactResult{Subject: "Jeff Petersen", SubjectType: "person", Statement: "Jeff Petersen has the email jeff.petersen@pwc.com."}},
		{Fact: FactResult{Subject: "Jeff Petersen", SubjectType: "person", Statement: "Jeff Petersen works at PwC."}},
		{Fact: FactResult{Subject: "Jeff Koss", SubjectType: "person", Statement: "Jeff Koss sent an email from jeff.koss@collibra.com."}},
		{Fact: FactResult{Subject: "Jeff Koss", SubjectType: "person", Statement: "Jeff Koss works at Collibra."}},
		{Fact: FactResult{Subject: "Jeff", SubjectType: "person", Statement: "Jeff may assist in running the POC."}},
	}

	resolved, _ := ResolveEntities(facts)

	subjects := map[string]int{}
	for _, f := range resolved {
		subjects[f.Fact.Subject]++
	}
	// Jeff Petersen and Jeff Koss must remain separate — different emails, different orgs.
	if _, ok := subjects["Jeff Petersen"]; !ok {
		t.Errorf("expected 'Jeff Petersen' to survive resolution, got: %v", subjects)
	}
	if _, ok := subjects["Jeff Koss"]; !ok {
		t.Errorf("expected 'Jeff Koss' to survive resolution, got: %v", subjects)
	}
}

func TestEntityFingerprint_Contradicts(t *testing.T) {
	a := newEntityFingerprint()
	a.addFact("Email is jeff.petersen@pwc.com")

	b := newEntityFingerprint()
	b.addFact("Sent from jeff.koss@collibra.com")

	if !a.contradicts(b) {
		t.Error("different emails at different domains should contradict")
	}

	c := newEntityFingerprint()
	c.addFact("Uses jeff.p@pwc.com")

	if a.contradicts(c) {
		t.Error("different emails at same domain should NOT contradict")
	}

	d := newEntityFingerprint()
	if a.contradicts(d) {
		t.Error("empty fingerprint should never contradict")
	}
}

func TestTokenSubset(t *testing.T) {
	if !tokenSubset([]string{"leo"}, []string{"leo", "platzer"}) {
		t.Error("expected true: {leo} ⊂ {leo, platzer}")
	}
	if tokenSubset([]string{"leo", "smith"}, []string{"leo", "platzer"}) {
		t.Error("expected false: {leo, smith} ⊄ {leo, platzer}")
	}
	if tokenSubset([]string{}, []string{"leo"}) {
		t.Error("expected false: empty set is not a subset")
	}
}
