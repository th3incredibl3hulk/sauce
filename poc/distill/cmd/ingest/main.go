package main

import (
	"context"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/collibra/distill/extract"
	"github.com/collibra/distill/graph"
	"github.com/collibra/distill/schema"
	"github.com/spf13/cobra"
)

func main() {
	root := &cobra.Command{
		Use:   "ingest",
		Short: "Ingest documents into the CE knowledge graph",
		Long: `Reads source documents, extracts entities using an LLM,
and writes them as Entity/Evidence/EntityType nodes to the CE Postgres graph.

Supports Anthropic and OpenAI. Pass multiple keys to round-robin across providers.`,
	}

	var (
		databaseURL  string
		projectID    string
		apiKey       string
		openaiKey    string
		model        string
		openaiModel  string
		workers      int
		dryRun       bool
		useCase      string
		embedURL     string
		simThreshold float64
		ontologyName string
		ontologyFile string
	)

	root.PersistentFlags().StringVar(&databaseURL, "database-url", envOr("CE_DATABASE_URL", "postgres://ce:ce@localhost:5432/ce?sslmode=disable"), "CE Postgres connection URL")
	root.PersistentFlags().StringVar(&projectID, "project", envOr("DISTILL_PROJECT_ID", ""), "Project ID")
	root.PersistentFlags().StringVar(&apiKey, "api-key", envOr("ANTHROPIC_API_KEY", ""), "Anthropic API key")
	root.PersistentFlags().StringVar(&openaiKey, "openai-key", envOr("OPENAI_API_KEY", ""), "OpenAI API key")
	root.PersistentFlags().StringVar(&model, "model", envOr("DISTILL_MODEL", "claude-haiku-4-5-20251001"), "Anthropic model")
	root.PersistentFlags().StringVar(&openaiModel, "openai-model", envOr("DISTILL_OPENAI_MODEL", "gpt-4.1-mini"), "OpenAI model")
	root.PersistentFlags().IntVar(&workers, "workers", intEnvOr("DISTILL_WORKERS", 8), "Parallel extraction workers")
	root.PersistentFlags().BoolVar(&dryRun, "dry-run", false, "Extract but don't write")
	root.PersistentFlags().StringVar(&useCase, "use-case", envOr("DISTILL_USE_CASE", ""), "Use-case description for entity classification (e.g. 'solar panel monitoring')")
	root.PersistentFlags().StringVar(&embedURL, "embed-url", envOr("CE_EMBEDDING_URL", "http://127.0.0.1:8081"), "Embedding sidecar URL for dedup (empty to disable)")
	root.PersistentFlags().Float64Var(&simThreshold, "sim-threshold", 0.98, "Cosine similarity threshold for embedding dedup (0.0-1.0)")
	root.PersistentFlags().StringVar(&ontologyName, "ontology", "", "Use a builtin ontology: 'analytics' for the analytics agent ontology")
	root.PersistentFlags().StringVar(&ontologyFile, "ontology-file", "", "Load ontology from a YAML file (overrides --ontology)")

	buildPool := func() *extract.Pool {
		var extractors []*extract.Extractor
		if apiKey != "" {
			extractors = append(extractors, extract.NewExtractor(apiKey, model))
		}
		if openaiKey != "" {
			extractors = append(extractors, extract.NewOpenAIExtractor(openaiKey, openaiModel))
		}
		if len(extractors) == 0 {
			slog.Error("at least one of --api-key (Anthropic) or --openai-key (OpenAI) is required")
			os.Exit(1)
		}
		return extract.NewPool(extractors)
	}

	runIngest := func(paths []string) error {
		if projectID == "" {
			return fmt.Errorf("--project is required")
		}
		pool := buildPool()
		ctx := context.Background()

		// Resolve ontology early and thread it through the whole pipeline.
		ont, err := resolveOntology(ontologyFile, ontologyName)
		if err != nil {
			return err
		}
		pool.SetOntology(ont)

		return ingestToGraph(ctx, pool, databaseURL, projectID, apiKey, model, paths, dryRun, workers, useCase, embedURL, simThreshold, ont)
	}

	filesCmd := &cobra.Command{
		Use:   "files [paths...]",
		Short: "Ingest one or more files",
		Args:  cobra.MinimumNArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			return runIngest(args)
		},
	}

	dirCmd := &cobra.Command{
		Use:   "dir [path]",
		Short: "Ingest all supported files in a directory",
		Args:  cobra.ExactArgs(1),
		RunE: func(cmd *cobra.Command, args []string) error {
			var paths []string
			filepath.Walk(args[0], func(path string, info os.FileInfo, err error) error {
				if err != nil || info.IsDir() {
					return err
				}
				if isSupported(path) {
					paths = append(paths, path)
				}
				return nil
			})
			return runIngest(paths)
		},
	}

	root.AddCommand(filesCmd, dirCmd)
	if err := root.Execute(); err != nil {
		os.Exit(1)
	}
}

