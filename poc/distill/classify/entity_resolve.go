package classify

import (
	"math"
	"regexp"
	"sort"
	"strings"
	"unicode"
)

// FactResult is a single extracted fact (mirrored from parent ingest package to avoid circular import).
type FactResult struct {
	Statement        string
	Subject          string
	SubjectType      string
	Domain           string
	FactType         string
	Confidence       float32
	ExtractionMethod string
}

// ExtractedFact holds a single fact with its provenance, used between pipeline phases.
type ExtractedFact struct {
	Fact      FactResult
	DocPath   string
	ProjectID string
	ClusterID int
}

// ResolveStats tracks what the entity resolution phase did.
type ResolveStats struct {
	InputFacts   int
	GarbageDrops int
	MergeGroups  int
	TotalAliases int
	OutputFacts  int
}

type subjectKey struct {
	normalized  string
	subjectType string
}

// ResolveEntities performs entity resolution on extracted facts:
//  1. Garbage filtering — drop non-entity subjects (file paths, UUIDs, emails, etc.)
//  2. Fingerprinting — build a context fingerprint per subject from its facts (emails, orgs, domains)
//  3. Normalization & grouping — cluster subjects by name similarity + fingerprint compatibility
//  4. Canonical rewriting — pick best name per group, rewrite all facts to use it
func ResolveEntities(facts []ExtractedFact) ([]ExtractedFact, ResolveStats) {
	stats := ResolveStats{InputFacts: len(facts)}

	// Stage 1: garbage filter
	filtered := make([]ExtractedFact, 0, len(facts))
	for _, f := range facts {
		if isGarbageEntity(f.Fact.Subject, f.Fact.SubjectType) {
			stats.GarbageDrops++
			continue
		}
		filtered = append(filtered, f)
	}

	// Stage 2: build subject frequency map, collect names, and build fingerprints
	subjectFreqs := map[subjectKey]int{}
	origNames := map[subjectKey]map[string]int{}
	fingerprints := map[subjectKey]*entityFingerprint{}

	for _, f := range filtered {
		norm := normalizeForMatching(f.Fact.Subject)
		key := subjectKey{norm, f.Fact.SubjectType}
		subjectFreqs[key]++
		if origNames[key] == nil {
			origNames[key] = map[string]int{}
		}
		origNames[key][f.Fact.Subject]++
		if fingerprints[key] == nil {
			fingerprints[key] = newEntityFingerprint()
		}
		fingerprints[key].addFact(f.Fact.Statement)
	}

	// Build token-based index for blocking (avoid O(n²) all-pairs comparison)
	tokenIndex := map[string][]subjectKey{}
	for key := range subjectFreqs {
		for _, tok := range tokenize(key.normalized) {
			tokenIndex[tok] = append(tokenIndex[tok], key)
		}
	}

	// Union-find for grouping, with a merged fingerprint per group root.
	uf := newSubjectUnionFind()
	groupFP := map[subjectKey]*entityFingerprint{}
	for key := range subjectFreqs {
		uf.find(key)
		if fp := fingerprints[key]; fp != nil {
			groupFP[key] = fp.clone()
		} else {
			groupFP[key] = newEntityFingerprint()
		}
	}

	// mergeGroups unions two keys and merges their group fingerprints.
	// Returns false if the merged group would contain contradicting members.
	mergeGroups := func(a, b subjectKey) bool {
		ra := uf.find(a)
		rb := uf.find(b)
		if ra == rb {
			return true
		}
		fpA := groupFP[ra]
		fpB := groupFP[rb]
		if fpA != nil && fpB != nil && fpA.contradicts(fpB) {
			return false
		}
		uf.union(a, b)
		newRoot := uf.find(a)
		merged := newEntityFingerprint()
		if fpA != nil {
			merged.merge(fpA)
		}
		if fpB != nil {
			merged.merge(fpB)
		}
		groupFP[newRoot] = merged
		return true
	}

	// For each subject, find candidates that share at least one token AND same subjectType
	seen := map[[2]subjectKey]bool{}
	for key := range subjectFreqs {
		candidates := map[subjectKey]bool{}
		for _, tok := range tokenize(key.normalized) {
			for _, cand := range tokenIndex[tok] {
				if cand == key || cand.subjectType != key.subjectType {
					continue
				}
				candidates[cand] = true
			}
		}
		for cand := range candidates {
			pair := [2]subjectKey{key, cand}
			if key.normalized > cand.normalized {
				pair = [2]subjectKey{cand, key}
			}
			if seen[pair] {
				continue
			}
			seen[pair] = true
			if !subjectsSimilar(key.normalized, cand.normalized, key.subjectType) {
				continue
			}
			mergeGroups(key, cand)
		}
	}

	// Stage 3: build groups and pick canonical names
	groups := map[subjectKey][]subjectKey{}
	for key := range subjectFreqs {
		root := uf.find(key)
		groups[root] = append(groups[root], key)
	}

	rewriteMap := map[subjectKey]string{}
	for _, members := range groups {
		merged := map[string]int{}
		for _, m := range members {
			for name, count := range origNames[m] {
				merged[name] += count
			}
		}
		canonical := pickCanonical(merged)
		for _, m := range members {
			rewriteMap[m] = canonical
		}
		if len(members) > 1 {
			stats.MergeGroups++
			stats.TotalAliases += len(members)
		}
	}

	// Rewrite facts
	out := make([]ExtractedFact, 0, len(filtered))
	for _, f := range filtered {
		norm := normalizeForMatching(f.Fact.Subject)
		key := subjectKey{norm, f.Fact.SubjectType}
		if canon, ok := rewriteMap[key]; ok {
			f.Fact.Subject = canon
		}
		out = append(out, f)
	}

	stats.OutputFacts = len(out)
	return out, stats
}

