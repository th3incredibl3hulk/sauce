package main

import (
	"encoding/json"
	"fmt"
	"net/url"
	"regexp"
	"strings"
)

// RetrievalMetrics holds retrieval quality measurements for a single problem.
type RetrievalMetrics struct {
	MRR               float64        `json:"mrr"`
	RecallAt1         float64        `json:"recall_at_1"`
	RecallAt2         float64        `json:"recall_at_2"`
	RecallAt5         float64        `json:"recall_at_5"`
	RecallAt10        float64        `json:"recall_at_10"`
	RecallAt20        float64        `json:"recall_at_20"`
	HopsPerColumn     map[string]int `json:"hops_per_column"`
	ConfusedColumns   []string       `json:"confused_columns"`
	TotalSearchCalls  int            `json:"total_search_calls"`
	TotalResolveCalls int            `json:"total_resolve_calls"`
	Searches          []SearchDetail `json:"searches"`
	Resolves          []string       `json:"resolves"`
	// Ontology edge usage from resolve responses.
	EdgesUsed EdgeUsage `json:"edges_used"`
}

// EdgeUsage tracks how many ontology edges of each type appeared in resolve responses.
type EdgeUsage struct {
	MemberOf     int      `json:"member_of"`
	GroupedUnder int      `json:"grouped_under"`
	Similar      int      `json:"similar"`
	SimilarSlugs []string `json:"similar_slugs,omitempty"`
}

// SearchDetail captures what the agent searched for and what came back.
type SearchDetail struct {
	Query  string   `json:"query"`
	Domain string   `json:"domain,omitempty"`
	Slugs  []string `json:"slugs"`
}

// SearchResultSet is a ranked list of slugs returned by a single search call.
type SearchResultSet struct {
	CallIndex int
	Query     string
	Domain    string
	Slugs     []string
}

// ResolveCall records a resolve API call and its position in the trace.
type ResolveCall struct {
	CallIndex int
	Slug      string
}

// computeMRR computes Mean Reciprocal Rank over required columns.
// rankings maps slug -> best rank (1-indexed). Missing = 0 contribution.
func computeMRR(requiredColumns []string, rankings map[string]int) float64 {
	if len(requiredColumns) == 0 {
		return 0
	}
	sum := 0.0
	for _, col := range requiredColumns {
		if rank, ok := rankings[col]; ok && rank > 0 {
			sum += 1.0 / float64(rank)
		}
	}
	return sum / float64(len(requiredColumns))
}

// computeRecallAtK computes fraction of required columns found within top K.
func computeRecallAtK(requiredColumns []string, rankings map[string]int, k int) float64 {
	if len(requiredColumns) == 0 {
		return 0
	}
	found := 0
	for _, col := range requiredColumns {
		if rank, ok := rankings[col]; ok && rank > 0 && rank <= k {
			found++
		}
	}
	return float64(found) / float64(len(requiredColumns))
}

var (
	searchURLRe  = regexp.MustCompile(`/api/v1/concepts/[^/]+/search\?`)
	resolveURLRe = regexp.MustCompile(`/api/v1/concepts/(col-[a-z0-9-]+)(?:\?|'|"|\s|$)`)
)

// mcpToolCall represents a parsed MCP tool invocation from the trace.
type mcpToolCall struct {
	Name  string
	Input json.RawMessage
}

// extractMCPToolCalls extracts MCP tool calls from an assistant trace event.
func extractMCPToolCalls(ev TraceEvent) []mcpToolCall {
	var msg struct {
		Content []struct {
			Type  string          `json:"type"`
			Name  string          `json:"name,omitempty"`
			Input json.RawMessage `json:"input,omitempty"`
		} `json:"content"`
	}
	if err := json.Unmarshal(ev.Message, &msg); err != nil {
		return nil
	}
	var calls []mcpToolCall
	for _, block := range msg.Content {
		if block.Type == "tool_use" && strings.HasPrefix(block.Name, "mcp__ctx__") {
			calls = append(calls, mcpToolCall{Name: block.Name, Input: block.Input})
		}
	}
	return calls
}