func ingestToGraph(ctx context.Context, pool *extract.Pool, dbURL, projectID, apiKey, model string, paths []string, dryRun bool, workers int, useCase, embedURL string, simThreshold float64, ont *schema.Ontology) error {
	if dryRun {
		return ingestDryRun(ctx, pool, paths, workers)
	}

	totalStart := time.Now()

	gw, err := graph.NewWriter(ctx, dbURL, projectID)
	if err != nil {
		return err
	}
	defer gw.Close()

	// Enable embedding-based dedup if sidecar is reachable.
	if embedURL != "" {
		gw.EnableDedup(embedURL, simThreshold)
		slog.Info("embedding dedup enabled", "url", embedURL, "threshold", simThreshold)
	}

	if err := gw.EnsureProject(ctx, projectID, "", ont.OutputConfig()); err != nil {
		return fmt.Errorf("ensure project: %w", err)
	}

	existing := &syncStringSlice{}
	names, err := gw.ListExistingEntities(ctx)
	if err != nil {
		slog.Warn("could not list existing entities", "err", err)
	} else {
		for _, n := range names {
			existing.append(n)
		}
		slog.Info("loaded existing entities for dedup", "count", existing.len())
	}

	if useCase != "" {
		slog.Info("generating extraction brief", "use_case", useCase)
		brief, err := pool.GenerateBrief(ctx, useCase)
		if err != nil {
			slog.Warn("brief generation failed, falling back to intent", "err", err)
			pool.SetIntent(useCase)
		} else {
			pool.SetBrief(brief)
			slog.Info("brief generated",
				"extract_categories", len(brief.Extract),
				"ignore_categories", len(brief.Ignore),
				"tags", len(brief.Tags),
				"domain", brief.DomainSlug,
			)
			for _, tag := range brief.Tags {
				slog.Info("  tag", "name", tag.Name, "type", tag.Type, "description", tag.Description)
			}
		}
	}

	// Phase 1: Extract entities from documents and write to graph.
	phase1Start := time.Now()
	slog.Info("phase 1: extracting entities", "files", len(paths), "workers", workers, "providers", pool.Len())

	var filesProcessed, filesSkipped, extractErrors syncCounter
	sem := make(chan struct{}, workers)
	var wg sync.WaitGroup

	for _, path := range paths {
		wg.Add(1)
		sem <- struct{}{}
		go func(p string) {
			defer wg.Done()
			defer func() { <-sem }()

			ex := pool.Pick()
			content, err := os.ReadFile(p)
			if err != nil {
				slog.Error("read file", "path", p, "err", err)
				extractErrors.inc()
				return
			}
			text := string(content)
			if strings.TrimSpace(text) == "" {
				filesSkipped.inc()
				return
			}

			docSlug, docErr := gw.EnsureDocument(ctx, p)
			if docErr != nil {
				slog.Warn("ensure document node", "path", p, "err", docErr)
			}
			_ = docSlug

			slog.Info("extracting", "path", filepath.Base(p), "bytes", len(content), "provider", ex.Provider())
			result, err := ex.Extract(ctx, text, existing.snapshot())
			if err != nil {
				slog.Error("extract", "path", p, "err", err)
				extractErrors.inc()
				return
			}
			filesProcessed.inc()
			slog.Info("extracted", "path", filepath.Base(p), "entities", len(result.Concepts))

			for _, concept := range result.Concepts {
				if err := gw.WriteEntity(ctx, concept, p); err != nil {
					slog.Error("write entity", "name", concept.Name, "err", err)
					continue
				}
				existing.append(concept.Name)
			}
		}(path)
	}
	wg.Wait()
	phase1Dur := time.Since(phase1Start)

	slog.Info("phase 1 complete",
		"files_processed", filesProcessed.val(),
		"files_skipped", filesSkipped.val(),
		"errors", extractErrors.val(),
		"new_entities", gw.DedupStats.NewEntities,
		"alias_merges", gw.DedupStats.AliasMerges,
		"embedding_merges", gw.DedupStats.EmbeddingMerges,
		"elapsed", phase1Dur.Round(time.Millisecond),
	)

	// Ensure Table entities exist from DDL files and entity properties.
	var ddlPaths []string
	for _, p := range paths {
		ext := strings.ToLower(filepath.Ext(p))
		if ext == ".sql" || ext == ".txt" {
			ddlPaths = append(ddlPaths, p)
		}
	}
	gw.EnsureTables(ctx, ddlPaths)

	// Phase 2: Ontologist — embed, discover edges, derive entity types, classify, lift.
	phase2Start := time.Now()
	slog.Info("phase 2: ontologist pipeline")
	ontCfg := graph.OntologistConfig{
		APIKey:       apiKey,
		Model:        model,
		UseCase:      useCase,
		SimThreshold: simThreshold,
	}
	if len(ont.EntityTypes) > 0 {
		ontCfg.FixedOntology = ont
		ontCfg.SimThreshold = 0.4
		slog.Info("using fixed ontology", "name", ont.Name, "sim_threshold", ontCfg.SimThreshold)
	}
	ontologist := graph.NewOntologist(gw.Pool(), projectID, ontCfg)
	ontResult, err := ontologist.Run(ctx)
	if err != nil {
		return fmt.Errorf("ontologist: %w", err)
	}
	phase2Dur := time.Since(phase2Start)

	// Deterministic text-match linking between entities.
	// Runs AFTER ontologist so isA edges exist for ontology-aware edge typing.
	gw.LinkEntities(ctx, ont)

	// Final summary
	summary, _ := gw.Summary(ctx)
	totalDur := time.Since(totalStart)

	fmt.Println()
	fmt.Println("╔══════════════════════════════════════════════════════════════╗")
	fmt.Println("║                     INGEST COMPLETE                         ║")
	fmt.Println("╠══════════════════════════════════════════════════════════════╣")
	fmt.Printf("║  Project:    %-47s║\n", projectID)
	if useCase != "" {
		uc := useCase
		if len(uc) > 47 {
			uc = uc[:44] + "..."
		}
		fmt.Printf("║  Use case:   %-47s║\n", uc)
	}
	fmt.Println("╠══════════════════════════════════════════════════════════════╣")
	fmt.Println("║  PHASE 1 — Extraction                                      ║")
	fmt.Printf("║    Files processed:  %-6d  Skipped: %-6d  Errors: %-6d ║\n",
		filesProcessed.val(), filesSkipped.val(), extractErrors.val())
	fmt.Printf("║    New entities:     %-39d║\n", gw.DedupStats.NewEntities)
	fmt.Printf("║    Alias merges:     %-39d║\n", gw.DedupStats.AliasMerges)
	fmt.Printf("║    Embedding merges: %-39d║\n", gw.DedupStats.EmbeddingMerges)
	fmt.Printf("║    Duration:         %-39s║\n", phase1Dur.Round(time.Millisecond))
	fmt.Println("║                                                             ║")
	fmt.Println("║  PHASE 2 — Ontologist                                      ║")
	if ontResult != nil {
		fmt.Printf("║    Entities embedded:  %-37d║\n", ontResult.EntitiesEmbedded)
		fmt.Printf("║    Candidate pairs:    %-37d║\n", ontResult.CandidatePairs)
		fmt.Printf("║    Edges created:      %-37d║\n", ontResult.EdgesCreated)
		fmt.Printf("║    Entity types:       %-37d║\n", len(ontResult.EntityTypes))
		fmt.Printf("║    Entities typed:     %-37d║\n", ontResult.EntitiesTyped)
		fmt.Printf("║    Ontology edges:     %-37d║\n", ontResult.OntologyEdges)
	}
	fmt.Printf("║    Duration:         %-39s║\n", phase2Dur.Round(time.Millisecond))
	fmt.Println("╠══════════════════════════════════════════════════════════════╣")
	fmt.Println("║  GRAPH STATE                                                ║")
	if summary != nil {
		fmt.Printf("║    Entities:   %-45d║\n", summary.TotalEntities)
		fmt.Printf("║    Evidence:   %-45d║\n", summary.TotalEvidence)
		fmt.Printf("║    Documents:  %-45d║\n", summary.TotalDocuments)

		if len(summary.EntityTypes) > 0 {
			fmt.Println("║                                                             ║")
			fmt.Println("║  ENTITY TYPES                                               ║")
			typeNames := make([]string, 0, len(summary.EntityTypes))
			for name := range summary.EntityTypes {
				typeNames = append(typeNames, name)
			}
			sort.Slice(typeNames, func(i, j int) bool {
				return summary.EntityTypes[typeNames[i]] > summary.EntityTypes[typeNames[j]]
			})
			for _, name := range typeNames {
				cnt := summary.EntityTypes[name]
				samples := summary.SampleEntities[name]
				label := name
				if len(label) > 25 {
					label = label[:22] + "..."
				}
				fmt.Printf("║    %-25s %3d entities", label, cnt)
				if len(samples) > 0 {
					preview := strings.Join(samples, ", ")
					maxLen := 28
					if len(preview) > maxLen {
						preview = preview[:maxLen-3] + "..."
					}
					fmt.Printf("  (%s)", preview)
					pad := maxLen + 4 - len(preview) - 4
					if pad < 0 {
						pad = 0
					}
					fmt.Printf("%*s║\n", pad, "")
				} else {
					fmt.Printf("%*s║\n", 30, "")
				}
			}
		}

		if len(summary.EdgeTypes) > 0 {
			fmt.Println("║                                                             ║")
			fmt.Println("║  EDGE TYPES                                                 ║")
			edgeNames := make([]string, 0, len(summary.EdgeTypes))
			for name := range summary.EdgeTypes {
				edgeNames = append(edgeNames, name)
			}
			sort.Slice(edgeNames, func(i, j int) bool {
				return summary.EdgeTypes[edgeNames[i]] > summary.EdgeTypes[edgeNames[j]]
			})
			for _, name := range edgeNames {
				cnt := summary.EdgeTypes[name]
				fmt.Printf("║    %-25s %3d edges%*s║\n", name, cnt, 24, "")
			}
		}
	}
	fmt.Println("╠══════════════════════════════════════════════════════════════╣")
	fmt.Printf("║  Total duration: %-43s║\n", totalDur.Round(time.Millisecond))
	fmt.Println("╚══════════════════════════════════════════════════════════════╝")

	return nil
}