func isGarbageEntity(subject, subjectType string) bool {
	s := strings.TrimSpace(subject)
	if len(s) < 2 || len(s) > 200 {
		return true
	}
	if strings.HasPrefix(s, "/") || strings.HasPrefix(s, "./") || strings.Contains(s, "\\") {
		return true
	}
	if strings.HasPrefix(s, "http://") || strings.HasPrefix(s, "https://") {
		return true
	}
	if strings.Contains(s, "@") && strings.Contains(s, ".") {
		return true
	}
	if reUUID.MatchString(s) {
		return true
	}
	if reNumeric.MatchString(s) {
		return true
	}
	specials := 0
	alphanums := 0
	for _, r := range s {
		if unicode.IsLetter(r) || unicode.IsDigit(r) {
			alphanums++
		} else if r != ' ' && r != '-' && r != '\'' && r != '.' {
			specials++
		}
	}
	if alphanums > 0 && float64(specials)/float64(alphanums) > 0.4 {
		return true
	}
	words := strings.Fields(s)
	if len(words) == 1 && len(s) <= 1 {
		return true
	}
	return false
}

var (
	reUUID    = regexp.MustCompile(`(?i)^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$`)
	reNumeric = regexp.MustCompile(`^[\d.,/$%:+-]+$`)
	reEmail   = regexp.MustCompile(`[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}`)
)

// entityFingerprint captures disambiguating signals extracted from an entity's facts.
type entityFingerprint struct {
	emails  map[string]bool
	domains map[string]bool // email domains (e.g. "pwc.com", "collibra.com")
}

func newEntityFingerprint() *entityFingerprint {
	return &entityFingerprint{
		emails:  map[string]bool{},
		domains: map[string]bool{},
	}
}

func (fp *entityFingerprint) addFact(statement string) {
	for _, email := range reEmail.FindAllString(statement, -1) {
		email = strings.ToLower(email)
		fp.emails[email] = true
		if at := strings.LastIndex(email, "@"); at >= 0 {
			fp.domains[email[at+1:]] = true
		}
	}
}

func (fp *entityFingerprint) clone() *entityFingerprint {
	c := newEntityFingerprint()
	for k := range fp.emails {
		c.emails[k] = true
	}
	for k := range fp.domains {
		c.domains[k] = true
	}
	return c
}

