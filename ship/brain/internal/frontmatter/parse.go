// Package frontmatter parses YAML frontmatter blocks from markdown documents.
//
// A frontmatter block is delimited by lines containing exactly "---" at the
// start of the document. Anything between the opening and closing fences is
// parsed as YAML; everything after the closing fence is the document body.
//
// The package is intentionally minimal: it does NOT understand markdown,
// wikilinks, or embedded HTML. It only extracts the frontmatter map and
// returns the remaining body verbatim.
package frontmatter

import (
	"errors"
	"strings"

	"gopkg.in/yaml.v3"
)

// Frontmatter is the parsed YAML map. Keys with well-known semantics
// (title, type, aliases) are surfaced as typed fields; unknown keys are
// preserved in Extra so callers can persist arbitrary metadata into the
// notes.frontmatter JSONB column.
type Frontmatter struct {
	Title   string
	Type    string
	Aliases []string
	// Extra holds keys that aren't promoted to a typed field. It MUST be
	// JSON-serializable so the handler can write it straight into the
	// notes.frontmatter JSONB column.
	Extra map[string]any
}

// ErrUnterminated is returned when an opening "---" fence has no matching
// closing fence within the input.
var ErrUnterminated = errors.New("frontmatter: opening fence has no closing ---")

// ErrMalformedYAML is returned when the content between the fences is not
// parseable as YAML.
var ErrMalformedYAML = errors.New("frontmatter: malformed YAML")

// ErrMalformedFrontmatter is returned for structurally invalid frontmatter
// that parses as valid YAML but violates field-shape expectations (e.g.,
// title: 123, aliases: "scalar") or when the frontmatter block is empty.
var ErrMalformedFrontmatter = errors.New("frontmatter: malformed frontmatter")

// ErrYAMLBudgetExceeded is returned when the YAML document exceeds the
// alias-reference or depth budget. This prevents YAML alias bomb attacks.
var ErrYAMLBudgetExceeded = errors.New("frontmatter: YAML alias/depth budget exceeded")

const (
	maxYAMLAliases = 1000
	maxYAMLDepth   = 100
)

// validateNodeBudget walks a yaml.Node tree counting alias references and
// depth. Returns ErrYAMLBudgetExceeded if either threshold is crossed.
func validateNodeBudget(n *yaml.Node, maxAliases, maxDepth int) error {
	return walkNode(n, maxAliases, maxDepth, 0, &[1]int{})
}

func walkNode(n *yaml.Node, maxAliases, maxDepth, depth int, aliasCount *[1]int) error {
	if depth > maxDepth {
		return ErrYAMLBudgetExceeded
	}
	if n.Kind == yaml.AliasNode {
		aliasCount[0]++
		if aliasCount[0] > maxAliases {
			return ErrYAMLBudgetExceeded
		}
		return nil
	}
	for _, child := range n.Content {
		if err := walkNode(child, maxAliases, maxDepth, depth+1, aliasCount); err != nil {
			return err
		}
	}
	return nil
}

// Parse splits raw into a Frontmatter and a body string. When raw has no
// leading frontmatter fence, Parse returns the zero Frontmatter and the full
// raw input as body. When the opening fence is present but the closing fence
// is missing, Parse returns ErrUnterminated. Malformed YAML returns
// ErrMalformedYAML. An empty frontmatter block returns ErrMalformedFrontmatter.
//
// BOM and CRLF handling: a leading UTF-8 BOM is stripped before parsing.
// Inside the frontmatter block, \r\n line endings are normalized to \n.
// The body is returned verbatim (CRLF bytes in the body are preserved).
func Parse(raw string) (Frontmatter, string, error) {
	// Strip optional leading UTF-8 BOM (\xef\xbb\xbf).
	const bom = "\xef\xbb\xbf"
	raw = strings.TrimPrefix(raw, bom)

	// Opening fence must be the very first chars: "---\n" or "---\r\n".
	var afterFence string
	switch {
	case strings.HasPrefix(raw, "---\r\n"):
		afterFence = raw[5:]
	case strings.HasPrefix(raw, "---\n"):
		afterFence = raw[4:]
	default:
		return Frontmatter{}, raw, nil
	}

	rest := afterFence
	// Find a closing fence — a line that is exactly "---" followed by \n, \r\n, or EOF.
	closeIdx := -1
	closeEnd := -1
	for i := 0; i < len(rest); {
		// Find next newline.
		nl := strings.IndexByte(rest[i:], '\n')
		var line string
		var lineEnd int
		if nl < 0 {
			line = rest[i:]
			lineEnd = len(rest)
		} else {
			line = rest[i : i+nl]
			// Trim trailing \r for CRLF handling.
			line = strings.TrimSuffix(line, "\r")
			lineEnd = i + nl + 1
		}
		if line == "---" {
			closeIdx = i
			closeEnd = lineEnd
			break
		}
		if nl < 0 {
			break
		}
		i = lineEnd
	}
	if closeIdx < 0 {
		return Frontmatter{}, "", ErrUnterminated
	}
	yamlBlock := rest[:closeIdx]
	// Normalize CRLF within the frontmatter block only.
	yamlBlock = strings.ReplaceAll(yamlBlock, "\r\n", "\n")
	// Body bytes are returned verbatim.
	body := rest[closeEnd:]

	trimmed := strings.TrimSpace(yamlBlock)
	if trimmed == "" {
		return Frontmatter{}, "", ErrMalformedFrontmatter
	}

	// Decode through yaml.Node first to enforce alias/depth budget.
	var docNode yaml.Node
	if err := yaml.Unmarshal([]byte(yamlBlock), &docNode); err != nil {
		return Frontmatter{}, "", ErrMalformedYAML
	}
	if len(docNode.Content) > 0 {
		if err := validateNodeBudget(docNode.Content[0], maxYAMLAliases, maxYAMLDepth); err != nil {
			return Frontmatter{}, "", err
		}
	}

	rawMap := map[string]any{}
	if err := yaml.Unmarshal([]byte(yamlBlock), &rawMap); err != nil {
		return Frontmatter{}, "", ErrMalformedYAML
	}

	fm := Frontmatter{Extra: map[string]any{}}
	for k, v := range rawMap {
		switch k {
		case "title":
			s, ok := v.(string)
			if !ok {
				return Frontmatter{}, "", ErrMalformedFrontmatter
			}
			fm.Title = s
		case "type":
			s, ok := v.(string)
			if !ok {
				return Frontmatter{}, "", ErrMalformedFrontmatter
			}
			fm.Type = s
		case "aliases":
			seq, ok := v.([]any)
			if !ok {
				return Frontmatter{}, "", ErrMalformedFrontmatter
			}
			for _, item := range seq {
				s, ok := item.(string)
				if !ok {
					return Frontmatter{}, "", ErrMalformedFrontmatter
				}
				fm.Aliases = append(fm.Aliases, s)
			}
		default:
			fm.Extra[k] = v
		}
	}
	return fm, body, nil
}