func ingestDryRun(ctx context.Context, pool *extract.Pool, paths []string, workers int) error {
	existing := &syncStringSlice{}
	slog.Info("dry-run extraction", "files", len(paths), "workers", workers, "providers", pool.Len())

	sem := make(chan struct{}, workers)
	var wg sync.WaitGroup

	for _, path := range paths {
		wg.Add(1)
		sem <- struct{}{}
		go func(p string) {
			defer wg.Done()
			defer func() { <-sem }()

			ex := pool.Pick()
			content, err := os.ReadFile(p)
			if err != nil {
				slog.Error("read", "path", p, "err", err)
				return
			}
			text := string(content)
			if strings.TrimSpace(text) == "" {
				return
			}

			slog.Info("extracting", "path", filepath.Base(p), "bytes", len(content), "provider", ex.Provider(), "model", ex.Model())
			result, err := ex.Extract(ctx, text, existing.snapshot())
			if err != nil {
				slog.Error("extract", "path", p, "err", err)
				return
			}
			slog.Info("extracted", "path", filepath.Base(p), "entities", len(result.Concepts), "provider", ex.Provider())

			for _, c := range result.Concepts {
				fmt.Printf("\n[%s] %s\n  %s\n", c.Domain, c.Name, c.Definition)
				fmt.Printf("  aliases:    %v\n", c.Aliases)
				for _, k := range c.SortedPropertyKeys() {
					fmt.Printf("  %-10s: %v\n", k, c.Properties[k])
				}
				existing.append(c.Name)
			}
		}(path)
	}
	wg.Wait()
	return nil
}