func (fp *entityFingerprint) merge(other *entityFingerprint) {
	for k := range other.emails {
		fp.emails[k] = true
	}
	for k := range other.domains {
		fp.domains[k] = true
	}
}

// contradicts returns true if two fingerprints have conflicting hard signals
// (different email addresses with different domains for the same entity).
func (fp *entityFingerprint) contradicts(other *entityFingerprint) bool {
	if len(fp.emails) == 0 || len(other.emails) == 0 {
		return false
	}
	// If both have emails, check for any overlap — shared email means same entity.
	for e := range fp.emails {
		if other.emails[e] {
			return false
		}
	}
	// Different emails — only contradict if domains differ too.
	// Same domain could be aliases (jeff.p@pwc.com vs jeffrey.petersen@pwc.com).
	for d := range fp.domains {
		if other.domains[d] {
			return false
		}
	}
	return true
}

// NormalizeForMatching lowercases, strips honorifics/suffixes, and collapses whitespace.
func NormalizeForMatching(subject string) string {
	return normalizeForMatching(subject)
}

// SubjectsSimilar returns true if two normalized names are similar enough to
// be the same entity, using Jaro-Winkler distance and token-based heuristics.
func SubjectsSimilar(a, b, subjectType string) bool {
	return subjectsSimilar(a, b, subjectType)
}

func normalizeForMatching(subject string) string {
	s := strings.ToLower(strings.TrimSpace(subject))
	for _, prefix := range []string{"dr. ", "dr ", "mr. ", "mr ", "mrs. ", "mrs ", "ms. ", "ms ", "prof. ", "prof "} {
		s = strings.TrimPrefix(s, prefix)
	}
	for _, suffix := range []string{" jr.", " jr", " sr.", " sr", " ii", " iii", " iv", " phd", " md"} {
		s = strings.TrimSuffix(s, suffix)
	}
	s = strings.Join(strings.Fields(s), " ")
	s = strings.TrimSuffix(s, "'s")
	return s
}

func subjectsSimilar(a, b, subjectType string) bool {
	if a == b {
		return true
	}

	if strings.Contains(a, b) || strings.Contains(b, a) {
		if subjectType == "Person" || subjectType == "person" {
			return true
		}
		shorter, longer := a, b
		if len(a) > len(b) {
			shorter, longer = b, a
		}
		if float64(len(shorter))/float64(len(longer)) >= 0.6 {
			return true
		}
	}

	tokA := tokenize(a)
	tokB := tokenize(b)

	jw := jaroWinkler(a, b)

	if subjectType == "Person" || subjectType == "person" {
		// For persons, token subset is valid: "John Smith" / "John William Smith"
		// are the same person. Require ≥2 tokens so a bare first name doesn't
		// swallow every person sharing that name.
		if (len(tokA) >= 2 && tokenSubset(tokA, tokB)) || (len(tokB) >= 2 && tokenSubset(tokB, tokA)) {
			return true
		}
		if initialsMatch(tokA, tokB) {
			return true
		}
		return jw >= 0.88
	}

	if subjectType == "Organization" || subjectType == "organization" || subjectType == "Company" || subjectType == "company" {
		return jw >= 0.90
	}

	return jw >= 0.92
}

func tokenize(s string) []string {
	words := strings.Fields(s)
	out := make([]string, 0, len(words))
	for _, w := range words {
		w = strings.Trim(w, ".,;:!?'\"()-")
		if len(w) >= 1 {
			out = append(out, w)
		}
	}
	return out
}

func tokenSubset(sub, super []string) bool {
	if len(sub) == 0 {
		return false
	}
	set := make(map[string]bool, len(super))
	for _, t := range super {
		set[t] = true
	}
	for _, t := range sub {
		if !set[t] {
			return false
		}
	}
	return true
}

