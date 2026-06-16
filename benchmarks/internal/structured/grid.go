package main

import (
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

// GridConfig defines the hyperparameter search space.
type GridConfig struct {
	Description   string         `json:"description"`
	BaseCondition string         `json:"base_condition"`
	Parameters    GridParameters `json:"parameters"`
	FastProblems  []string       `json:"fast_problems"`
}

// GridParameters holds the parameter axes to sweep.
type GridParameters struct {
	SearchLimit []int    `json:"search_limit"`
	SearchMode  []string `json:"search_mode"`
	Enhance     []bool   `json:"enhance"`
}

// GridCombo is one specific parameter combination.
type GridCombo struct {
	SearchLimit int    `json:"search_limit"`
	SearchMode  string `json:"search_mode"`
	Enhance     bool   `json:"enhance"`
}

// GridComboResult holds eval metrics for one parameter combination.
type GridComboResult struct {
	Combo         GridCombo `json:"combo"`
	Correct       int       `json:"correct"`
	Total         int       `json:"total"`
	Accuracy      float64   `json:"accuracy"`
	AvgMRR        float64   `json:"avg_mrr"`
	AvgRecallAt2  float64   `json:"avg_recall_at_2"`
	ConfusionRate float64   `json:"confusion_rate"`
	TotalCostUSD  float64   `json:"total_cost_usd"`
	TotalTokens   int       `json:"total_tokens"`
	WallTime      float64   `json:"wall_time_seconds"`
}

// GridOutput is the full grid eval result.
type GridOutput struct {
	Timestamp  string            `json:"timestamp"`
	BaseConfig EvalConfig        `json:"base_config"`
	GridConfig GridConfig        `json:"grid_config"`
	TotalWall  float64           `json:"total_wall_seconds"`
	Combos     []GridComboResult `json:"combos"`
}

func loadGridConfig(path string) (GridConfig, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return GridConfig{}, fmt.Errorf("read grid config: %w", err)
	}
	var gc GridConfig
	if err := json.Unmarshal(data, &gc); err != nil {
		return GridConfig{}, fmt.Errorf("parse grid config: %w", err)
	}
	return gc, nil
}

// expandGrid produces all parameter combinations, sorted by search_mode
// to minimize server restarts.
func expandGrid(params GridParameters) []GridCombo {
	var combos []GridCombo
	for _, sm := range params.SearchMode {
		for _, sl := range params.SearchLimit {
			for _, en := range params.Enhance {
				combos = append(combos, GridCombo{
					SearchLimit: sl,
					SearchMode:  sm,
					Enhance:     en,
				})
			}
		}
	}
	return combos
}

// applyCombo overrides the base config with grid combo values.
func applyCombo(base EvalConfig, combo GridCombo) EvalConfig {
	cfg := base
	cfg.SearchLimit = combo.SearchLimit
	if combo.Enhance {
		// Modify the hint to add ?enhance=true to resolve URL examples.
		cfg.WithDefsHint = strings.ReplaceAll(cfg.WithDefsHint,
			"concepts/col-finance-events-amt-func'",
			"concepts/col-finance-events-amt-func?enhance=true'")
	}
	return cfg
}

// comboLabel returns a short human-readable label for a combo.
func comboLabel(c GridCombo) string {
	en := "no_enh"
	if c.Enhance {
		en = "enh"
	}
	return fmt.Sprintf("limit=%d %s %s", c.SearchLimit, c.SearchMode, en)
}