// extractSearchResults parses the trace for search/resolve API calls and their responses.
// Supports both MCP tool_use events and legacy curl commands.
func extractSearchResults(trace []TraceEvent) []SearchResultSet {
	var results []SearchResultSet
	callIndex := 0

	for i := 0; i < len(trace); i++ {
		ev := trace[i]
		if ev.Type != "assistant" {
			continue
		}

		// Try MCP tool calls first.
		mcpCalls := extractMCPToolCalls(ev)
		for _, tc := range mcpCalls {
			if tc.Name != "mcp__ctx__resolve" {
				continue
			}
			callIndex++

			var input struct {
				Query  string `json:"query"`
				Slug   string `json:"slug"`
				Domain string `json:"domain"`
			}
			json.Unmarshal(tc.Input, &input)

			// Only count as search if query is set (slug-only = resolve).
			if input.Query == "" {
				continue
			}

			// Look for the response in the next user event.
			for j := i + 1; j < len(trace) && j <= i+3; j++ {
				if trace[j].Type == "user" && trace[j].ToolUseResult != nil {
					slugs := parseMCPResolveResponseSlugs(trace[j].ToolUseResult.Stdout)
					results = append(results, SearchResultSet{
						CallIndex: callIndex,
						Query:     input.Query,
						Domain:    input.Domain,
						Slugs:     slugs,
					})
					break
				}
			}
		}

		// Legacy: curl-based search calls.
		cmds := extractCommands(ev)
		for _, cmd := range cmds {
			if !strings.Contains(cmd, "curl") {
				continue
			}
			callIndex++

			if !searchURLRe.MatchString(cmd) {
				continue
			}

			query, domain := parseSearchURL(cmd)

			for j := i + 1; j < len(trace) && j <= i+3; j++ {
				if trace[j].Type == "user" && trace[j].ToolUseResult != nil {
					slugs := parseSearchResponseSlugs(trace[j].ToolUseResult.Stdout)
					results = append(results, SearchResultSet{
						CallIndex: callIndex,
						Query:     query,
						Domain:    domain,
						Slugs:     slugs,
					})
					break
				}
			}
		}
	}
	return results
}

// extractResolveCalls parses the trace for direct resolve (slug lookup) calls.
// Supports both MCP tool_use events and legacy curl commands.
func extractResolveCalls(trace []TraceEvent) []ResolveCall {
	var calls []ResolveCall
	callIndex := 0
	for _, ev := range trace {
		if ev.Type != "assistant" {
			continue
		}

		// MCP tool calls.
		for _, tc := range extractMCPToolCalls(ev) {
			if tc.Name != "mcp__ctx__resolve" {
				continue
			}
			callIndex++
			var input struct {
				Query string `json:"query"`
				Slug  string `json:"slug"`
			}
			json.Unmarshal(tc.Input, &input)
			// Only count as resolve if slug is set directly (no query).
			if input.Slug != "" && input.Query == "" {
				calls = append(calls, ResolveCall{CallIndex: callIndex, Slug: input.Slug})
			}
		}

		// Legacy: curl-based resolve calls.
		cmds := extractCommands(ev)
		for _, cmd := range cmds {
			if !strings.Contains(cmd, "curl") {
				continue
			}
			callIndex++
			if searchURLRe.MatchString(cmd) {
				continue
			}
			matches := resolveURLRe.FindAllStringSubmatch(cmd, -1)
			for _, m := range matches {
				if len(m) > 1 {
					calls = append(calls, ResolveCall{CallIndex: callIndex, Slug: m[1]})
				}
			}
		}
	}
	return calls
}

// parseMCPResolveResponseSlugs extracts slug list from MCP resolve tool response text.
// The response format is numbered lines like "1. col-slug (name)\n   definition\n"
func parseMCPResolveResponseSlugs(body string) []string {
	slugRe := regexp.MustCompile(`\d+\.\s+(col-[a-z0-9-]+)`)
	matches := slugRe.FindAllStringSubmatch(body, -1)
	var slugs []string
	for _, m := range matches {
		if len(m) > 1 {
			slugs = append(slugs, m[1])
		}
	}
	return slugs
}

// extractResolves parses the trace for resolve API calls (direct concept lookups).
func extractResolves(trace []TraceEvent) []string {
	calls := extractResolveCalls(trace)
	slugs := make([]string, len(calls))
	for i, c := range calls {
		slugs[i] = c.Slug
	}
	return slugs
}

// computeHops determines at which API call index each required column was first seen.
func computeHops(requiredColumns []string, searches []SearchResultSet, resolves []ResolveCall) map[string]int {
	hops := make(map[string]int)

	// Build a timeline: callIndex -> set of slugs seen.
	type timelineEvent struct {
		index      int
		eventSlugs []string
	}
	var timeline []timelineEvent
	for _, s := range searches {
		timeline = append(timeline, timelineEvent{index: s.CallIndex, eventSlugs: s.Slugs})
	}
	for _, r := range resolves {
		timeline = append(timeline, timelineEvent{index: r.CallIndex, eventSlugs: []string{r.Slug}})
	}

	needed := make(map[string]bool)
	for _, col := range requiredColumns {
		needed[col] = true
	}

	for _, ev := range timeline {
		for _, slug := range ev.eventSlugs {
			if needed[slug] {
				if _, found := hops[slug]; !found {
					hops[slug] = ev.index
				}
			}
		}
	}
	return hops
}

