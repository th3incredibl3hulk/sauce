package frontmatter

import (
	"errors"
	"strings"
	"testing"
)

func TestParse_NoFrontmatter(t *testing.T) {
	t.Parallel()
	in := "Just a body, no fences here.\n"
	fm, body, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if fm.Title != "" || fm.Type != "" || len(fm.Aliases) != 0 || len(fm.Extra) != 0 {
		t.Errorf("expected zero Frontmatter, got %+v", fm)
	}
	if body != in {
		t.Errorf("body: got %q, want full input %q", body, in)
	}
}

func TestParse_HappyPath(t *testing.T) {
	t.Parallel()
	in := "---\n" +
		"title: Hello\n" +
		"type: ce:Bookmark\n" +
		"aliases:\n  - alpha\n  - beta\n" +
		"tags:\n  - one\n" +
		"---\n" +
		"This is the body.\n"

	fm, body, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if fm.Title != "Hello" {
		t.Errorf("Title: got %q, want Hello", fm.Title)
	}
	if fm.Type != "ce:Bookmark" {
		t.Errorf("Type: got %q, want ce:Bookmark", fm.Type)
	}
	if len(fm.Aliases) != 2 || fm.Aliases[0] != "alpha" || fm.Aliases[1] != "beta" {
		t.Errorf("Aliases: got %v, want [alpha beta]", fm.Aliases)
	}
	if _, ok := fm.Extra["tags"]; !ok {
		t.Errorf("Extra missing 'tags' key: %v", fm.Extra)
	}
	// Promoted keys should NOT appear in Extra (they're typed fields).
	for _, promoted := range []string{"title", "type", "aliases"} {
		if _, ok := fm.Extra[promoted]; ok {
			t.Errorf("Extra leaked promoted key %q: %v", promoted, fm.Extra)
		}
	}
	if !strings.Contains(body, "This is the body.") {
		t.Errorf("body: got %q, want it to contain post-fence content", body)
	}
	if strings.Contains(body, "title: Hello") {
		t.Errorf("body leaked frontmatter content: %q", body)
	}
}

func TestParse_UnterminatedFence(t *testing.T) {
	t.Parallel()
	in := "---\ntitle: ok\nno closing fence here\n"
	_, _, err := Parse(in)
	if !errors.Is(err, ErrUnterminated) {
		t.Fatalf("err: got %v, want ErrUnterminated", err)
	}
}

func TestParse_MalformedYAML(t *testing.T) {
	t.Parallel()
	in := "---\ntitle: ok\n  bad: : :\n---\nbody\n"
	_, _, err := Parse(in)
	if !errors.Is(err, ErrMalformedYAML) {
		t.Fatalf("err: got %v, want ErrMalformedYAML", err)
	}
}

// A bare "---" on a non-leading line must NOT be treated as a fence — the
// opening fence is only recognized at position 0.
func TestParse_FenceMustBeAtStart(t *testing.T) {
	t.Parallel()
	in := "Some prose first.\n---\ntitle: nope\n---\nmore body\n"
	fm, body, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if fm.Title != "" {
		t.Errorf("Title: got %q, want empty (fence not at start, must be ignored)", fm.Title)
	}
	if body != in {
		t.Errorf("body: got %q, want full input", body)
	}
}

// A frontmatter-only document (no content after the closing fence) is
// well-formed; body must be the empty string, not an error.
func TestParse_OnlyFrontmatterNoBody(t *testing.T) {
	t.Parallel()
	in := "---\ntitle: just-meta\n---\n"
	fm, body, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if fm.Title != "just-meta" {
		t.Errorf("Title: got %q, want just-meta", fm.Title)
	}
	if body != "" {
		t.Errorf("body: got %q, want empty string", body)
	}
}

// Closing fence with no trailing newline (EOF immediately after "---") must
// still be recognized. Mutation guard around the lineEnd/EOF branch in
// the close-fence search loop.
func TestParse_ClosingFenceAtEOF(t *testing.T) {
	t.Parallel()
	in := "---\ntitle: ok\n---"
	fm, body, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if fm.Title != "ok" {
		t.Errorf("Title: got %q, want ok", fm.Title)
	}
	if body != "" {
		t.Errorf("body: got %q, want empty", body)
	}
}

// Empty frontmatter block (---\n---\n) must return ErrMalformedFrontmatter.
// A frontmatter fence with no content is almost certainly a mistake; callers
// who want no metadata should omit the fences entirely.
func TestParse_EmptyFrontmatter(t *testing.T) {
	t.Parallel()
	in := "---\n---\nbody\n"
	_, _, err := Parse(in)
	if !errors.Is(err, ErrMalformedFrontmatter) {
		t.Fatalf("err: got %v, want ErrMalformedFrontmatter", err)
	}
}