type syncStringSlice struct {
	mu    sync.RWMutex
	items []string
}

func (s *syncStringSlice) append(val string) {
	s.mu.Lock()
	s.items = append(s.items, val)
	s.mu.Unlock()
}

func (s *syncStringSlice) snapshot() []string {
	s.mu.RLock()
	defer s.mu.RUnlock()
	cp := make([]string, len(s.items))
	copy(cp, s.items)
	return cp
}

func (s *syncStringSlice) len() int {
	s.mu.RLock()
	defer s.mu.RUnlock()
	return len(s.items)
}

type syncCounter struct {
	mu sync.Mutex
	n  int
}

func (c *syncCounter) inc() {
	c.mu.Lock()
	c.n++
	c.mu.Unlock()
}

func (c *syncCounter) val() int {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.n
}

func isSupported(path string) bool {
	ext := strings.ToLower(filepath.Ext(path))
	switch ext {
	case ".md", ".txt", ".yaml", ".yml", ".json", ".sql", ".py", ".csv":
		return true
	}
	return false
}

func resolveOntology(file, name string) (*schema.Ontology, error) {
	if file != "" {
		ont, err := schema.LoadOntologyFile(file)
		if err != nil {
			return nil, fmt.Errorf("load ontology file: %w", err)
		}
		slog.Info("loaded ontology from file", "path", file, "name", ont.Name, "version", ont.Version)
		return ont, nil
	}
	switch name {
	case "analytics", "analytics-agent":
		return schema.AnalyticsOntology, nil
	case "", "default", "context":
		return schema.DefaultOntology, nil
	default:
		return nil, fmt.Errorf("unknown ontology %q (available: analytics-agent, default; or use --ontology-file)", name)
	}
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}

func intEnvOr(key string, fallback int) int {
	v := os.Getenv(key)
	if v == "" {
		return fallback
	}
	var n int
	if _, err := fmt.Sscanf(v, "%d", &n); err == nil {
		return n
	}
	return fallback
}