// printGridSummary prints a comparison table of all grid combo results.
func printGridSummary(results []GridComboResult) {
	fmt.Println()
	fmt.Println("  ┌─────────────────────────────────────────────────────────────────────────────────────┐")
	fmt.Println("  │                           GRID SEARCH RESULTS                                      │")
	fmt.Println("  ├──────────────────────────┬──────────┬───────┬────────┬──────────┬─────────┬─────────┤")
	fmt.Println("  │ Combo                    │ Accuracy │  MRR  │ R@2    │ Confuse  │  Cost   │  Time   │")
	fmt.Println("  ├──────────────────────────┼──────────┼───────┼────────┼──────────┼─────────┼─────────┤")

	// Find best values for highlighting.
	bestAcc, bestMRR, bestR2, bestConf, bestCost := 0.0, 0.0, 0.0, 100.0, 1e9
	for _, r := range results {
		if r.Accuracy > bestAcc {
			bestAcc = r.Accuracy
		}
		if r.AvgMRR > bestMRR {
			bestMRR = r.AvgMRR
		}
		if r.AvgRecallAt2 > bestR2 {
			bestR2 = r.AvgRecallAt2
		}
		if r.ConfusionRate < bestConf {
			bestConf = r.ConfusionRate
		}
		if r.TotalCostUSD < bestCost {
			bestCost = r.TotalCostUSD
		}
	}

	for _, r := range results {
		label := comboLabel(r.Combo)
		accMark := " "
		if r.Accuracy == bestAcc {
			accMark = "*"
		}
		mrrMark := " "
		if r.AvgMRR == bestMRR {
			mrrMark = "*"
		}
		r2Mark := " "
		if r.AvgRecallAt2 == bestR2 {
			r2Mark = "*"
		}
		confMark := " "
		if r.ConfusionRate == bestConf {
			confMark = "*"
		}
		costMark := " "
		if r.TotalCostUSD == bestCost {
			costMark = "*"
		}

		fmt.Printf("  │ %-24s │ %3d/%d %s │ %.3f%s│ %.3f %s│ %5.0f%%%s  │ $%5.2f%s│ %5.0fs  │\n",
			label,
			r.Correct, r.Total, accMark,
			r.AvgMRR, mrrMark,
			r.AvgRecallAt2, r2Mark,
			r.ConfusionRate, confMark,
			r.TotalCostUSD, costMark,
			r.WallTime)
	}

	fmt.Println("  └──────────────────────────┴──────────┴───────┴────────┴──────────┴─────────┴─────────┘")
	fmt.Println("  * = best in column")

	// Print recommended combo (copy to avoid mutating caller's slice).
	ranked := make([]GridComboResult, len(results))
	copy(ranked, results)
	sort.Slice(ranked, func(i, j int) bool {
		if ranked[i].Accuracy != ranked[j].Accuracy {
			return ranked[i].Accuracy > ranked[j].Accuracy
		}
		if ranked[i].AvgMRR != ranked[j].AvgMRR {
			return ranked[i].AvgMRR > ranked[j].AvgMRR
		}
		return ranked[i].TotalCostUSD < ranked[j].TotalCostUSD
	})
	if len(ranked) > 0 {
		fmt.Printf("\n  Recommended: %s (%.0f%% accuracy, %.3f MRR, $%.2f)\n",
			comboLabel(ranked[0].Combo), ranked[0].Accuracy*100, ranked[0].AvgMRR, ranked[0].TotalCostUSD)
	}
}

// writeMCPConfigWithMode writes a temp MCP config with specific search_mode and limit.
func writeMCPConfigWithMode(serverBin, defsPath string, searchLimit int, searchMode string) (string, error) {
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
					"OCTOPODUS_SEARCH_MODE":       searchMode,
					"OCTOPODUS_SEARCH_MAX_LIMIT":  fmt.Sprintf("%d", searchLimit),
					"OCTOPODUS_EMBEDDING_ENABLED": "true",
					"OCTOPODUS_EMBEDDING_URL":     embedURL,
				},
			},
		},
	}

	f, err := os.CreateTemp("", "mcp-grid-*.json")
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