// gatherSQLFromTrace extracts all SQL commands from a trace, concatenated into one string.
func gatherSQLFromTrace(trace []TraceEvent) string {
	var allSQL strings.Builder
	for _, ev := range trace {
		if ev.Type != "assistant" {
			continue
		}
		for _, cmd := range extractCommands(ev) {
			if strings.Contains(cmd, "sqlite3") {
				allSQL.WriteString(cmd)
				allSQL.WriteString(" ")
			}
		}
	}
	return allSQL.String()
}

// detectConfusion checks if any confusing columns' DB names appear in SQL commands.
func detectConfusion(trace []TraceEvent, confusingColumns []string, slugToDBCol map[string]string) []string {
	sqlText := gatherSQLFromTrace(trace)

	var confused []string
	for _, slug := range confusingColumns {
		dbCol, ok := slugToDBCol[slug]
		if !ok {
			continue
		}
		if strings.Contains(sqlText, dbCol) {
			confused = append(confused, slug)
		}
	}
	return confused
}

// extractEdgeUsage scans all resolve tool responses in the trace for ontology
// edge types (memberOf, groupedUnder, similar with %).
func extractEdgeUsage(trace []TraceEvent) EdgeUsage {
	var usage EdgeUsage
	memberOfRe := regexp.MustCompile(`\(memberOf\)`)
	groupedRe := regexp.MustCompile(`\(groupedUnder\)`)
	similarRe := regexp.MustCompile(`- (col-[a-z0-9-]+) \(similar, \d+%\)`)

	// Scan ALL user events for edge text, regardless of what preceded them.
	// MCP tool responses can appear in ToolUseResult.Stdout, Content, or Message.
	for _, ev := range trace {
		if ev.Type != "user" {
			continue
		}
		var bodies []string
		if ev.ToolUseResult != nil && ev.ToolUseResult.Stdout != "" {
			bodies = append(bodies, ev.ToolUseResult.Stdout)
		}
		if len(ev.Content) > 0 {
			bodies = append(bodies, string(ev.Content))
		}
		if len(ev.Message) > 0 {
			bodies = append(bodies, string(ev.Message))
		}
		for _, body := range bodies {
			usage.MemberOf += len(memberOfRe.FindAllString(body, -1))
			usage.GroupedUnder += len(groupedRe.FindAllString(body, -1))
			matches := similarRe.FindAllStringSubmatch(body, -1)
			usage.Similar += len(matches)
			for _, m := range matches {
				if len(m) > 1 {
					usage.SimilarSlugs = append(usage.SimilarSlugs, m[1])
				}
			}
		}
	}
	return usage
}

// analyzeRetrieval computes all retrieval metrics for a problem from its trace.
func analyzeRetrieval(trace []TraceEvent, requiredColumns, confusingColumns []string, slugToDBCol map[string]string) RetrievalMetrics {
	searches := extractSearchResults(trace)
	resolveCalls := extractResolveCalls(trace)

	resolvesList := make([]string, len(resolveCalls))
	for i, c := range resolveCalls {
		resolvesList[i] = c.Slug
	}

	// Compute best rank per required column across all search calls.
	bestRank := make(map[string]int)
	for _, s := range searches {
		for rank, slug := range s.Slugs {
			r := rank + 1 // 1-indexed
			if prev, ok := bestRank[slug]; !ok || r < prev {
				bestRank[slug] = r
			}
		}
	}
	// Also count resolves as rank 1 (direct lookup = perfect retrieval).
	for _, slug := range resolvesList {
		if _, ok := bestRank[slug]; !ok {
			bestRank[slug] = 1
		}
	}

	hops := computeHops(requiredColumns, searches, resolveCalls)
	confused := detectConfusion(trace, confusingColumns, slugToDBCol)
	edges := extractEdgeUsage(trace)

	// Build search and resolve detail lists.
	var searchDetails []SearchDetail
	for _, s := range searches {
		searchDetails = append(searchDetails, SearchDetail{
			Query:  s.Query,
			Domain: s.Domain,
			Slugs:  s.Slugs,
		})
	}

	return RetrievalMetrics{
		MRR:               computeMRR(requiredColumns, bestRank),
		RecallAt1:         computeRecallAtK(requiredColumns, bestRank, 1),
		RecallAt2:         computeRecallAtK(requiredColumns, bestRank, 2),
		RecallAt5:         computeRecallAtK(requiredColumns, bestRank, 5),
		RecallAt10:        computeRecallAtK(requiredColumns, bestRank, 10),
		RecallAt20:        computeRecallAtK(requiredColumns, bestRank, 20),
		HopsPerColumn:     hops,
		ConfusedColumns:   confused,
		TotalSearchCalls:  len(searches),
		TotalResolveCalls: len(resolvesList),
		Searches:          searchDetails,
		Resolves:          resolvesList,
		EdgesUsed:         edges,
	}
}

