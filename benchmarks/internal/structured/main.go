package main

import (
	"bufio"
	"encoding/json"
	"flag"
	"fmt"
	"io"
	"log"
	"math"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
)

// EvalConfig holds all parameters that affect eval outcomes.
// Loaded from eval.config.json; every tunable lives here.
type EvalConfig struct {
	Model           string   `json:"model"`
	MaxBudgetUSD    float64  `json:"max_budget_usd"`
	TimeoutSeconds  int      `json:"timeout_seconds"`
	Concurrency     int      `json:"concurrency"`
	SearchLimit     int      `json:"search_limit"`
	AllowedTools    []string `json:"allowed_tools"`
	AnswerTolerance float64  `json:"answer_tolerance"`
	ServerAddr      string   `json:"server_addr"`
	DB              string   `json:"db"`
	Definitions     string   `json:"definitions"`
	Problems        string   `json:"problems"`
	AgentPrompt     string   `json:"agent_prompt"`
	NoDefsHint      string   `json:"no_defs_hint"`
	WithDefsHint    string   `json:"with_defs_hint"`
	// MCPConfigPath is set at runtime — path to temp MCP config file.
	MCPConfigPath string `json:"-"`
}

type Problem struct {
	ID               string   `json:"id"`
	DBID             string   `json:"db_id,omitempty"`
	Problem          string   `json:"problem"`
	Answer           string   `json:"answer"`
	AnswerType       string   `json:"answer_type"`
	Tests            string   `json:"tests"`
	RequiredColumns  []string `json:"required_columns,omitempty"`
	ConfusingColumns []string `json:"confusing_columns,omitempty"`
}

type ServerCalls struct {
	Resolves  int `json:"resolves"`
	Searches  int `json:"searches"`
	Executes  int `json:"executes"`
	Publishes int `json:"publishes"`
}

func (s ServerCalls) Total() int { return s.Resolves + s.Searches + s.Executes + s.Publishes }

// TraceEvent represents one event from the Claude Code stream-json output.
type TraceEvent struct {
	Type    string          `json:"type"`
	Message json.RawMessage `json:"message,omitempty"`
	Content json.RawMessage `json:"content,omitempty"`
	// For user events with tool results:
	ToolUseResult *struct {
		Stdout string `json:"stdout"`
		Stderr string `json:"stderr"`
	} `json:"tool_use_result,omitempty"`
	// For result events:
	Result       string  `json:"result,omitempty"`
	TotalCostUSD float64 `json:"total_cost_usd,omitempty"`
	Usage        *struct {
		InputTokens              int `json:"input_tokens"`
		CacheCreationInputTokens int `json:"cache_creation_input_tokens"`
		CacheReadInputTokens     int `json:"cache_read_input_tokens"`
		OutputTokens             int `json:"output_tokens"`
	} `json:"usage,omitempty"`
}

type AgentResult struct {
	Output          string            `json:"output"`
	Elapsed         float64           `json:"elapsed"`
	InputTokens     int               `json:"input_tokens"`
	OutputTokens    int               `json:"output_tokens"`
	CostUSD         float64           `json:"cost_usd"`
	Correct         bool              `json:"correct"`
	Reason          string            `json:"reason"`
	FailureReason   string            `json:"failure_reason,omitempty"`
	FailureCategory string            `json:"failure_category,omitempty"` // "search" or "reasoning"
	Error           string            `json:"error,omitempty"`
	APICalls        ServerCalls       `json:"api_calls"`
	Retrieval       *RetrievalMetrics `json:"retrieval,omitempty"`
	Trace           []TraceEvent      `json:"trace"`
}

type ProblemResult struct {
	ID       string      `json:"id"`
	Problem  string      `json:"problem"`
	Expected string      `json:"expected"`
	Tests    string      `json:"tests"`
	NoDefs   AgentResult `json:"no_defs"`
	WithDefs AgentResult `json:"with_defs"`
}

type EvalOutput struct {
	Timestamp    string           `json:"timestamp"`
	Config       EvalConfig       `json:"config"`
	TotalElapsed float64          `json:"total_elapsed"`
	NoDefs       ConditionSummary `json:"no_defs"`
	WithDefs     ConditionSummary `json:"with_defs"`
	Problems     []ProblemResult  `json:"problems"`
}

type ConditionSummary struct {
	Correct        int     `json:"correct"`
	Total          int     `json:"total"`
	CompletionRate float64 `json:"completion_rate"`
	TotalTokens    int     `json:"total_tokens"`
	TotalCostUSD   float64 `json:"total_cost_usd"`
	TotalAPICalls  int     `json:"total_api_calls"`
	AvgMRR         float64 `json:"avg_mrr"`
	AvgRecallAt2   float64 `json:"avg_recall_at_2"`
	AvgHops        float64 `json:"avg_hops_to_first_relevant"`
	ConfusionRate  float64 `json:"confusion_rate"`
}

func findRepoRoot() (string, error) {
	dir, err := os.Getwd()
	if err != nil {
		return "", err
	}
	for {
		if fi, err := os.Stat(filepath.Join(dir, ".git")); err == nil && fi.IsDir() {
			return dir, nil
		}
		parent := filepath.Dir(dir)
		if parent == dir {
			return "", fmt.Errorf("could not find repo root (.git directory)")
		}
		dir = parent
	}
}

func loadConfig(path string) (EvalConfig, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return EvalConfig{}, fmt.Errorf("read config: %w", err)
	}
	var cfg EvalConfig
	if err := json.Unmarshal(data, &cfg); err != nil {
		return EvalConfig{}, fmt.Errorf("parse config: %w", err)
	}
	return cfg, nil
}

func loadProblems(path string) ([]Problem, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, fmt.Errorf("read problems file: %w", err)
	}
	var problems []Problem
	if err := json.Unmarshal(data, &problems); err != nil {
		return nil, fmt.Errorf("parse problems: %w", err)
	}
	return problems, nil
}

// expandTemplate replaces {{key}} placeholders in a template string.
func expandTemplate(tmpl string, vars map[string]string) string {
	result := tmpl
	for k, v := range vars {
		result = strings.ReplaceAll(result, "{{"+k+"}}", v)
	}
	return result
}