// runGrid executes the full hyperparameter grid search.
func runGrid(gridPath string, baseCfg EvalConfig, rootDir string, problems []Problem,
	serverURL, dbPath, defsPath string, dbIsDir bool,
	slugToDBCol map[string]string, fast bool) {

	gc, err := loadGridConfig(gridPath)
	if err != nil {
		log.Fatalf("load grid config: %s", err)
	}

	// In fast mode, filter to fast_problems subset.
	if fast && len(gc.FastProblems) > 0 {
		fastSet := make(map[string]bool)
		for _, id := range gc.FastProblems {
			fastSet[id] = true
		}
		var filtered []Problem
		for _, p := range problems {
			if fastSet[p.ID] {
				filtered = append(filtered, p)
			}
		}
		if len(filtered) > 0 {
			problems = filtered
			log.Printf("Fast mode: using %d problems: %v", len(problems), gc.FastProblems)
		}
	}

	combos := expandGrid(gc.Parameters) // already sorted by search_mode
	log.Printf("Grid: %d combos × %d problems = %d total agent runs",
		len(combos), len(problems), len(combos)*len(problems))

	serverBin := filepath.Join(rootDir, "poc", "octopodus", "bin", "server")
	resultsDir := filepath.Join(rootDir, "eval", "results")
	os.MkdirAll(resultsDir, 0o755)

	gridStart := time.Now()
	var comboResults []GridComboResult

	for ci, combo := range combos {
		label := comboLabel(combo)
		log.Printf("\n━━━ Grid combo %d/%d: %s ━━━", ci+1, len(combos), label)

		cfg := applyCombo(baseCfg, combo)

		// Generate MCP config with combo-specific search_mode and search_limit.
		mcpPath, err := writeMCPConfigWithMode(serverBin, defsPath, combo.SearchLimit, combo.SearchMode)
		if err != nil {
			log.Fatalf("write MCP config: %s", err)
		}
		cfg.MCPConfigPath = mcpPath

		comboStart := time.Now()
		result := runCombo(cfg, combo, problems, serverURL, dbPath, dbIsDir, slugToDBCol)
		result.WallTime = time.Since(comboStart).Seconds()
		os.Remove(mcpPath)

		comboResults = append(comboResults, result)
		log.Printf("  → %d/%d correct, MRR=%.3f, R@2=%.3f, $%.2f, %.0fs",
			result.Correct, result.Total, result.AvgMRR, result.AvgRecallAt2,
			result.TotalCostUSD, result.WallTime)
	}

	totalWall := time.Since(gridStart).Seconds()
	printGridSummary(comboResults)
	fmt.Printf("\n  Total grid time: %.0fs\n", totalWall)

	// Save grid results JSON.
	ts := time.Now().Format("20060102-150405")
	output := GridOutput{
		Timestamp:  ts,
		BaseConfig: baseCfg,
		GridConfig: gc,
		TotalWall:  totalWall,
		Combos:     comboResults,
	}
	data, _ := json.MarshalIndent(output, "", "  ")
	outPath := filepath.Join(resultsDir, fmt.Sprintf("grid-%s.json", ts))
	os.WriteFile(outPath, data, 0o644)
	fmt.Printf("  Grid results saved to %s\n", outPath)
}

// runCombo executes one parameter combination against all problems.
func runCombo(cfg EvalConfig, combo GridCombo, problems []Problem,
	serverURL, dbPath string, dbIsDir bool, slugToDBCol map[string]string) GridComboResult {

	result := GridComboResult{
		Combo: combo,
		Total: len(problems),
	}

	type problemOut struct {
		idx int
		ar  AgentResult
		rm  *RetrievalMetrics
	}

	ch := make(chan problemOut, len(problems))
	sem := make(chan struct{}, cfg.Concurrency)

	for i, prob := range problems {
		go func(idx int, p Problem) {
			sem <- struct{}{}
			defer func() { <-sem }()

			probDBPath := dbPath
			if dbIsDir && p.DBID != "" {
				probDBPath = fmt.Sprintf("%s/%s/%s.sqlite", dbPath, p.DBID, p.DBID)
			}

			ar := runClaudeCode(cfg, probDBPath, p.ID, p.Problem, true, serverURL, false)
			ar.APICalls = countAPICallsFromTrace(ar.Trace)
			ar.Correct, ar.Reason = checkAnswer(ar.Output, p.Answer, p.AnswerType, cfg.AnswerTolerance)

			var rm *RetrievalMetrics
			if len(p.RequiredColumns) > 0 && len(ar.Trace) > 0 {
				metrics := analyzeRetrieval(ar.Trace, p.RequiredColumns, p.ConfusingColumns, slugToDBCol)
				rm = &metrics
			}

			ch <- problemOut{idx: idx, ar: ar, rm: rm}
		}(i, prob)
	}

	var sumMRR, sumRecallAt2 float64
	var retrievalCount, confusedCount int

	for range problems {
		po := <-ch
		if po.ar.Correct {
			result.Correct++
		}
		result.TotalCostUSD += po.ar.CostUSD
		result.TotalTokens += po.ar.InputTokens + po.ar.OutputTokens

		if po.rm != nil {
			retrievalCount++
			sumMRR += po.rm.MRR
			sumRecallAt2 += po.rm.RecallAt2
			if len(po.rm.ConfusedColumns) > 0 {
				confusedCount++
			}
		}
	}

	if result.Total > 0 {
		result.Accuracy = float64(result.Correct) / float64(result.Total)
	}
	if retrievalCount > 0 {
		result.AvgMRR = sumMRR / float64(retrievalCount)
		result.AvgRecallAt2 = sumRecallAt2 / float64(retrievalCount)
		result.ConfusionRate = float64(confusedCount) / float64(retrievalCount) * 100
	}

	return result
}