// extractCommands extracts shell commands from an assistant trace event.
func extractCommands(ev TraceEvent) []string {
	var msg struct {
		Content []struct {
			Type  string          `json:"type"`
			Name  string          `json:"name,omitempty"`
			Input json.RawMessage `json:"input,omitempty"`
		} `json:"content"`
	}
	if err := json.Unmarshal(ev.Message, &msg); err != nil {
		return nil
	}
	var cmds []string
	for _, block := range msg.Content {
		if block.Type != "tool_use" {
			continue
		}
		var input map[string]any
		if err := json.Unmarshal(block.Input, &input); err != nil {
			continue
		}
		if cmd, ok := input["command"].(string); ok && cmd != "" {
			cmds = append(cmds, cmd)
		}
	}
	return cmds
}

// parseSearchURL extracts query and domain params from a search curl command.
func parseSearchURL(cmd string) (query, domain string) {
	// Find URL in the command (between quotes or after curl).
	urlRe := regexp.MustCompile(`https?://[^\s'"]+/search\?[^\s'"]+`)
	m := urlRe.FindString(cmd)
	if m == "" {
		return "", ""
	}
	u, err := url.Parse(m)
	if err != nil {
		return "", ""
	}
	return u.Query().Get("q"), u.Query().Get("domain")
}

// parseSearchResponseSlugs extracts slug list from a search API JSON response.
func parseSearchResponseSlugs(body string) []string {
	// Try to parse as JSON. The response may have extra text around it.
	// Find the first '{' and try parsing from there.
	start := strings.Index(body, "{")
	if start < 0 {
		return nil
	}

	var resp struct {
		Results []struct {
			Slug string `json:"slug"`
		} `json:"results"`
	}
	if err := json.Unmarshal([]byte(body[start:]), &resp); err != nil {
		return nil
	}

	slugs := make([]string, 0, len(resp.Results))
	for _, r := range resp.Results {
		if r.Slug != "" {
			slugs = append(slugs, r.Slug)
		}
	}
	return slugs
}

// failureClassification holds both the human-readable reason and the category.
type failureClassification struct {
	reason   string
	category string // "search" or "reasoning"
}

// classifyFailure analyzes a failed agent trace and returns a short reason why it failed.
func classifyFailure(result AgentResult, problem Problem) string {
	c := classifyFailureDetailed(result, problem)
	return c.reason
}

// classifyFailureCategory returns "search" or "reasoning" for a failed result.
func classifyFailureCategory(result AgentResult, problem Problem) string {
	if result.Correct {
		return ""
	}
	c := classifyFailureDetailed(result, problem)
	return c.category
}

func classifyFailureDetailed(result AgentResult, problem Problem) failureClassification {
	if result.Correct {
		return failureClassification{}
	}
	if result.Error != "" {
		return failureClassification{reason: "error: " + truncateStr(result.Error, 80), category: "reasoning"}
	}
	if result.Output == "" {
		return failureClassification{reason: "no output produced", category: "reasoning"}
	}

	var reasons []string
	isSearchProblem := false

	// Check retrieval issues.
	if result.Retrieval != nil {
		r := result.Retrieval

		if r.TotalSearchCalls == 0 && r.TotalResolveCalls == 0 {
			reasons = append(reasons, "agent did not use context engine")
			// Agent had tools but didn't use them — reasoning issue.
		}

		if len(r.ConfusedColumns) > 0 {
			reasons = append(reasons, "used wrong column: "+strings.Join(r.ConfusedColumns, ", "))
			isSearchProblem = true // picked wrong column from results
		}

		if r.RecallAt2 == 0 && r.TotalSearchCalls > 0 {
			isSearchProblem = true
			if r.TotalSearchCalls > 5 {
				reasons = append(reasons, fmt.Sprintf("search spiral: %d calls, never found target columns", r.TotalSearchCalls))
			} else {
				reasons = append(reasons, "search returned irrelevant results")
			}

			wrongDomain := false
			for _, s := range r.Searches {
				if s.Domain != "" && !strings.Contains(problem.Problem, s.Domain) {
					wrongDomain = true
					break
				}
			}
			if wrongDomain {
				reasons = append(reasons, "searched wrong domain")
			}
		}

		// Key heuristic: if the agent found some relevant columns (MRR > 0)
		// but still got the wrong answer, it's a reasoning problem.
		if r.MRR > 0 && !result.Correct {
			isSearchProblem = false
		}
	}

	sqlText := gatherSQLFromTrace(result.Trace)
	if sqlText == "" {
		reasons = append(reasons, "no SQL executed")
	}

	if len(reasons) == 0 {
		reasons = append(reasons, "wrong answer: "+result.Reason)
	}

	category := "reasoning"
	if isSearchProblem {
		category = "search"
	}

	return failureClassification{
		reason:   strings.Join(reasons, "; "),
		category: category,
	}
}

func truncateStr(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "..."
}