func runClaudeCode(cfg EvalConfig, dbPath, problemID, problem string, useDefs bool, serverAddr string, showLogs bool) AgentResult {
	condition := "no_defs"

	vars := map[string]string{
		"db_path":      dbPath,
		"problem":      problem,
		"server_addr":  serverAddr,
		"search_limit": strconv.Itoa(cfg.SearchLimit),
	}

	var hint string
	if useDefs {
		condition = "with_defs"
		hint = expandTemplate(cfg.WithDefsHint, vars)
	} else {
		hint = expandTemplate(cfg.NoDefsHint, vars)
	}
	vars["hint"] = hint
	prompt := expandTemplate(cfg.AgentPrompt, vars)

	allowedTools := cfg.AllowedTools
	if useDefs && cfg.MCPConfigPath != "" {
		// Add MCP tool names to allowed tools.
		allowedTools = append(allowedTools, "mcp__ctx__resolve", "mcp__ctx__execute")
	}

	args := []string{
		"--print",
		"--verbose",
		"--output-format", "stream-json",
		"--model", cfg.Model,
		"--no-session-persistence",
		"--allowedTools", strings.Join(allowedTools, ","),
		"--max-budget-usd", fmt.Sprintf("%.2f", cfg.MaxBudgetUSD),
		"--permission-mode", "bypassPermissions",
	}

	// Use --bare only if ANTHROPIC_API_KEY is set (bare skips OAuth/keychain).
	if os.Getenv("ANTHROPIC_API_KEY") != "" {
		args = append(args, "--bare")
	}

	// Add MCP config for with_defs runs.
	// --mcp-config is variadic, so it must come after the prompt (-p) to avoid
	// consuming the prompt as a second config path.
	if useDefs && cfg.MCPConfigPath != "" {
		args = append(args, "--mcp-config", cfg.MCPConfigPath)
	}

	args = append(args, "-p", prompt)

	cmd := exec.Command("claude", args...)
	var stderr strings.Builder
	cmd.Stderr = &stderr
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return AgentResult{Error: fmt.Sprintf("stdout pipe: %s", err)}
	}

	start := time.Now()
	if err := cmd.Start(); err != nil {
		return AgentResult{Error: fmt.Sprintf("start: %s", err)}
	}

	// Read stream-json events line by line.
	var trace []TraceEvent
	scanner := bufio.NewScanner(stdout)
	scanner.Buffer(make([]byte, 0, 1024*1024), 10*1024*1024) // 10MB max line
	for scanner.Scan() {
		line := scanner.Bytes()
		if len(line) == 0 {
			continue
		}
		var ev TraceEvent
		if err := json.Unmarshal(line, &ev); err != nil {
			continue
		}
		trace = append(trace, ev)

		// No per-event live logging — results are printed after completion.
	}

	err = cmd.Wait()
	elapsed := time.Since(start).Seconds()
	result := AgentResult{Elapsed: elapsed, Trace: trace}

	if err != nil {
		result.Error = fmt.Sprintf("%s: %s", err, stderr.String())
		log.Printf("  [%s] agent FAILED after %.1fs: %s", condition, elapsed, result.Error)
		return result
	}

	// Extract final result from the last "result" event.
	for i := len(trace) - 1; i >= 0; i-- {
		ev := trace[i]
		if ev.Type == "result" {
			result.Output = ev.Result
			result.CostUSD = ev.TotalCostUSD
			if ev.Usage != nil {
				result.InputTokens = ev.Usage.InputTokens + ev.Usage.CacheCreationInputTokens + ev.Usage.CacheReadInputTokens
				result.OutputTokens = ev.Usage.OutputTokens
			}
			break
		}
	}

	log.Printf("  [%s] %.1fs | in=%d out=%d | $%.4f",
		condition, elapsed, result.InputTokens, result.OutputTokens, result.CostUSD)

	return result
}

// checkAnswer searches the full agent output for the expected answer.
// It never relies on a specific output format — it scans all numbers in
// the output and checks if any match. This keeps answer extraction from
// being a confounding variable in the eval.
func checkAnswer(output, expected, answerType string, tolerance float64) (bool, string) {
	output = strings.ReplaceAll(output, ",", "")

	switch answerType {
	case "exact_number":
		re := regexp.MustCompile(`\b\d+\b`)
		for _, m := range re.FindAllString(output, -1) {
			if m == expected {
				return true, fmt.Sprintf("found %s", m)
			}
		}
		// Also match decimal representations like "1400.0" against integer expected values.
		expF, err := strconv.ParseFloat(expected, 64)
		if err == nil {
			reDecimal := regexp.MustCompile(`\d+\.\d+`)
			for _, m := range reDecimal.FindAllString(output, -1) {
				f, err := strconv.ParseFloat(m, 64)
				if err != nil {
					continue
				}
				if math.Round(f) == expF {
					return true, fmt.Sprintf("found %s (decimal match for %s)", m, expected)
				}
			}
		}
		return false, fmt.Sprintf("expected %s not found in output", expected)

	case "close_number":
		expF, _ := strconv.ParseFloat(expected, 64)
		re := regexp.MustCompile(`\d+\.\d+`)
		best := ""
		bestDist := math.MaxFloat64
		for _, m := range re.FindAllString(output, -1) {
			f, err := strconv.ParseFloat(m, 64)
			if err != nil {
				continue
			}
			dist := math.Abs(f - expF)
			if dist < bestDist {
				bestDist = dist
				best = m
			}
		}
		if best == "" {
			return false, fmt.Sprintf("no decimal found, expected ~%s", expected)
		}
		bestF, _ := strconv.ParseFloat(best, 64)
		close := math.Abs(bestF-expF)/math.Max(math.Abs(expF), 1e-9) < tolerance
		return close, fmt.Sprintf("closest=%.4f expected=%.4f (%.0f%% tol)", bestF, expF, tolerance*100)

	case "exact_string":
		match := strings.Contains(strings.ToLower(output), strings.ToLower(expected))
		return match, fmt.Sprintf("expected '%s' in output", expected)
	}

	return false, "unknown answer_type"
}