// ---------- YAML alias bomb protection ----------

func TestParse_YAMLAliasBomb_Rejected(t *testing.T) {
	t.Parallel()
	// Build a YAML doc with >1000 alias references.
	// We use a sequence at the top level so the document is valid YAML.
	var sb strings.Builder
	sb.WriteString("---\ntitle: bomb\nextra:\n  - &a val\n")
	// Reference &a 1001 times to exceed the maxYAMLAliases budget.
	for i := 0; i < 1001; i++ {
		sb.WriteString("  - *a\n")
	}
	sb.WriteString("---\nbody\n")
	_, _, err := Parse(sb.String())
	if !errors.Is(err, ErrYAMLBudgetExceeded) {
		t.Fatalf("err: got %v, want ErrYAMLBudgetExceeded (alias bomb)", err)
	}
}

func TestParse_YAMLAliasValid_Passes(t *testing.T) {
	t.Parallel()
	// A small number of anchors/aliases is fine.
	in := "---\ntitle: ok\ntype: ce:Note\n---\nbody\n"
	fm, _, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if fm.Title != "ok" {
		t.Errorf("Title: got %q, want ok", fm.Title)
	}
}

func TestParse_YAMLAnchoredBounded_Passes(t *testing.T) {
	t.Parallel()
	// A few anchor/alias uses are fine (below budget).
	in := "---\ntitle: Anchored\nanchor: &a hello\nref: *a\n---\nbody\n"
	_, _, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse: %v (bounded anchor/alias should pass)", err)
	}
}

// ---------- Field type validation ----------

func TestParse_TitleNotString_Rejected(t *testing.T) {
	t.Parallel()
	in := "---\ntitle: 123\n---\nbody\n"
	_, _, err := Parse(in)
	if !errors.Is(err, ErrMalformedFrontmatter) {
		t.Fatalf("err: got %v, want ErrMalformedFrontmatter (title: 123)", err)
	}
}

func TestParse_TypeNotString_Rejected(t *testing.T) {
	t.Parallel()
	in := "---\ntitle: ok\ntype: 42\n---\nbody\n"
	_, _, err := Parse(in)
	if !errors.Is(err, ErrMalformedFrontmatter) {
		t.Fatalf("err: got %v, want ErrMalformedFrontmatter (type: 42)", err)
	}
}

func TestParse_AliasesNotList_Rejected(t *testing.T) {
	t.Parallel()
	in := "---\ntitle: ok\naliases: alpha\n---\nbody\n"
	_, _, err := Parse(in)
	if !errors.Is(err, ErrMalformedFrontmatter) {
		t.Fatalf("err: got %v, want ErrMalformedFrontmatter (aliases: scalar)", err)
	}
}

// ---------- CRLF and BOM lenient parsing ----------

func TestParse_BOMPrefixed_Parses(t *testing.T) {
	t.Parallel()
	// UTF-8 BOM + normal frontmatter.
	in := "\xef\xbb\xbf---\ntitle: BOM test\ntype: ce:Note\n---\nbody here\n"
	fm, body, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse with BOM: %v", err)
	}
	if fm.Title != "BOM test" {
		t.Errorf("Title: got %q, want BOM test", fm.Title)
	}
	if !strings.Contains(body, "body here") {
		t.Errorf("body: got %q, want it to contain 'body here'", body)
	}
}

func TestParse_CRLFFrontmatter_Parses(t *testing.T) {
	t.Parallel()
	// CRLF line endings inside the frontmatter block.
	in := "---\r\ntitle: CRLF test\r\ntype: ce:Note\r\n---\r\nbody here\n"
	fm, body, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse with CRLF: %v", err)
	}
	if fm.Title != "CRLF test" {
		t.Errorf("Title: got %q, want CRLF test", fm.Title)
	}
	if !strings.Contains(body, "body here") {
		t.Errorf("body: got %q, want it to contain 'body here'", body)
	}
}

func TestParse_CRLFBody_Verbatim(t *testing.T) {
	t.Parallel()
	// CRLF in the body must be passed through verbatim.
	in := "---\ntitle: crlfbody\n---\nline1\r\nline2\r\n"
	fm, body, err := Parse(in)
	if err != nil {
		t.Fatalf("Parse: %v", err)
	}
	if fm.Title != "crlfbody" {
		t.Errorf("Title: got %q, want crlfbody", fm.Title)
	}
	if !strings.Contains(body, "\r\n") {
		t.Errorf("body CRLF stripped: got %q", body)
	}
}