func initialsMatch(tokA, tokB []string) bool {
	if len(tokA) == 0 || len(tokB) == 0 {
		return false
	}
	short, long := tokA, tokB
	if len(tokA) > len(tokB) {
		short, long = tokB, tokA
	}
	if len(short) < 2 || len(long) < 2 {
		return false
	}
	if jaroWinkler(short[len(short)-1], long[len(long)-1]) < 0.90 {
		return false
	}
	for i := 0; i < len(short)-1 && i < len(long)-1; i++ {
		a, b := short[i], long[i]
		a = strings.TrimSuffix(a, ".")
		b = strings.TrimSuffix(b, ".")
		if len(a) == 1 || len(b) == 1 {
			if a[0] == b[0] {
				continue
			}
			return false
		}
		if jaroWinkler(a, b) < 0.85 {
			return false
		}
	}
	return true
}

func pickCanonical(nameFreqs map[string]int) string {
	type entry struct {
		name  string
		count int
	}
	entries := make([]entry, 0, len(nameFreqs))
	for name, count := range nameFreqs {
		entries = append(entries, entry{name, count})
	}
	sort.Slice(entries, func(i, j int) bool {
		if entries[i].count != entries[j].count {
			return entries[i].count > entries[j].count
		}
		if len(entries[i].name) != len(entries[j].name) {
			return len(entries[i].name) > len(entries[j].name)
		}
		return entries[i].name < entries[j].name
	})

	maxFreq := entries[0].count
	threshold := maxFreq / 2
	best := entries[0].name
	for _, e := range entries {
		if e.count < threshold {
			break
		}
		if len(e.name) > len(best) {
			best = e.name
		}
	}
	return best
}

func jaroWinkler(s1, s2 string) float64 {
	if s1 == s2 {
		return 1.0
	}
	r1 := []rune(s1)
	r2 := []rune(s2)
	if len(r1) == 0 || len(r2) == 0 {
		return 0.0
	}

	matchDist := int(math.Max(float64(len(r1)), float64(len(r2)))/2) - 1
	if matchDist < 0 {
		matchDist = 0
	}

	s1Matches := make([]bool, len(r1))
	s2Matches := make([]bool, len(r2))

	matches := 0
	transpositions := 0

	for i := range r1 {
		lo := max(0, i-matchDist)
		hi := min(len(r2)-1, i+matchDist)
		for j := lo; j <= hi; j++ {
			if s2Matches[j] || r1[i] != r2[j] {
				continue
			}
			s1Matches[i] = true
			s2Matches[j] = true
			matches++
			break
		}
	}

	if matches == 0 {
		return 0.0
	}

	k := 0
	for i := range r1 {
		if !s1Matches[i] {
			continue
		}
		for !s2Matches[k] {
			k++
		}
		if r1[i] != r2[k] {
			transpositions++
		}
		k++
	}

	jaro := (float64(matches)/float64(len(r1)) +
		float64(matches)/float64(len(r2)) +
		float64(matches-transpositions/2)/float64(matches)) / 3.0

	prefixLen := 0
	for i := 0; i < min(4, min(len(r1), len(r2))); i++ {
		if r1[i] == r2[i] {
			prefixLen++
		} else {
			break
		}
	}

	return jaro + float64(prefixLen)*0.1*(1.0-jaro)
}

// subjectUnionFind is a union-find specialized for subjectKey.
type subjectUnionFind struct {
	parent map[subjectKey]subjectKey
	rank   map[subjectKey]int
}

func newSubjectUnionFind() *subjectUnionFind {
	return &subjectUnionFind{
		parent: map[subjectKey]subjectKey{},
		rank:   map[subjectKey]int{},
	}
}

func (uf *subjectUnionFind) find(x subjectKey) subjectKey {
	if _, ok := uf.parent[x]; !ok {
		uf.parent[x] = x
	}
	if uf.parent[x] != x {
		uf.parent[x] = uf.find(uf.parent[x])
	}
	return uf.parent[x]
}

func (uf *subjectUnionFind) union(x, y subjectKey) {
	rx := uf.find(x)
	ry := uf.find(y)
	if rx == ry {
		return
	}
	if uf.rank[rx] < uf.rank[ry] {
		rx, ry = ry, rx
	}
	uf.parent[ry] = rx
	if uf.rank[rx] == uf.rank[ry] {
		uf.rank[rx]++
	}
}