// checkConceptCount queries the server's healthz endpoint for the loaded concept count.
func checkConceptCount(serverURL string) int {
	resp, err := http.Get(serverURL + "/healthz")
	if err != nil {
		log.Printf("warning: checkConceptCount: GET healthz failed: %s", err)
		return 0
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		log.Printf("warning: checkConceptCount: reading response body failed: %s", err)
		return 0
	}
	var result struct {
		Concepts int `json:"concepts"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		log.Printf("warning: checkConceptCount: JSON unmarshal failed: %s", err)
		return 0
	}
	return result.Concepts
}

func startServer(serverBin, defsPath, addr string) (*exec.Cmd, error) {
	cmd := exec.Command(serverBin)
	cmd.Env = append(os.Environ(),
		"OCTOPODUS_COLUMN_DEFS="+defsPath,
		"OCTOPODUS_LISTEN_ADDR="+addr,
		"OCTOPODUS_DATABASE_URL=", // force in-memory mode
		"OCTOPODUS_LOG_FORMAT=text",
		"OCTOPODUS_LOG_LEVEL=warn",
	)
	cmd.Stdout = os.Stderr
	cmd.Stderr = os.Stderr

	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("start server: %w", err)
	}

	for i := 0; i < 600; i++ {
		time.Sleep(500 * time.Millisecond)
		resp, err := exec.Command("curl", "-sf", fmt.Sprintf("http://localhost%s/healthz", addr)).Output()
		if err == nil && strings.Contains(string(resp), "ok") {
			return cmd, nil
		}
	}
	cmd.Process.Kill()
	return nil, fmt.Errorf("server failed to start within 5m")
}

func main() {
	configPath := flag.String("config", "", "Path to eval config JSON (default: benchmarks/internal/structured/eval.config.json)")
	maxProblems := flag.Int("n", 0, "Max number of problems to run (0 = all)")
	conditionFlag := flag.String("condition", "both", "Which condition to run: 'no_defs', 'with_defs', or 'both'")
	logFilter := flag.String("log", "both", "Which condition to show live logs for: 'no_defs', 'with_defs', or 'both'")
	gridFlag := flag.Bool("grid", false, "Run hyperparameter grid search (uses benchmarks/internal/structured/grid.config.json)")
	gridConfigPath := flag.String("grid-config", "", "Path to grid config JSON (default: benchmarks/internal/structured/grid.config.json)")
	fastFlag := flag.Bool("fast", false, "Fast mode: fewer problems, lower timeout for quick iteration")
	flag.Parse()

	rootDir, err := findRepoRoot()
	if err != nil {
		log.Fatal(err)
	}

	cfgPath := filepath.Join(rootDir, "benchmarks", "internal", "structured", "eval.config.json")
	if *configPath != "" {
		cfgPath = *configPath
	}

	cfg, err := loadConfig(cfgPath)
	if err != nil {
		log.Fatalf("load config: %s", err)
	}

	// Resolve paths relative to repo root.
	dbPath := filepath.Join(rootDir, cfg.DB)
	defsPath := filepath.Join(rootDir, cfg.Definitions)
	problemsPath := filepath.Join(rootDir, cfg.Problems)
	serverBin := filepath.Join(rootDir, "poc", "octopodus", "bin", "server")
	resultsDir := filepath.Join(rootDir, "benchmarks", "internal", "structured", "results")
	timeout := time.Duration(cfg.TimeoutSeconds) * time.Second

	// Check if dbPath is a directory (multi-DB mode, e.g. BIRD benchmark)
	// or a single file (enterprise eval mode).
	dbIsDir := false
	if fi, err := os.Stat(dbPath); err == nil && fi.IsDir() {
		dbIsDir = true
	}

	for _, f := range []struct{ name, path string }{
		{"database", dbPath},
		{"definitions", defsPath},
		{"problems", problemsPath},
	} {
		if _, err := os.Stat(f.path); os.IsNotExist(err) {
			log.Fatalf("%s not found: %s", f.name, f.path)
		}
	}

	// Load column mapping for retrieval analysis (slug -> DB column name).
	slugToDBCol := loadSlugToDBCol(filepath.Join(rootDir, "benchmarks", "internal", "structured", "column_mapping.json"))

	log.Println("Building Octopodus server...")
	buildCmd := exec.Command("go", "build", "-o", serverBin, "./cmd/server")
	buildCmd.Dir = filepath.Join(rootDir, "poc", "octopodus")
	if out, err := buildCmd.CombinedOutput(); err != nil {
		log.Fatalf("build server: %s\n%s", err, out)
	}

	// Generate MCP config for with_defs runs.
	mcpConfigPath, err := writeMCPConfig(serverBin, defsPath, cfg.SearchLimit)
	if err != nil {
		log.Fatalf("write MCP config: %s", err)
	}
	defer os.Remove(mcpConfigPath)
	cfg.MCPConfigPath = mcpConfigPath
	log.Printf("MCP config: %s", mcpConfigPath)

	// Start HTTP server for backwards compat (used by non-MCP hint path).
	log.Println("Starting Octopodus server...")
	srv, err := startServer(serverBin, defsPath, cfg.ServerAddr)
	if err != nil {
		log.Fatalf("start server: %s", err)
	}
	defer func() {
		srv.Process.Kill()
		srv.Wait()
	}()

	serverURL := fmt.Sprintf("http://localhost%s", cfg.ServerAddr)
	log.Printf("Server running at %s", serverURL)

	// Sanity-check: verify the server has enough concepts loaded.
	if conceptCount := checkConceptCount(serverURL); conceptCount < 100 {
		log.Fatalf("FATAL: server only has %d concepts loaded (expected 1000+). Did you forget OCTOPODUS_COLUMN_DEFS?", conceptCount)
	} else {
		log.Printf("Server has %d concepts loaded", conceptCount)
	}

	problems, err := loadProblems(problemsPath)
	if err != nil {
		log.Fatalf("load problems: %s", err)
	}
	if *maxProblems > 0 && *maxProblems < len(problems) {
		problems = problems[:*maxProblems]
	}

	// Fast mode: reduce timeout and budget for quick iteration.
	if *fastFlag {
		cfg.TimeoutSeconds = 45
		cfg.MaxBudgetUSD = 0.50
		timeout = 45 * time.Second
		log.Println("Fast mode: timeout=45s budget=$0.50")
	}

	// Grid mode: kill the default server (grid manages its own) and dispatch.
	if *gridFlag {
		srv.Process.Kill()
		srv.Wait()
		gcPath := filepath.Join(rootDir, "benchmarks", "internal", "structured", "grid.config.json")
		if *gridConfigPath != "" {
			gcPath = *gridConfigPath
		}
		runGrid(gcPath, cfg, rootDir, problems, serverURL, dbPath, defsPath, dbIsDir, slugToDBCol, *fastFlag)
		return
	}

	log.Printf("Loaded %d problems from %s", len(problems), problemsPath)
	log.Printf("Config: model=%s budget=$%.2f timeout=%s search_limit=%d tolerance=%.0f%%",
		cfg.Model, cfg.MaxBudgetUSD, timeout, cfg.SearchLimit, cfg.AnswerTolerance*100)

	dbLabel := filepath.Base(dbPath)
	if dbIsDir {
		dbLabel = filepath.Base(dbPath) + "/ (multi-DB)"
	}
	fmt.Println()
	fmt.Println("  ┌─────────────────────────────────────────────────────────────┐")
	fmt.Println("  │              CONTEXT ENGINE EVAL                            │")
	fmt.Println("  └─────────────────────────────────────────────────────────────┘")
	fmt.Println()
	fmt.Printf("  Model: %s    Problems: %d    Budget: $%.2f/agent\n", cfg.Model, len(problems), cfg.MaxBudgetUSD)
	fmt.Printf("  DB: %s    Server: %s\n\n", dbLabel, serverURL)

	evalStart := time.Now()
	results := make([]ProblemResult, len(problems))
	resultCh := make(chan int, len(problems))
	sem := make(chan struct{}, cfg.Concurrency)
	var wg sync.WaitGroup

	for i, p := range problems {
		wg.Add(1)
		go func(idx int, prob Problem) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()

			// Resolve per-problem DB path: if db_id is set and dbPath is a
			// directory, look for {dbPath}/{db_id}/{db_id}.sqlite.
			probDBPath := dbPath
			if dbIsDir && prob.DBID != "" {
				probDBPath = filepath.Join(dbPath, prob.DBID, prob.DBID+".sqlite")
			}

			log.Printf("━━━ %s ━━━ %s", prob.ID, truncate(prob.Problem, 80))

			var noDefsResult, withDefsResult AgentResult
			runNoDefs := *conditionFlag == "both" || *conditionFlag == "no_defs"
			runWithDefs := *conditionFlag == "both" || *conditionFlag == "with_defs"
			showLog := *logFilter

			var innerWg sync.WaitGroup
			if runNoDefs {
				innerWg.Add(1)
				go func() {
					defer innerWg.Done()
					noDefsResult = runClaudeCode(cfg, probDBPath, prob.ID, prob.Problem, false, "", showLog == "both" || showLog == "no_defs")
				}()
			}
			if runWithDefs {
				innerWg.Add(1)
				go func() {
					defer innerWg.Done()
					withDefsResult = runClaudeCode(cfg, probDBPath, prob.ID, prob.Problem, true, serverURL, showLog == "both" || showLog == "with_defs")
					// Count API calls from trace instead of server-side stats
					// to avoid serializing all with_defs runs.
					withDefsResult.APICalls = countAPICallsFromTrace(withDefsResult.Trace)
				}()
			}
			innerWg.Wait()

			noDefsResult.Correct, noDefsResult.Reason = checkAnswer(noDefsResult.Output, prob.Answer, prob.AnswerType, cfg.AnswerTolerance)
			withDefsResult.Correct, withDefsResult.Reason = checkAnswer(withDefsResult.Output, prob.Answer, prob.AnswerType, cfg.AnswerTolerance)

			// Compute retrieval metrics for with_defs condition.
			if len(prob.RequiredColumns) > 0 && len(withDefsResult.Trace) > 0 {
				rm := analyzeRetrieval(withDefsResult.Trace, prob.RequiredColumns, prob.ConfusingColumns, slugToDBCol)
				withDefsResult.Retrieval = &rm
			}

			// Classify failure reasons.
			noDefsResult.FailureReason = classifyFailure(noDefsResult, prob)
			noDefsResult.FailureCategory = classifyFailureCategory(noDefsResult, prob)
			withDefsResult.FailureReason = classifyFailure(withDefsResult, prob)
			withDefsResult.FailureCategory = classifyFailureCategory(withDefsResult, prob)

			results[idx] = ProblemResult{
				ID:       prob.ID,
				Problem:  prob.Problem,
				Expected: prob.Answer,
				Tests:    prob.Tests,
				NoDefs:   noDefsResult,
				WithDefs: withDefsResult,
			}

			ndMark := "✗"
			if noDefsResult.Correct {
				ndMark = "✓"
			}
			wdMark := "✗"
			if withDefsResult.Correct {
				wdMark = "✓"
			}
			apiCalls := withDefsResult.APICalls.Total()
			noDefsCols := extractSQLColumns(noDefsResult.Trace)
			withDefsCols := extractSQLColumns(withDefsResult.Trace)
			log.Printf("  %s  no_defs:%s  with_defs:%s  (%d ctx)  nd_cols=[%s]  wd_cols=[%s]",
				prob.ID, ndMark, wdMark, apiCalls,
				strings.Join(noDefsCols, ","), strings.Join(withDefsCols, ","))
			resultCh <- idx
		}(i, p)
	}

	go func() {
		for idx := range resultCh {
			r := results[idx]
			nd := "✗"
			if r.NoDefs.Correct {
				nd = "✓"
			}
			wd := "✗"
			if r.WithDefs.Correct {
				wd = "✓"
			}
			fmt.Printf("  %s %s  %s │ %s  %s │ %.0fs\n",
				nd, wd, r.ID, truncate(r.Problem, 50), r.Expected, r.NoDefs.Elapsed+r.WithDefs.Elapsed)
		}
	}()

	wg.Wait()
	close(resultCh)
	time.Sleep(100 * time.Millisecond)
	totalElapsed := time.Since(evalStart).Seconds()

	var noDefsPass, withDefsPass, noDefsTokens, withDefsTokens, wdAPICalls int
	var noDefsCost, withDefsCost, noDefsElapsed, withDefsElapsed float64
	var sumMRR, sumRecallAt2, sumRecallAt5, sumRecallAt10, sumRecallAt20, sumHops float64
	var retrievalCount, confusedProblems int
	var totalEdgeMemberOf, totalEdgeGrouped, totalEdgeSimilar int
	var wdSearchFails, wdReasoningFails int
	var wdColumnsSeenCorrect, wdColumnsSeenWrong int // correct answer & saw columns vs wrong answer & saw columns

	for _, r := range results {
		if r.NoDefs.Correct {
			noDefsPass++
		}
		if r.WithDefs.Correct {
			withDefsPass++
		}
		noDefsTokens += r.NoDefs.InputTokens + r.NoDefs.OutputTokens
		withDefsTokens += r.WithDefs.InputTokens + r.WithDefs.OutputTokens
		noDefsCost += r.NoDefs.CostUSD
		withDefsCost += r.WithDefs.CostUSD
		noDefsElapsed += r.NoDefs.Elapsed
		withDefsElapsed += r.WithDefs.Elapsed
		wdAPICalls += r.WithDefs.APICalls.Total()

		// Failure category counts.
		if !r.WithDefs.Correct {
			switch r.WithDefs.FailureCategory {
			case "search":
				wdSearchFails++
			case "reasoning":
				wdReasoningFails++
			}
		}

		// Track "saw right columns" — MRR > 0 means at least one relevant column was found.
		if r.WithDefs.Retrieval != nil && r.WithDefs.Retrieval.MRR > 0 {
			if r.WithDefs.Correct {
				wdColumnsSeenCorrect++
			} else {
				wdColumnsSeenWrong++
			}
		}

		if r.WithDefs.Retrieval != nil {
			retrievalCount++
			sumMRR += r.WithDefs.Retrieval.MRR
			sumRecallAt2 += r.WithDefs.Retrieval.RecallAt2
			sumRecallAt5 += r.WithDefs.Retrieval.RecallAt5
			sumRecallAt10 += r.WithDefs.Retrieval.RecallAt10
			sumRecallAt20 += r.WithDefs.Retrieval.RecallAt20
			if len(r.WithDefs.Retrieval.HopsPerColumn) > 0 {
				for _, h := range r.WithDefs.Retrieval.HopsPerColumn {
					sumHops += float64(h)
				}
			}
			if len(r.WithDefs.Retrieval.ConfusedColumns) > 0 {
				confusedProblems++
			}
			totalEdgeMemberOf += r.WithDefs.Retrieval.EdgesUsed.MemberOf
			totalEdgeGrouped += r.WithDefs.Retrieval.EdgesUsed.GroupedUnder
			totalEdgeSimilar += r.WithDefs.Retrieval.EdgesUsed.Similar
		}
	}

	total := len(results)
	noDefsPct := noDefsPass * 100 / total
	withDefsPct := withDefsPass * 100 / total

	avgMRR := 0.0
	avgRecallAt2 := 0.0
	avgRecallAt5 := 0.0
	avgRecallAt10 := 0.0
	avgRecallAt20 := 0.0
	confusionRate := 0.0
	if retrievalCount > 0 {
		avgMRR = sumMRR / float64(retrievalCount)
		avgRecallAt2 = sumRecallAt2 / float64(retrievalCount)
		avgRecallAt5 = sumRecallAt5 / float64(retrievalCount)
		avgRecallAt10 = sumRecallAt10 / float64(retrievalCount)
		avgRecallAt20 = sumRecallAt20 / float64(retrievalCount)
		confusionRate = float64(confusedProblems) / float64(retrievalCount) * 100
	}

	// ── Summary box ──
	fmt.Println()
	fmt.Println("  ┌─────────────────────────────────────────────────────────────┐")
	fmt.Println("  │                        RESULTS                             │")
	fmt.Println("  ├──────────────────┬───────────────────┬──────────────────────┤")
	fmt.Println("  │                  │   No definitions  │  With definitions    │")
	fmt.Println("  ├──────────────────┼───────────────────┼──────────────────────┤")
	fmt.Printf("  │ Accuracy         │   %2d/%d  (%2d%%)     │   %2d/%d  (%2d%%)        │\n",
		noDefsPass, total, noDefsPct, withDefsPass, total, withDefsPct)
	fmt.Printf("  │ Tokens           │   %10s      │   %10s         │\n",
		formatTokens(noDefsTokens), formatTokens(withDefsTokens))
	fmt.Printf("  │ Cost             │      $%7.2f     │      $%7.2f        │\n", noDefsCost, withDefsCost)
	fmt.Printf("  │ Avg time/problem │      %5.1fs       │      %5.1fs          │\n",
		noDefsElapsed/float64(total), withDefsElapsed/float64(total))
	fmt.Println("  ├──────────────────┼───────────────────┼──────────────────────┤")
	fmt.Printf("  │ Avg MRR          │        —          │      %.3f           │\n", avgMRR)
	fmt.Printf("  │ Avg Recall@2     │        —          │      %.3f           │\n", avgRecallAt2)
	fmt.Printf("  │ Avg Recall@5     │        —          │      %.3f           │\n", avgRecallAt5)
	fmt.Printf("  │ Avg Recall@10    │        —          │      %.3f           │\n", avgRecallAt10)
	fmt.Printf("  │ Avg Recall@20    │        —          │      %.3f           │\n", avgRecallAt20)
	fmt.Printf("  │ Confusion rate   │        —          │      %.0f%%             │\n", confusionRate)
	fmt.Println("  ├──────────────────┼───────────────────┼──────────────────────┤")
	fmt.Printf("  │ Edges: memberOf=%d  groupedUnder=%d  similar=%d            │\n",
		totalEdgeMemberOf, totalEdgeGrouped, totalEdgeSimilar)
	fmt.Println("  ├──────────────────┼───────────────────┼──────────────────────┤")
	wdFailTotal := wdSearchFails + wdReasoningFails
	fmt.Printf("  │ Failures         │                   │  %d search, %d reasoning │\n",
		wdSearchFails, wdReasoningFails)
	if wdFailTotal > 0 {
		fmt.Printf("  │ Columns seen     │                   │  %d→✓  %d→✗  (saw right cols) │\n",
			wdColumnsSeenCorrect, wdColumnsSeenWrong)
	}
	fmt.Println("  ├──────────────────┴───────────────────┴──────────────────────┤")

	// Delta row
	deltaPct := withDefsPct - noDefsPct
	deltaTok := withDefsTokens - noDefsTokens
	deltaCost := withDefsCost - noDefsCost
	tokSavingsPct := 0.0
	if noDefsTokens > 0 {
		tokSavingsPct = float64(noDefsTokens-withDefsTokens) / float64(noDefsTokens) * 100
	}
	fmt.Printf("  │ Delta:  %+d%% accuracy   %+d tokens (%+.0f%%)   $%+.2f cost │\n",
		deltaPct, deltaTok, -tokSavingsPct, deltaCost)
	fmt.Printf("  │ Context API calls: %d total (%.1f avg/problem)              │\n",
		wdAPICalls, float64(wdAPICalls)/float64(total))
	fmt.Println("  └─────────────────────────────────────────────────────────────┘")

	// ── Per-problem detail ──
	fmt.Println()
	fmt.Println("  Per-problem breakdown:")
	fmt.Println("  ─────────────────────────────────────────────────────────────────────────────────")
	fmt.Printf("  %-5s  %-48s  %8s  %10s  %10s  %5s  %5s  %5s\n",
		"ID", "Problem", "Expected", "No defs", "With defs", "Ctx", "MRR", "R@2")
	fmt.Println("  ───────────────────────────────────────────────────────────────────────────────────────────")
	for _, r := range results {
		nd := "  ✗"
		if r.NoDefs.Correct {
			nd = "  ✓"
		}
		wd := "  ✗"
		if r.WithDefs.Correct {
			wd = "  ✓"
		}
		ctxCalls := r.WithDefs.APICalls.Total()
		mrr := "  —"
		recallAt2 := "  —"
		if r.WithDefs.Retrieval != nil {
			mrr = fmt.Sprintf("%.2f", r.WithDefs.Retrieval.MRR)
			recallAt2 = fmt.Sprintf("%.2f", r.WithDefs.Retrieval.RecallAt2)
		}
		fmt.Printf("  %-5s  %-48s  %8s  %3s $%.2f  %3s $%.2f  %3d  %5s  %5s\n",
			r.ID,
			truncate(r.Problem, 48),
			truncate(r.Expected, 8),
			nd, r.NoDefs.CostUSD,
			wd, r.WithDefs.CostUSD,
			ctxCalls, mrr, recallAt2)
		// Print failure reasons for failed conditions.
		if r.NoDefs.FailureReason != "" || r.WithDefs.FailureReason != "" {
			if r.NoDefs.FailureReason != "" {
				fmt.Printf("         └─ no_defs:   %s\n", truncate(r.NoDefs.FailureReason, 90))
			}
			if r.WithDefs.FailureReason != "" {
				cat := r.WithDefs.FailureCategory
				if cat == "" {
					cat = "?"
				}
				fmt.Printf("         └─ with_defs: [%s] %s\n", cat, truncate(r.WithDefs.FailureReason, 80))
			}
		}
	}
	fmt.Println("  ───────────────────────────────────────────────────────────────────────────────────────────")
	fmt.Printf("\n  Total wall time: %.1fs\n", totalElapsed)

	os.MkdirAll(resultsDir, 0o755)
	ts := time.Now().Format("20060102-150405")

	// Write per-problem trace files.
	tracesDir := filepath.Join(resultsDir, fmt.Sprintf("traces-%s", ts))
	writeTraces(tracesDir, results)
	fmt.Printf("Traces saved to %s/\n", tracesDir)

	output := EvalOutput{
		Timestamp:    ts,
		Config:       cfg,
		TotalElapsed: totalElapsed,
		NoDefs: ConditionSummary{
			Correct: noDefsPass, Total: total,
			CompletionRate: float64(noDefsPass) / float64(total),
			TotalTokens:    noDefsTokens, TotalCostUSD: noDefsCost,
		},
		WithDefs: ConditionSummary{
			Correct: withDefsPass, Total: total,
			CompletionRate: float64(withDefsPass) / float64(total),
			TotalTokens:    withDefsTokens, TotalCostUSD: withDefsCost,
			TotalAPICalls: wdAPICalls,
			AvgMRR:        avgMRR, AvgRecallAt2: avgRecallAt2,
			ConfusionRate: confusionRate,
		},
		Problems: results,
	}

	// Strip traces from JSON output (they're saved separately).
	for i := range output.Problems {
		output.Problems[i].NoDefs.Trace = nil
		output.Problems[i].WithDefs.Trace = nil
	}

	outPath := filepath.Join(resultsDir, fmt.Sprintf("eval-%s.json", ts))
	data, _ := json.MarshalIndent(output, "", "  ")
	os.WriteFile(outPath, data, 0o644)
	fmt.Printf("Results saved to %s\n", outPath)
}

// writeTraces saves per-problem trace files to the traces directory.
func writeTraces(tracesDir string, results []ProblemResult) {
	os.MkdirAll(tracesDir, 0o755)

	for _, r := range results {
		for _, cond := range []struct {
			name   string
			result AgentResult
		}{
			{"no_defs", r.NoDefs},
			{"with_defs", r.WithDefs},
		} {
			path := filepath.Join(tracesDir, fmt.Sprintf("%s-%s.txt", r.ID, cond.name))
			var buf strings.Builder

			fmt.Fprintf(&buf, "=== %s [%s] ===\n", r.ID, cond.name)
			fmt.Fprintf(&buf, "Problem: %s\n", r.Problem)
			fmt.Fprintf(&buf, "Expected: %s\n", r.Expected)
			mark := "FAIL"
			if cond.result.Correct {
				mark = "PASS"
			}
			fmt.Fprintf(&buf, "Result: %s — %s\n", mark, cond.result.Reason)
			if cond.result.FailureReason != "" {
				fmt.Fprintf(&buf, "Failure: %s\n", cond.result.FailureReason)
			}
			fmt.Fprintf(&buf, "Elapsed: %.1fs | Tokens: %d in + %d out | Cost: $%.4f\n",
				cond.result.Elapsed, cond.result.InputTokens, cond.result.OutputTokens, cond.result.CostUSD)
			if cond.name == "with_defs" {
				fmt.Fprintf(&buf, "API calls: %d searches, %d resolves, %d executes, %d publishes\n",
					cond.result.APICalls.Searches, cond.result.APICalls.Resolves,
					cond.result.APICalls.Executes, cond.result.APICalls.Publishes)
				if rm := cond.result.Retrieval; rm != nil {
					fmt.Fprintf(&buf, "\n--- RETRIEVAL ---\n")
					fmt.Fprintf(&buf, "MRR: %.2f  Recall@2: %.2f  Confusion: %d\n", rm.MRR, rm.RecallAt2, len(rm.ConfusedColumns))
					if len(rm.Searches) > 0 {
						fmt.Fprintf(&buf, "\nSearches:\n")
						for i, s := range rm.Searches {
							domain := s.Domain
							if domain == "" {
								domain = "(all)"
							}
							fmt.Fprintf(&buf, "  %d. q=%q domain=%s → %v\n", i+1, s.Query, domain, s.Slugs)
						}
					}
					if len(rm.Resolves) > 0 {
						fmt.Fprintf(&buf, "\nResolves:\n")
						for _, slug := range rm.Resolves {
							fmt.Fprintf(&buf, "  - %s\n", slug)
						}
					}
					if len(rm.ConfusedColumns) > 0 {
						fmt.Fprintf(&buf, "\nConfused columns used:\n")
						for _, c := range rm.ConfusedColumns {
							fmt.Fprintf(&buf, "  ⚠ %s\n", c)
						}
					}
				}
			}
			fmt.Fprintf(&buf, "\n--- TRACE ---\n\n")

			for _, ev := range cond.result.Trace {
				renderTraceEvent(&buf, ev)
			}

			os.WriteFile(path, []byte(buf.String()), 0o644)
		}
	}
}

// renderTraceEvent writes a human-readable representation of a trace event.
func renderTraceEvent(buf *strings.Builder, ev TraceEvent) {
	switch ev.Type {
	case "assistant":
		var msg struct {
			Content []struct {
				Type  string          `json:"type"`
				Text  string          `json:"text,omitempty"`
				Name  string          `json:"name,omitempty"`
				Input json.RawMessage `json:"input,omitempty"`
			} `json:"content"`
		}
		if err := json.Unmarshal(ev.Message, &msg); err == nil {
			for _, block := range msg.Content {
				switch block.Type {
				case "text":
					if block.Text != "" {
						fmt.Fprintf(buf, "[ASSISTANT]\n%s\n\n", block.Text)
					}
				case "tool_use":
					var input map[string]interface{}
					json.Unmarshal(block.Input, &input)
					fmt.Fprintf(buf, "[TOOL CALL: %s]\n", block.Name)
					if cmd, ok := input["command"]; ok {
						fmt.Fprintf(buf, "  $ %s\n", cmd)
					} else {
						inputJSON, _ := json.MarshalIndent(input, "  ", "  ")
						fmt.Fprintf(buf, "  %s\n", inputJSON)
					}
					fmt.Fprintln(buf)
				}
			}
		}

	case "user":
		// Tool results come as "user" type events with tool_use_result at top level.
		if ev.ToolUseResult != nil && ev.ToolUseResult.Stdout != "" {
			writeToolOutput(buf, ev.ToolUseResult.Stdout)
		}

	case "result":
		fmt.Fprintf(buf, "[FINAL ANSWER]\n%s\n", ev.Result)
	}
}

func writeToolOutput(buf *strings.Builder, output string) {
	lines := strings.Split(output, "\n")
	if len(lines) > 50 {
		for _, l := range lines[:20] {
			fmt.Fprintf(buf, "  > %s\n", l)
		}
		fmt.Fprintf(buf, "  > ... (%d lines truncated) ...\n", len(lines)-40)
		for _, l := range lines[len(lines)-20:] {
			fmt.Fprintf(buf, "  > %s\n", l)
		}
	} else {
		for _, l := range lines {
			fmt.Fprintf(buf, "  > %s\n", l)
		}
	}
	fmt.Fprintln(buf)
}

func formatTokens(n int) string {
	if n >= 1_000_000 {
		return fmt.Sprintf("%.1fM", float64(n)/1_000_000)
	}
	if n >= 1_000 {
		return fmt.Sprintf("%.0fK", float64(n)/1_000)
	}
	return fmt.Sprintf("%d", n)
}

func truncate(s string, n int) string {
	if len(s) <= n {
		return s
	}
	return s[:n] + "..."
}

// formatSearchLog extracts query and domain from a curl search command.
// "curl 'http://localhost:8091/.../search?q=outstanding+balance&domain=finance_events&limit=2'" → "q=outstanding balance domain=finance_events"
func formatSearchLog(cmd string) string {
	// Extract URL.
	urlRe := regexp.MustCompile(`https?://[^\s'"]+`)
	m := urlRe.FindString(cmd)
	if m == "" {
		return truncate(cmd, 80)
	}
	u, err := url.Parse(m)
	if err != nil {
		return truncate(cmd, 80)
	}
	q := strings.ReplaceAll(u.Query().Get("q"), "+", " ")
	domain := u.Query().Get("domain")
	if q == "" {
		return truncate(cmd, 80)
	}
	if domain != "" {
		return fmt.Sprintf("search(%s) domain=%s", q, domain)
	}
	return fmt.Sprintf("search(%s)", q)
}

// formatSQLLog extracts the SQL query, stripping the sqlite3 path prefix.
// "sqlite3 /long/path/to/db.sqlite "SELECT COUNT(*)..."" → "SELECT COUNT(*)..."
func formatSQLLog(cmd string) string {
	// Find the SQL part after the .sqlite path.
	if i := strings.Index(cmd, ".sqlite"); i >= 0 {
		rest := cmd[i+len(".sqlite"):]
		rest = strings.TrimSpace(rest)
		rest = strings.Trim(rest, "\"'")
		rest = strings.TrimSpace(rest)
		if rest == "" {
			return "sqlite3 (no query)"
		}
		// Collapse whitespace.
		rest = regexp.MustCompile(`\s+`).ReplaceAllString(rest, " ")
		return truncate(rest, 80)
	}
	return truncate(cmd, 80)
}

// extractSQLColumns finds column names used in SELECT/WHERE clauses from the agent's final SQL query.
// Returns a deduplicated list of column names from the last SQL command in the trace.
func extractSQLColumns(trace []TraceEvent) []string {
	// Check if there's any SQL at all using the shared helper.
	if gatherSQLFromTrace(trace) == "" {
		return nil
	}

	// Find the last SQL command with SELECT/COUNT (the one that produced the answer).
	var lastSQL string
	for _, ev := range trace {
		if ev.Type != "assistant" {
			continue
		}
		for _, cmd := range extractCommands(ev) {
			if strings.Contains(cmd, "sqlite3") && (strings.Contains(strings.ToUpper(cmd), "SELECT") || strings.Contains(strings.ToUpper(cmd), "COUNT")) {
				lastSQL = cmd
			}
		}
	}
	if lastSQL == "" {
		return nil
	}

	// Extract the SQL part after the .sqlite path.
	if i := strings.Index(lastSQL, ".sqlite"); i >= 0 {
		lastSQL = lastSQL[i+len(".sqlite"):]
	}
	lastSQL = strings.Trim(strings.TrimSpace(lastSQL), "\"'")

	// Match column-like identifiers: word chars with underscores, excluding SQL keywords and table names.
	sqlKeywords := map[string]bool{
		"select": true, "from": true, "where": true, "and": true, "or": true, "not": true,
		"count": true, "sum": true, "avg": true, "round": true, "abs": true, "max": true, "min": true,
		"as": true, "is": true, "null": true, "in": true, "between": true, "like": true,
		"group": true, "by": true, "order": true, "having": true, "limit": true, "distinct": true,
		"case": true, "when": true, "then": true, "else": true, "end": true, "cast": true,
		"join": true, "on": true, "inner": true, "left": true, "right": true, "outer": true,
		"with": true, "union": true, "all": true, "exists": true, "asc": true, "desc": true,
	}
	tableNames := map[string]bool{
		"engineering_events": true, "finance_events": true, "hr_events": true,
		"legal_events": true, "marketing_events": true, "product_events": true,
		"sales_events": true, "support_events": true,
	}

	re := regexp.MustCompile(`\b([a-z][a-z0-9_]*)\b`)
	seen := make(map[string]bool)
	var cols []string
	for _, m := range re.FindAllString(strings.ToLower(lastSQL), -1) {
		if sqlKeywords[m] || tableNames[m] || seen[m] || len(m) < 3 {
			continue
		}
		// Skip pure numbers and common non-column tokens.
		if _, err := strconv.Atoi(m); err == nil {
			continue
		}
		seen[m] = true
		cols = append(cols, m)
	}
	return cols
}

// writeMCPConfig writes a temporary MCP config file for Claude Code to use.
func writeMCPConfig(serverBin, defsPath string, searchLimit int) (string, error) {
	dbURL := os.Getenv("OCTOPODUS_DATABASE_URL")
	if dbURL == "" {
		dbURL = "postgres://octopodus:octopodus@localhost:5433/octopodus?sslmode=disable"
	}
	embedURL := os.Getenv("OCTOPODUS_EMBEDDING_URL")
	if embedURL == "" {
		embedURL = "http://localhost:8081"
	}
	cfg := map[string]any{
		"mcpServers": map[string]any{
			"ctx": map[string]any{
				"command": serverBin,
				"args":    []string{"--mcp"},
				"env": map[string]string{
					"OCTOPODUS_COLUMN_DEFS":       defsPath,
					"OCTOPODUS_DATABASE_URL":      dbURL,
					"OCTOPODUS_SEARCH_MAX_LIMIT":  fmt.Sprintf("%d", searchLimit),
					"OCTOPODUS_EMBEDDING_ENABLED": "true",
					"OCTOPODUS_EMBEDDING_URL":     embedURL,
				},
			},
		},
	}

	f, err := os.CreateTemp("", "mcp-config-*.json")
	if err != nil {
		return "", err
	}
	defer f.Close()

	data, _ := json.MarshalIndent(cfg, "", "  ")
	if _, err := f.Write(data); err != nil {
		return "", err
	}
	return f.Name(), nil
}

// countAPICallsFromTrace counts context engine API calls from the trace.
// Supports both MCP tool_use events and legacy curl commands.
func countAPICallsFromTrace(trace []TraceEvent) ServerCalls {
	var calls ServerCalls
	for _, ev := range trace {
		if ev.Type != "assistant" {
			continue
		}

		// MCP tool calls.
		for _, tc := range extractMCPToolCalls(ev) {
			switch tc.Name {
			case "mcp__ctx__resolve":
				var input struct {
					Query string `json:"query"`
					Slug  string `json:"slug"`
				}
				json.Unmarshal(tc.Input, &input)
				if input.Query != "" {
					calls.Searches++
				} else {
					calls.Resolves++
				}
			case "mcp__ctx__execute":
				calls.Executes++
			}
		}

		// Legacy: curl commands.
		for _, cmd := range extractCommands(ev) {
			if !strings.Contains(cmd, "curl") {
				continue
			}
			if searchURLRe.MatchString(cmd) {
				calls.Searches++
			} else if resolveURLRe.MatchString(cmd) {
				calls.Resolves++
			} else if strings.Contains(cmd, "/execute") {
				calls.Executes++
			} else if strings.Contains(cmd, "/publish") {
				calls.Publishes++
			}
		}
	}
	return calls
}

// loadSlugToDBCol loads column_mapping.json and builds a slug -> DB column name map.
// The mapping file maps friendly_name -> db_column. We need slug -> db_col_name (just the column part).
func loadSlugToDBCol(path string) map[string]string {
	data, err := os.ReadFile(path)
	if err != nil {
		log.Printf("warning: could not load column mapping: %s", err)
		return nil
	}
	var mapping map[string]string
	if err := json.Unmarshal(data, &mapping); err != nil {
		log.Printf("warning: could not parse column mapping: %s", err)
		return nil
	}

	result := make(map[string]string)
	for friendly, dbCol := range mapping {
		parts := strings.SplitN(friendly, ".", 2)
		if len(parts) != 2 {
			continue
		}
		dbParts := strings.SplitN(dbCol, ".", 2)
		if len(dbParts) != 2 {
			continue
		}
		dbColName := dbParts[1]

		// Map from human-readable slug (col-domain-friendly-name).
		humanSlug := "col-" + strings.ReplaceAll(parts[0], "_", "-") + "-" + strings.ReplaceAll(parts[1], "_", "-")
		result[humanSlug] = dbColName

		// Also map from real slug (col-domain-db-col-name) for definitions-based slugs.
		realSlug := "col-" + strings.ReplaceAll(dbParts[0], "_", "-") + "-" + strings.ReplaceAll(dbParts[1], "_", "-")
		result[realSlug] = dbColName
	}
	return result
}
