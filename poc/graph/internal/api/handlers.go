package api

import (
	"context"
	"encoding/csv"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"math/rand/v2"
	"net/http"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/go-chi/chi/v5"

	"github.com/collibra/context-engine/internal/decompose"
	"github.com/collibra/context-engine/internal/embed"
	"github.com/collibra/context-engine/internal/models"
	"github.com/collibra/context-engine/internal/store"
)

const defaultSearchLimit = 50

func resolveProjectID(r *http.Request) string {
	return r.URL.Query().Get("project_id")
}

func queryInt(r *http.Request, key string, fallback int) int {
	if v, err := strconv.Atoi(r.URL.Query().Get(key)); err == nil {
		return v
	}
	return fallback
}

// edgeOut is the JSON shape for edges in graph responses (camelCase for Glaze).
type edgeOut struct {
	FromSlug   string         `json:"fromSlug"`
	ToSlug     string         `json:"toSlug"`
	Type       string         `json:"type"`
	Properties map[string]any `json:"properties,omitempty"`
}

// --- Graph view ---

func handleGraph(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		pid := resolveProjectID(r)
		nodes, err := s.ListNodes(r.Context(), "", pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}

		type nodeOut struct {
			Slug       string         `json:"slug"`
			Type       string         `json:"type"`
			Properties map[string]any `json:"properties"`
		}
		outNodes := make([]nodeOut, len(nodes))
		for i, n := range nodes {
			outNodes[i] = nodeOut{Slug: n.Slug, Type: string(n.Type), Properties: n.Properties}
		}

		edges, err := s.ListEdges(r.Context(), pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}
		outEdges := make([]edgeOut, 0, len(edges))
		for _, e := range edges {
			outEdges = append(outEdges, edgeOut{
				FromSlug:   e.From,
				ToSlug:     e.To,
				Type:       e.Type,
				Properties: e.Properties,
			})
		}
		RespondJSON(w, http.StatusOK, map[string]any{"nodes": outNodes, "edges": outEdges})
	}
}

func handleOntologyGraph(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		pid := resolveProjectID(r)

		// Query both legacy Class and new EntityType nodes.
		classNodes, err := s.ListNodes(r.Context(), models.NodeTypeClass, pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}
		etNodes, err := s.ListNodes(r.Context(), models.NodeTypeEntityType, pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}
		allClassNodes := append(classNodes, etNodes...)

		classSlugs := make(map[string]bool, len(allClassNodes))
		for _, n := range allClassNodes {
			classSlugs[n.Slug] = true
		}

		type nodeOut struct {
			Slug       string         `json:"slug"`
			Type       string         `json:"type"`
			Properties map[string]any `json:"properties"`
		}
		outNodes := make([]nodeOut, 0, len(allClassNodes))
		for _, n := range allClassNodes {
			outNodes = append(outNodes, nodeOut{Slug: n.Slug, Type: string(n.Type), Properties: n.Properties})
		}

		allEdges, err := s.ListEdges(r.Context(), pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}
		outEdges := make([]edgeOut, 0)
		for _, e := range allEdges {
			if !classSlugs[e.From] || !classSlugs[e.To] {
				continue
			}
			if e.Type == models.EdgeTypeInstanceOf || e.Type == models.EdgeTypeIsA {
				continue
			}
			outEdges = append(outEdges, edgeOut{FromSlug: e.From, ToSlug: e.To, Type: e.Type, Properties: e.Properties})
		}
		RespondJSON(w, http.StatusOK, map[string]any{"nodes": outNodes, "edges": outEdges})
	}
}

func handleGraphViewport(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		pid := q.Get("project_id")
		minX, _ := strconv.ParseFloat(q.Get("minX"), 64)
		maxX, _ := strconv.ParseFloat(q.Get("maxX"), 64)
		minY, _ := strconv.ParseFloat(q.Get("minY"), 64)
		maxY, _ := strconv.ParseFloat(q.Get("maxY"), 64)
		zoom, _ := strconv.ParseFloat(q.Get("zoom"), 64)

		if minX == 0 && maxX == 0 && minY == 0 && maxY == 0 {
			RespondJSON(w, http.StatusOK, map[string]any{"nodes": []any{}, "edges": []any{}})
			return
		}

		nodes, err := s.NodesInViewport(r.Context(), store.ViewportRequest{
			ProjectID: pid, MinX: minX, MaxX: maxX, MinY: minY, MaxY: maxY, Zoom: zoom,
		})
		if err != nil {
			RespondError(w, http.StatusInternalServerError, "viewport query failed", "VIEWPORT_ERROR")
			return
		}

		slugSet := make(map[string]bool, len(nodes))
		for _, n := range nodes {
			slugSet[n.Slug] = true
		}
		var visibleEdges []edgeOut
		if pid != "" {
			edges, _ := s.ListEdges(r.Context(), pid)
			for _, e := range edges {
				if slugSet[e.From] && slugSet[e.To] {
					visibleEdges = append(visibleEdges, edgeOut{
						FromSlug: e.From, ToSlug: e.To, Type: e.Type,
						Properties: e.Properties,
					})
				}
			}
		}
		if visibleEdges == nil {
			visibleEdges = []edgeOut{}
		}
		RespondJSON(w, http.StatusOK, map[string]any{"nodes": nodes, "edges": visibleEdges})
	}
}

func handleComputeLayout(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		// Layout computation is a stub — Glaze handles layout client-side.
		RespondJSON(w, http.StatusOK, map[string]any{"ok": true})
	}
}

func handleDeleteGraph(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		pid := resolveProjectID(r)
		nodes, err := s.ListNodes(r.Context(), "", pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}
		deleted := 0
		for _, n := range nodes {
			if _, err := s.RemoveNode(r.Context(), n.Slug); err == nil {
				deleted++
			}
		}
		RespondJSON(w, http.StatusOK, map[string]any{"deleted": map[string]int{"nodes": deleted}})
	}
}

// --- Search + provenance ---

func handleSearch(s store.Store, embedClient *embed.Client, decClient *decompose.Client) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		pid := resolveProjectID(r)
		query := r.URL.Query().Get("q")
		limit := queryInt(r, "limit", defaultSearchLimit)

		typeFilter := map[string]bool{}
		if t := r.URL.Query().Get("types"); t != "" {
			for _, tt := range strings.Split(t, ",") {
				typeFilter[strings.TrimSpace(tt)] = true
			}
		}

		ctx := r.Context()

		// Decompose the query into targeted sub-queries via LLM.
		subQueries := []string{query}
		if decClient != nil && decClient.Enabled() && decompose.NeedsDecomposition(query) {
			if sq, err := decClient.Decompose(ctx, query); err == nil && len(sq) > 0 {
				subQueries = sq
			}
		}

		slugSet := make(map[string]bool)
		type rankedResult struct {
			store.TextSearchResult
			score float64
		}
		ranked := make([]rankedResult, 0)

		addResult := func(res store.TextSearchResult, score float64) {
			if slugSet[res.Slug] {
				for i := range ranked {
					if ranked[i].Slug == res.Slug {
						ranked[i].score += score
						break
					}
				}
			} else {
				slugSet[res.Slug] = true
				ranked = append(ranked, rankedResult{res, score})
			}
		}

		perQueryLimit := limit * 3
		if len(subQueries) > 1 {
			perQueryLimit = limit * 2
		}

		for _, sq := range subQueries {
			textResults, err := s.SearchByText(ctx, sq, "", "", perQueryLimit, pid)
			if err != nil {
				slog.Warn("text search failed for sub-query", "q", sq, "err", err)
				continue
			}
			for _, tr := range textResults {
				addResult(tr, tr.Score)
			}

			if embedClient != nil && sq != "" {
				vec, err := embedClient.Embed(ctx, sq)
				if err != nil {
					slog.Warn("vector search unavailable", "q", sq, "err", err)
					continue
				}
				vecResults, err := s.SearchByVector(ctx, vec, perQueryLimit, pid)
				if err != nil {
					slog.Warn("vector search failed", "q", sq, "err", err)
					continue
				}
				for _, vr := range vecResults {
					if vr.Score < 0.3 {
						continue
					}
					if slugSet[vr.Slug] {
						for i := range ranked {
							if ranked[i].Slug == vr.Slug {
								ranked[i].score += vr.Score
								break
							}
						}
					} else {
						node, err := s.GetNode(ctx, vr.Slug)
						if err != nil || node == nil {
							continue
						}
						name, _ := node.Properties["name"].(string)
						def, _ := node.Properties["definition"].(string)
						addResult(store.TextSearchResult{
							Slug: node.Slug, Type: string(node.Type),
							Name: name, Definition: def,
							Properties: node.Properties,
						}, vr.Score)
					}
				}
			}
		}

		if len(subQueries) > 1 {
			slog.Info("decomposed search", "original", query, "sub_queries", subQueries, "results", len(ranked))
		}

		// Sort by score descending.
		for i := 1; i < len(ranked); i++ {
			for j := i; j > 0 && ranked[j].score > ranked[j-1].score; j-- {
				ranked[j], ranked[j-1] = ranked[j-1], ranked[j]
			}
		}

		// Load ontology config for the project.
		var ontCfg *models.OntologyConfig
		if pid != "" {
			if proj, err := s.GetProject(ctx, pid); err == nil && proj != nil && proj.OntologyConfig != nil && len(proj.OntologyConfig.ContextFields) > 0 {
				ontCfg = proj.OntologyConfig
			}
		}

		// Collect results with entity type lookups.
		type searchHit struct {
			res        store.TextSearchResult
			score      float64
			entityType string
		}
		var hits []searchHit

		for _, rr := range ranked {
			res := rr.TextSearchResult
			if len(typeFilter) > 0 && !typeFilter[res.Type] {
				continue
			}
			if len(hits) >= limit {
				break
			}

			hit := searchHit{res: res, score: rr.score}

			if res.Type == string(models.NodeTypeEntity) {
				outEdges, _ := s.EdgesFrom(ctx, res.Slug)
				for _, e := range outEdges {
					if e.Type == models.EdgeTypeIsA {
						if typeNode, err := s.GetNode(ctx, e.To); err == nil && typeNode != nil {
							hit.entityType = typeNode.Name()
						}
						break
					}
				}
			}

			hits = append(hits, hit)
		}

		// Context text output when the project has an ontology config.
		if ontCfg != nil {
			var sb strings.Builder
			for i, hit := range hits {
				if i > 0 {
					sb.WriteString("\n---\n")
				}
				sb.WriteString("**")
				sb.WriteString(hit.res.Name)
				sb.WriteString("**")
				if hit.entityType != "" {
					sb.WriteString(" (")
					sb.WriteString(hit.entityType)
					sb.WriteString(")")
				}
				sb.WriteString("\n")
				for _, cf := range ontCfg.ContextFields {
					val := formatPropValue(hit.res.Properties[cf.Key])
					if val == "" {
						continue
					}
					sb.WriteString(cf.Label)
					sb.WriteString(": ")
					sb.WriteString(val)
					sb.WriteString("\n")
				}
				if hit.entityType != "" && len(ontCfg.Skills) > 0 {
					executeSkill(ctx, &sb, hit.res.Slug, hit.entityType, ontCfg.Skills, s)
				}
			}
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
			w.WriteHeader(http.StatusOK)
			w.Write([]byte(sb.String()))
			return
		}

		// JSON fallback when no ontology config.
		out := make([]map[string]any, 0, limit)
		for _, hit := range hits {
			res := hit.res
			entry := map[string]any{
				"slug":       res.Slug,
				"name":       res.Name,
				"type":       res.Type,
				"score":      hit.score,
				"definition": res.Definition,
				"properties": res.Properties,
			}
			if hit.entityType != "" {
				entry["entityType"] = hit.entityType
			}

			if res.Type == string(models.NodeTypeEntity) {
				outEdges, _ := s.EdgesFrom(ctx, res.Slug)
				var evidence []map[string]any
				var related []map[string]any

				for _, e := range outEdges {
					switch e.Type {
					case models.EdgeTypeIsA:
						// already resolved above
					case models.EdgeTypeHasEvidence:
						if evNode, err := s.GetNode(ctx, e.To); err == nil && evNode != nil {
							ev := map[string]any{
								"slug":    evNode.Slug,
								"content": evNode.Properties["definition"],
							}
							if sf, ok := evNode.Properties["source_file"].(string); ok {
								ev["sourceFile"] = sf
							}
							evEdges, _ := s.EdgesFrom(ctx, evNode.Slug)
							for _, ee := range evEdges {
								if ee.Type == models.EdgeTypeEvidenceFrom {
									if docNode, err := s.GetNode(ctx, ee.To); err == nil && docNode != nil {
										ev["documentSlug"] = docNode.Slug
										if p, ok := docNode.Properties["path"].(string); ok {
											ev["documentPath"] = p
										}
									}
								}
							}
							evidence = append(evidence, ev)
						}
					default:
						if targetNode, err := s.GetNode(ctx, e.To); err == nil && targetNode != nil {
							rel := map[string]any{
								"slug": targetNode.Slug, "name": targetNode.Name(),
								"edgeType": e.Type, "direction": "outgoing",
							}
							if def, ok := targetNode.Properties["definition"].(string); ok && def != "" {
								rel["definition"] = def
							}
							related = append(related, rel)
						}
					}
				}

				inEdges, _ := s.EdgesTo(ctx, res.Slug)
				for _, e := range inEdges {
					switch e.Type {
					case models.EdgeTypeIsA, models.EdgeTypeHasEvidence, models.EdgeTypeEvidenceFrom:
					default:
						if sourceNode, err := s.GetNode(ctx, e.From); err == nil && sourceNode != nil {
							rel := map[string]any{
								"slug": sourceNode.Slug, "name": sourceNode.Name(),
								"edgeType": e.Type, "direction": "incoming",
							}
							if def, ok := sourceNode.Properties["definition"].(string); ok && def != "" {
								rel["definition"] = def
							}
							related = append(related, rel)
						}
					}
				}

				if evidence != nil {
					entry["evidence"] = evidence
				}
				if related != nil {
					entry["related"] = related
				}
			}
			out = append(out, entry)
		}
		RespondJSON(w, http.StatusOK, map[string]any{"results": out, "total": len(out), "query": query})
	}
}

func handleTraverse(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		slug := r.URL.Query().Get("slug")
		if slug == "" {
			RespondError(w, http.StatusBadRequest, "slug query parameter required", "BAD_REQUEST")
			return
		}
		maxDepth := queryInt(r, "depth", 2)
		if maxDepth > 5 {
			maxDepth = 5
		}

		edgeFilter := map[string]bool{}
		if et := r.URL.Query().Get("edge_types"); et != "" {
			for _, t := range strings.Split(et, ",") {
				edgeFilter[strings.TrimSpace(t)] = true
			}
		}

		ctx := r.Context()
		pid := resolveProjectID(r)

		var ontCfg *models.OntologyConfig
		if pid != "" {
			if proj, err := s.GetProject(ctx, pid); err == nil && proj != nil && proj.OntologyConfig != nil && len(proj.OntologyConfig.ContextFields) > 0 {
				ontCfg = proj.OntologyConfig
			}
		}

		visited := map[string]bool{slug: true}
		type queueItem struct {
			slug  string
			depth int
		}
		queue := []queueItem{{slug, 0}}

		type traverseNode struct {
			node   *models.Node
			depth  int
			etName string
		}
		var tNodes []traverseNode
		var tEdges []edgeOut

		for len(queue) > 0 {
			item := queue[0]
			queue = queue[1:]

			node, err := s.GetNode(ctx, item.slug)
			if err != nil || node == nil {
				continue
			}

			tn := traverseNode{node: node, depth: item.depth}

			outEdges, _ := s.EdgesFrom(ctx, item.slug)
			for _, e := range outEdges {
				if e.Type == models.EdgeTypeIsA {
					if typeNode, err := s.GetNode(ctx, e.To); err == nil && typeNode != nil {
						tn.etName = typeNode.Name()
					}
					continue
				}
				if e.Type == models.EdgeTypeHasEvidence || e.Type == models.EdgeTypeEvidenceFrom {
					continue
				}
				if len(edgeFilter) > 0 && !edgeFilter[e.Type] {
					continue
				}
				tEdges = append(tEdges, edgeOut{
					FromSlug: e.From, ToSlug: e.To, Type: e.Type, Properties: e.Properties,
				})
				if item.depth < maxDepth && !visited[e.To] {
					visited[e.To] = true
					queue = append(queue, queueItem{e.To, item.depth + 1})
				}
			}

			if item.depth < maxDepth {
				inEdges, _ := s.EdgesTo(ctx, item.slug)
				for _, e := range inEdges {
					if e.Type == models.EdgeTypeHasEvidence || e.Type == models.EdgeTypeEvidenceFrom || e.Type == models.EdgeTypeIsA {
						continue
					}
					if len(edgeFilter) > 0 && !edgeFilter[e.Type] {
						continue
					}
					tEdges = append(tEdges, edgeOut{
						FromSlug: e.From, ToSlug: e.To, Type: e.Type, Properties: e.Properties,
					})
					if !visited[e.From] {
						visited[e.From] = true
						queue = append(queue, queueItem{e.From, item.depth + 1})
					}
				}
			}

			tNodes = append(tNodes, tn)
		}

		// Context text output when the project has an ontology config.
		if ontCfg != nil {
			edgesFrom := make(map[string][]edgeOut)
			edgesTo := make(map[string][]edgeOut)
			for _, e := range tEdges {
				edgesFrom[e.FromSlug] = append(edgesFrom[e.FromSlug], e)
				edgesTo[e.ToSlug] = append(edgesTo[e.ToSlug], e)
			}

			var sb strings.Builder
			for i, tn := range tNodes {
				if i > 0 {
					sb.WriteString("\n---\n")
				}
				name := tn.node.Name()
				if name == "" {
					name = tn.node.Slug
				}
				sb.WriteString("**")
				sb.WriteString(name)
				sb.WriteString("**")
				if tn.etName != "" {
					sb.WriteString(" (")
					sb.WriteString(tn.etName)
					sb.WriteString(")")
				}
				if tn.depth > 0 {
					fmt.Fprintf(&sb, " [depth %d]", tn.depth)
				}
				sb.WriteString("\n")
				for _, cf := range ontCfg.ContextFields {
					val := formatPropValue(tn.node.Properties[cf.Key])
					if val == "" {
						continue
					}
					sb.WriteString(cf.Label)
					sb.WriteString(": ")
					sb.WriteString(val)
					sb.WriteString("\n")
				}
				if tn.etName != "" && len(ontCfg.Skills) > 0 {
					executeSkill(ctx, &sb, tn.node.Slug, tn.etName, ontCfg.Skills, s)
				}

				for _, e := range edgesFrom[tn.node.Slug] {
					fmt.Fprintf(&sb, "  --%s--> %s\n", e.Type, e.ToSlug)
				}
				for _, e := range edgesTo[tn.node.Slug] {
					fmt.Fprintf(&sb, "  <--%s-- %s\n", e.Type, e.FromSlug)
				}
			}
			w.Header().Set("Content-Type", "text/plain; charset=utf-8")
			w.WriteHeader(http.StatusOK)
			w.Write([]byte(sb.String()))
			return
		}

		// JSON fallback.
		type nodeOut struct {
			Slug       string         `json:"slug"`
			Type       string         `json:"type"`
			Properties map[string]any `json:"properties"`
			Depth      int            `json:"depth"`
		}
		outNodes := make([]nodeOut, 0, len(tNodes))
		for _, tn := range tNodes {
			outNodes = append(outNodes, nodeOut{
				Slug: tn.node.Slug, Type: string(tn.node.Type),
				Properties: tn.node.Properties, Depth: tn.depth,
			})
		}
		if outNodes == nil {
			outNodes = []nodeOut{}
		}
		if tEdges == nil {
			tEdges = []edgeOut{}
		}
		RespondJSON(w, http.StatusOK, map[string]any{
			"root": slug, "depth": maxDepth,
			"nodes": outNodes, "edges": tEdges,
		})
	}
}

func handleProvenance(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		ctx := r.Context()
		slug := r.URL.Query().Get("slug")
		source := r.URL.Query().Get("source")

		type provenanceSource struct {
			ExternalID string `json:"externalId"`
			URL        string `json:"url"`
			Title      string `json:"title"`
			Connector  string `json:"connector"`
			FetchedAt  string `json:"fetchedAt"`
		}

		sources := make([]provenanceSource, 0)
		concepts := make([]map[string]string, 0)

		if slug != "" {
			docSlugs := make(map[string]struct{})
			edges, err := s.EdgesFrom(ctx, slug)
			if err == nil {
				for _, e := range edges {
					if e.Type == models.EdgeTypeSourceDocument {
						docSlugs[e.To] = struct{}{}
					}
					if e.Type == models.EdgeTypeHasFact {
						factEdges, err2 := s.EdgesFrom(ctx, e.To)
						if err2 == nil {
							for _, fe := range factEdges {
								if fe.Type == models.EdgeTypeSourceDocument {
									docSlugs[fe.To] = struct{}{}
								}
							}
						}
					}
				}
			}
			for docSlug := range docSlugs {
				docNode, err := s.GetNode(ctx, docSlug)
				if err != nil || docNode == nil {
					continue
				}
				ps := provenanceSource{ExternalID: docNode.Slug, Title: docNode.Name()}
				if u, ok := docNode.Properties["url"].(string); ok {
					ps.URL = u
				}
				if c, ok := docNode.Properties["connector"].(string); ok {
					ps.Connector = c
				}
				if f, ok := docNode.Properties["fetched_at"].(string); ok {
					ps.FetchedAt = f
				}
				sources = append(sources, ps)
			}
		}

		if source != "" {
			edges, err := s.EdgesTo(ctx, source)
			if err == nil {
				for _, e := range edges {
					if e.Type != models.EdgeTypeSourceDocument {
						continue
					}
					n, err := s.GetNode(ctx, e.From)
					if err != nil || n == nil {
						continue
					}
					def, _ := n.Properties["definition"].(string)
					concepts = append(concepts, map[string]string{
						"slug": n.Slug, "name": n.Name(), "definition": def,
					})
				}
			}
		}

		RespondJSON(w, http.StatusOK, map[string]any{"concept": slug, "sources": sources, "concepts": concepts})
	}
}

// --- CRUD ---

func handlePublish(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var req models.PublishRequest
		if err := DecodeLargeJSON(r, &req); err != nil {
			RespondError(w, http.StatusBadRequest, err.Error(), "BAD_REQUEST")
			return
		}

		ctx := r.Context()

		// Stamp project_id on add-node ops.
		if req.ProjectID != "" {
			if p, _ := s.GetProject(ctx, req.ProjectID); p != nil {
				for i, op := range req.Operations {
					if op.Op == models.OpAddNode && op.Node != nil {
						if op.Node.Properties == nil {
							op.Node.Properties = make(map[string]any)
						}
						if _, exists := op.Node.Properties[models.PropProjectID]; !exists {
							op.Node.Properties[models.PropProjectID] = req.ProjectID
						}
						req.Operations[i] = op
					}
				}
			}
		}

		applied := 0
		for _, op := range req.Operations {
			switch op.Op {
			case models.OpAddNode:
				if op.Node != nil {
					if err := s.PutNode(ctx, op.Node); err != nil {
						RespondError(w, http.StatusInternalServerError, err.Error(), "STORE_ERROR")
						return
					}
					applied++
				}
			case models.OpUpdateNode:
				if op.Node != nil {
					existing, _ := s.GetNode(ctx, op.Node.Slug)
					if existing != nil {
						for k, v := range op.Node.Properties {
							existing.Properties[k] = v
						}
						if err := s.PutNode(ctx, existing); err != nil {
							slog.Warn("publish: update node failed", "slug", op.Node.Slug, "error", err)
							continue
						}
					} else {
						if err := s.PutNode(ctx, op.Node); err != nil {
							slog.Warn("publish: put new node failed", "slug", op.Node.Slug, "error", err)
							continue
						}
					}
					applied++
				}
			case models.OpAddEdge:
				if op.Edge != nil {
					if err := s.PutEdge(ctx, op.Edge); err != nil {
						RespondError(w, http.StatusInternalServerError, err.Error(), "STORE_ERROR")
						return
					}
					applied++
				}
			case models.OpRemoveNode:
				if op.Node != nil {
					if removed, err := s.RemoveNode(ctx, op.Node.Slug); err != nil {
						RespondError(w, http.StatusInternalServerError, err.Error(), "STORE_ERROR")
						return
					} else if removed {
						applied++
					}
				}
			case models.OpRemoveEdge:
				if op.Edge != nil {
					if removed, err := s.RemoveEdge(ctx, op.Edge.From, op.Edge.To, op.Edge.Type); err != nil {
						RespondError(w, http.StatusInternalServerError, err.Error(), "STORE_ERROR")
						return
					} else if removed {
						applied++
					}
				}
			case models.OpAddAction:
				if op.Action != nil {
					if err := s.PutAction(ctx, op.Action); err != nil {
						RespondError(w, http.StatusInternalServerError, err.Error(), "STORE_ERROR")
						return
					}
					applied++
				}
			case models.OpRemoveAction:
				if op.Action != nil {
					if removed, err := s.RemoveAction(ctx, op.Action.ConceptSlug, op.Action.Name); err != nil {
						RespondError(w, http.StatusInternalServerError, err.Error(), "STORE_ERROR")
						return
					} else if removed {
						applied++
					}
				}
			default:
				RespondError(w, http.StatusBadRequest, "unknown operation: "+op.Op, "BAD_REQUEST")
				return
			}
		}

		RespondJSON(w, http.StatusOK, models.PublishResponse{Applied: applied, Status: "ok"})
	}
}

func handleDeleteConcept(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		slug := chi.URLParam(r, "slug")
		if slug == "" {
			RespondError(w, http.StatusBadRequest, "slug required", "BAD_REQUEST")
			return
		}

		ctx := r.Context()
		cascade := r.URL.Query().Get("cascade") == "true"
		toDelete := []string{slug}

		if cascade {
			edges, _ := s.EdgesTo(ctx, slug)
			for _, e := range edges {
				if e.Type == models.EdgeTypeInstanceOf {
					toDelete = append(toDelete, e.From)
				}
			}
		}

		removed := 0
		for i := len(toDelete) - 1; i >= 0; i-- {
			if ok, err := s.RemoveNode(ctx, toDelete[i]); err == nil && ok {
				removed++
			}
		}

		if removed == 0 {
			RespondError(w, http.StatusNotFound, "concept not found", "NOT_FOUND")
			return
		}

		if purged, err := s.PurgeCurationForSlugs(ctx, toDelete); err != nil {
			slog.Warn("purge curation on delete", "error", err)
		} else if purged > 0 {
			slog.Info("purged stale curation entries", "slugs", toDelete, "purged", purged)
		}

		RespondJSON(w, http.StatusOK, map[string]any{"status": "deleted", "deleted": removed})
	}
}

// --- Projects ---

func handleProjectList(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		domainSlug := r.URL.Query().Get("domain")
		projects, err := s.ListProjects(r.Context(), domainSlug)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}
		if projects == nil {
			projects = []*models.Project{}
		}

		ctx := r.Context()
		allNodes, _ := s.ListNodes(ctx, "", "")
		allEdges, _ := s.ListEdges(ctx, "")

		type counts struct{ concepts, docs, facts, classes, entities, entityTypes int }
		nodeCounts := make(map[string]*counts)
		for _, n := range allNodes {
			pid, _ := n.Properties[models.PropProjectID].(string)
			if pid == "" {
				continue
			}
			c := nodeCounts[pid]
			if c == nil {
				c = &counts{}
				nodeCounts[pid] = c
			}
			switch n.Type {
			case models.NodeTypeConcept:
				c.concepts++
			case models.NodeTypeDocument:
				c.docs++
			case models.NodeTypeFact:
				c.facts++
			case models.NodeTypeClass:
				c.classes++
			case models.NodeTypeEntity:
				c.entities++
			case models.NodeTypeEntityType:
				c.entityTypes++
			}
		}

		nodeProject := make(map[string]string, len(allNodes))
		for _, n := range allNodes {
			if pid, _ := n.Properties[models.PropProjectID].(string); pid != "" {
				nodeProject[n.Slug] = pid
			}
		}
		edgeCounts := make(map[string]int)
		for _, e := range allEdges {
			pid := nodeProject[e.From]
			if pid == "" {
				pid = nodeProject[e.To]
			}
			if pid != "" {
				edgeCounts[pid]++
			}
		}

		type projectOut struct {
			ID            string `json:"id"`
			Name          string `json:"name"`
			Description   string `json:"description,omitempty"`
			ConceptCount  int    `json:"conceptCount"`
			DocumentCount int    `json:"documentCount"`
			FactCount     int    `json:"factCount"`
			ClassCount    int    `json:"classCount"`
			EdgeCount     int    `json:"edgeCount"`
		}

		out := make([]projectOut, len(projects))
		for i, p := range projects {
			nc := nodeCounts[p.ID]
			if nc == nil {
				nc = &counts{}
			}
			out[i] = projectOut{
				ID: p.ID, Name: p.Name, Description: p.Description,
				ConceptCount: nc.concepts + nc.entities, DocumentCount: nc.docs,
				FactCount: nc.facts, ClassCount: nc.classes + nc.entityTypes,
				EdgeCount: edgeCounts[p.ID],
			}
		}
		RespondJSON(w, http.StatusOK, map[string]any{"projects": out})
	}
}

func handleProjectGet(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := chi.URLParam(r, "id")
		proj, err := s.GetProject(r.Context(), id)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "STORE_ERROR")
			return
		}
		if proj == nil {
			RespondError(w, http.StatusNotFound, "project not found", "NOT_FOUND")
			return
		}
		RespondJSON(w, http.StatusOK, proj)
	}
}

var funnyAdjectives = []string{
	"cosmic", "fluffy", "turbo", "sneaky", "bouncy", "sparkly", "wobbly",
	"mighty", "dizzy", "zippy", "funky", "sassy", "jolly", "cheeky",
}
var funnyNouns = []string{
	"narwhal", "platypus", "pangolin", "capybara", "quokka", "axolotl",
	"flamingo", "octopus", "walrus", "puffin", "lemur", "badger",
}

func handleProjectCreate(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		var project models.Project
		if err := DecodeJSON(r, &project); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid request body", "BAD_REQUEST")
			return
		}
		if project.Name == "" {
			project.Name = funnyAdjectives[rand.IntN(len(funnyAdjectives))] + "-" + funnyNouns[rand.IntN(len(funnyNouns))]
		}
		if project.ID == "" {
			project.ID = fmt.Sprintf("proj-%d-%04d", time.Now().UnixMilli(), rand.IntN(10000))
		}
		if err := s.PutProject(r.Context(), &project); err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "CREATE_ERROR")
			return
		}
		RespondJSON(w, http.StatusCreated, project)
	}
}

func handleProjectDelete(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		id := chi.URLParam(r, "id")
		if id == "" {
			RespondError(w, http.StatusBadRequest, "project id required", "BAD_REQUEST")
			return
		}
		if err := s.DeleteProject(r.Context(), id); err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "DELETE_ERROR")
			return
		}
		RespondJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
	}
}

func handleProjectStats(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		pid := resolveProjectID(r)
		if pid == "" {
			RespondError(w, http.StatusBadRequest, "project_id required", "MISSING_PROJECT_ID")
			return
		}
		ctx := r.Context()
		allNodes, err := s.ListNodes(ctx, "", pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}
		allEdges, err := s.ListEdges(ctx, pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}

		var concepts, facts, documents, classes []*models.Node
		for _, n := range allNodes {
			switch n.Type {
			case models.NodeTypeConcept, models.NodeTypeEntity:
				concepts = append(concepts, n)
			case models.NodeTypeFact, models.NodeTypeEvidence:
				facts = append(facts, n)
			case models.NodeTypeDocument:
				documents = append(documents, n)
			case models.NodeTypeClass, models.NodeTypeEntityType:
				classes = append(classes, n)
			}
		}

		connectedSlugs := make(map[string]struct{})
		nodesWithFact := make(map[string]struct{})
		instanceOfTarget := make(map[string]string)
		sourceDocFrom := make(map[string][]string)

		for _, e := range allEdges {
			switch e.Type {
			case models.EdgeTypeRelatedTo:
				connectedSlugs[e.From] = struct{}{}
				connectedSlugs[e.To] = struct{}{}
			case models.EdgeTypeHasFact, models.EdgeTypeHasEvidence:
				nodesWithFact[e.From] = struct{}{}
			case models.EdgeTypeInstanceOf, models.EdgeTypeIsA:
				instanceOfTarget[e.From] = e.To
			case models.EdgeTypeSourceDocument:
				sourceDocFrom[e.From] = append(sourceDocFrom[e.From], e.To)
			}
		}

		docSlugs := make(map[string]struct{}, len(documents))
		for _, d := range documents {
			docSlugs[d.Slug] = struct{}{}
		}
		docHasFact := make(map[string]struct{})
		for slug := range nodesWithFact {
			if _, isDoc := docSlugs[slug]; isDoc {
				docHasFact[slug] = struct{}{}
			}
			for _, docSlug := range sourceDocFrom[slug] {
				docHasFact[docSlug] = struct{}{}
			}
		}

		docsWithContent := 0
		for _, d := range documents {
			def, _ := d.Properties["definition"].(string)
			if len(def) > 100 && !strings.Contains(strings.ToLower(def), "content not available") {
				docsWithContent++
			}
		}

		unassigned, orphan, emptyDef := 0, 0, 0
		for _, c := range concepts {
			if _, ok := instanceOfTarget[c.Slug]; !ok {
				unassigned++
			}
			if _, ok := connectedSlugs[c.Slug]; !ok {
				orphan++
			}
			if def, _ := c.Properties["definition"].(string); def == "" {
				emptyDef++
			}
		}

		totalConcepts := len(concepts)
		totalDocs := len(documents)
		connRate := 0.0
		if totalConcepts > 0 {
			connRate = 1.0 - float64(orphan)/float64(totalConcepts)
		}
		docCov := 0.0
		if totalDocs > 0 {
			docCov = float64(docsWithContent) / float64(totalDocs)
		}
		factCov := 0.0
		if docsWithContent > 0 {
			factCov = float64(len(docHasFact)) / float64(docsWithContent)
			if factCov > 1 {
				factCov = 1
			}
		}
		score := int(docCov*40 + factCov*35 + connRate*25)
		if score > 100 {
			score = 100
		}

		RespondJSON(w, http.StatusOK, map[string]any{
			"totalDocs":          totalDocs,
			"docsWithContent":    docsWithContent,
			"docsWithFacts":      len(docHasFact),
			"docsWithoutFacts":   docsWithContent - len(docHasFact),
			"totalConcepts":      totalConcepts,
			"totalFacts":         len(facts),
			"totalClasses":       len(classes),
			"unassignedConcepts": unassigned,
			"orphanConcepts":     orphan,
			"emptyDefConcepts":   emptyDef,
			"connectedConcepts":  totalConcepts - orphan,
			"score":              score,
		})
	}
}

// --- Project sources ---

func handleListProjectSources(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		projectID := chi.URLParam(r, "id")
		if projectID == "" {
			RespondError(w, http.StatusBadRequest, "project id required", "BAD_REQUEST")
			return
		}
		sources, err := s.ListProjectSources(r.Context(), projectID)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}
		if sources == nil {
			sources = []*models.ProjectSource{}
		}
		RespondJSON(w, http.StatusOK, map[string]any{"sources": sources})
	}
}

func handleCreateProjectSource(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		projectID := chi.URLParam(r, "id")
		if projectID == "" {
			RespondError(w, http.StatusBadRequest, "project id required", "BAD_REQUEST")
			return
		}
		proj, err := s.GetProject(r.Context(), projectID)
		if err != nil || proj == nil {
			RespondError(w, http.StatusNotFound, "project not found", "NOT_FOUND")
			return
		}
		var src models.ProjectSource
		if err := json.NewDecoder(r.Body).Decode(&src); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid JSON body", "BAD_REQUEST")
			return
		}
		src.ProjectID = projectID
		id, err := s.PutProjectSource(r.Context(), &src)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "CREATE_ERROR")
			return
		}
		src.ID = id
		RespondJSON(w, http.StatusCreated, src)
	}
}

func handleDeleteProjectSource(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		sourceIDStr := chi.URLParam(r, "sourceId")
		sourceID, err := strconv.ParseInt(sourceIDStr, 10, 64)
		if err != nil {
			RespondError(w, http.StatusBadRequest, "invalid source id", "BAD_REQUEST")
			return
		}
		if err := s.DeleteProjectSource(r.Context(), sourceID); err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "DELETE_ERROR")
			return
		}
		RespondJSON(w, http.StatusOK, map[string]string{"status": "deleted"})
	}
}

// --- Settings ---

func handleSettingsGetAll(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		result := map[string]string{}
		if v, err := s.GetSetting(r.Context(), "active_project_id"); err == nil {
			result["active_project_id"] = v
		}
		if v, err := s.GetSetting(r.Context(), "exposed_project_id"); err == nil {
			result["exposed_project_id"] = v
		}
		RespondJSON(w, http.StatusOK, result)
	}
}

func handleSettingsPut(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		key := chi.URLParam(r, "key")
		allowed := map[string]bool{"active_project_id": true}
		if !allowed[key] {
			RespondError(w, http.StatusBadRequest, "unknown setting key", "INVALID_KEY")
			return
		}
		var body struct {
			Value string `json:"value"`
		}
		if err := DecodeJSON(r, &body); err != nil {
			RespondError(w, http.StatusBadRequest, "invalid request body", "BAD_REQUEST")
			return
		}
		if err := s.PutSetting(r.Context(), key, body.Value); err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "SETTING_ERROR")
			return
		}
		RespondJSON(w, http.StatusOK, map[string]string{"key": key, "value": body.Value})
	}
}

// --- Entity types ---

type entityTypeSpec struct {
	Name        string `json:"name"`
	DisplayName string `json:"display_name"`
	Description string `json:"description"`
}

var defaultEntityTypes = []entityTypeSpec{
	{Name: "person", DisplayName: "Person", Description: "Individual humans"},
	{Name: "organization", DisplayName: "Organization", Description: "Companies, teams, departments"},
	{Name: "product", DisplayName: "Product", Description: "Software, services, tools"},
	{Name: "location", DisplayName: "Location", Description: "Geographic places, regions"},
	{Name: "metric", DisplayName: "Metric", Description: "KPIs, measurements, scores"},
	{Name: "event", DisplayName: "Event", Description: "Meetings, incidents, milestones"},
	{Name: "concept", DisplayName: "Concept", Description: "Abstract ideas, patterns, methodologies"},
	{Name: "process", DisplayName: "Process", Description: "Workflows, procedures, pipelines"},
	{Name: "role", DisplayName: "Role", Description: "Job titles, responsibilities"},
}

func handleEntityTypesGet(s store.Store) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		pid := resolveProjectID(r)
		classNodes, err := s.ListNodes(r.Context(), models.NodeTypeClass, pid)
		if err != nil {
			RespondError(w, http.StatusInternalServerError, err.Error(), "LIST_ERROR")
			return
		}

		// Also check EntityType nodes.
		etNodes, err := s.ListNodes(r.Context(), models.NodeTypeEntityType, pid)
		if err == nil {
			classNodes = append(classNodes, etNodes...)
		}

		types := make([]entityTypeSpec, 0, len(classNodes))
		for _, n := range classNodes {
			name, _ := n.Properties["entity_class"].(string)
			if name == "" {
				name, _ = n.Properties["name"].(string)
			}
			displayName, _ := n.Properties["name"].(string)
			desc, _ := n.Properties["description"].(string)
			if name == "" {
				continue
			}
			types = append(types, entityTypeSpec{Name: name, DisplayName: displayName, Description: desc})
		}

		if len(types) == 0 {
			types = defaultEntityTypes
		}

		format := r.URL.Query().Get("format")
		if format == "csv" {
			w.Header().Set("Content-Type", "text/csv")
			w.Header().Set("Content-Disposition", "attachment; filename=entity-types.csv")
			cw := csv.NewWriter(w)
			cw.Write([]string{"subject", "predicate", "object"})
			for _, t := range types {
				cw.Write([]string{t.Name, "isA", "EntityType"})
				cw.Write([]string{t.Name, "hasDisplayName", t.DisplayName})
				cw.Write([]string{t.Name, "hasDescription", t.Description})
			}
			cw.Flush()
			return
		}

		RespondJSON(w, http.StatusOK, map[string]any{"entity_types": types, "project_id": pid})
	}
}

func handleEntityTypesUpload() http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		ct := r.Header.Get("Content-Type")
		var types []entityTypeSpec

		if strings.Contains(ct, "text/csv") || strings.Contains(ct, "multipart/form-data") {
			var reader io.Reader
			if strings.Contains(ct, "multipart/form-data") {
				file, _, err := r.FormFile("file")
				if err != nil {
					RespondError(w, http.StatusBadRequest, "missing file field", "BAD_REQUEST")
					return
				}
				defer file.Close()
				reader = file
			} else {
				reader = r.Body
			}
			types = parseEntityTypeCSV(reader)
		} else {
			var body struct {
				EntityTypes []entityTypeSpec `json:"entity_types"`
			}
			if err := json.NewDecoder(r.Body).Decode(&body); err != nil {
				RespondError(w, http.StatusBadRequest, err.Error(), "BAD_REQUEST")
				return
			}
			types = body.EntityTypes
		}

		if len(types) == 0 {
			RespondError(w, http.StatusBadRequest, "no entity types found in upload", "EMPTY")
			return
		}
		RespondJSON(w, http.StatusOK, map[string]any{"entity_types": types, "count": len(types)})
	}
}

func parseEntityTypeCSV(r io.Reader) []entityTypeSpec {
	cr := csv.NewReader(r)
	records, err := cr.ReadAll()
	if err != nil {
		return nil
	}
	typeMap := make(map[string]*entityTypeSpec)
	for _, row := range records {
		if len(row) < 3 {
			continue
		}
		subject, predicate, object := strings.TrimSpace(row[0]), strings.TrimSpace(row[1]), strings.TrimSpace(row[2])
		if strings.EqualFold(subject, "subject") {
			continue
		}
		if typeMap[subject] == nil {
			typeMap[subject] = &entityTypeSpec{Name: subject}
		}
		switch strings.ToLower(predicate) {
		case "hasdisplayname":
			typeMap[subject].DisplayName = object
		case "hasdescription":
			typeMap[subject].Description = object
		}
	}
	types := make([]entityTypeSpec, 0, len(typeMap))
	for _, t := range typeMap {
		if t.DisplayName == "" {
			t.DisplayName = strings.ReplaceAll(t.Name, "-", " ")
		}
		types = append(types, *t)
	}
	return types
}

type collectedNode struct {
	slug       string
	name       string
	definition string
	entityType string
	properties map[string]any
}

func executeSkill(ctx context.Context, sb *strings.Builder, entitySlug, entityType string, skills []models.Skill, s store.Store) {
	for _, sk := range skills {
		if len(sk.EntryTypes) > 0 {
			matched := false
			for _, et := range sk.EntryTypes {
				if strings.EqualFold(et, entityType) {
					matched = true
					break
				}
			}
			if !matched {
				continue
			}
		}

		collected := make(map[string][]collectedNode)

		for _, tp := range sk.TraversalPaths {
			var sourceSlugs []string
			if tp.SourceLabel != "" {
				for _, cn := range collected[tp.SourceLabel] {
					sourceSlugs = append(sourceSlugs, cn.slug)
				}
			} else {
				sourceSlugs = []string{entitySlug}
			}
			if len(sourceSlugs) == 0 {
				continue
			}

			targetTypeSet := make(map[string]bool, len(tp.TargetTypes))
			for _, tt := range tp.TargetTypes {
				targetTypeSet[tt] = true
			}

			hops := tp.Depth
			if hops < 1 {
				hops = 1
			}
			seen := make(map[string]bool)
			frontier := sourceSlugs
			for hop := 0; hop < hops && len(frontier) > 0; hop++ {
				var nextFrontier []string
				for _, src := range frontier {
					var edges []*models.Edge
					var edgeErr error
					if tp.Direction == "outgoing" {
						edges, edgeErr = s.EdgesFrom(ctx, src)
					} else {
						edges, edgeErr = s.EdgesTo(ctx, src)
					}
					if edgeErr != nil {
						slog.Warn("executeSkill: edge lookup failed", "slug", src, "direction", tp.Direction, "err", edgeErr)
						continue
					}
					for _, e := range edges {
						if e.Type != tp.EdgeType {
							continue
						}
						targetSlug := e.To
						if tp.Direction == "incoming" {
							targetSlug = e.From
						}
						if seen[targetSlug] {
							continue
						}
						seen[targetSlug] = true

						node, err := s.GetNode(ctx, targetSlug)
						if err != nil || node == nil {
							continue
						}

						nodeET := ""
						if len(targetTypeSet) > 0 {
							etEdges, etErr := s.EdgesFrom(ctx, targetSlug)
							if etErr != nil {
								slog.Warn("executeSkill: type lookup failed", "slug", targetSlug, "err", etErr)
								continue
							}
							for _, ee := range etEdges {
								if ee.Type == models.EdgeTypeIsA {
									if typeNode, err := s.GetNode(ctx, ee.To); err == nil && typeNode != nil {
										nodeET = typeNode.Name()
									}
									break
								}
							}
							if !targetTypeSet[nodeET] {
								nextFrontier = append(nextFrontier, targetSlug)
								continue
							}
						}

						def, _ := node.Properties["definition"].(string)
						collected[tp.Label] = append(collected[tp.Label], collectedNode{
							slug:       node.Slug,
							name:       node.Name(),
							definition: def,
							entityType: nodeET,
							properties: node.Properties,
						})
						nextFrontier = append(nextFrontier, targetSlug)
					}
				}
				frontier = nextFrontier
			}
		}

		if len(collected) == 0 {
			continue
		}

		switch sk.AssemblyRule {
		case "sql-context":
			assembleSQLContext(sb, sk.Name, collected)
		default:
			assembleDefinitionBundle(sb, sk.Name, collected)
		}
	}
}

func assembleSQLContext(sb *strings.Builder, skillName string, collected map[string][]collectedNode) {
	fmt.Fprintf(sb, "[%s]\n", skillName)
	if tables := collected["tables"]; len(tables) > 0 {
		names := make([]string, len(tables))
		for i, t := range tables {
			names[i] = t.name
		}
		fmt.Fprintf(sb, "Tables: %s\n", strings.Join(names, ", "))
	}
	if cols := collected["columns"]; len(cols) > 0 {
		names := make([]string, len(cols))
		for i, c := range cols {
			names[i] = c.name
		}
		fmt.Fprintf(sb, "Columns: %s\n", strings.Join(names, ", "))
	}
	if formulas := collected["formulas"]; len(formulas) > 0 {
		for _, f := range formulas {
			if formula, ok := f.properties["formula"].(string); ok && formula != "" {
				fmt.Fprintf(sb, "Formula: %s\n", formula)
			} else if f.definition != "" {
				fmt.Fprintf(sb, "Formula: %s\n", f.definition)
			}
		}
	}
	if joins := collected["join_paths"]; len(joins) > 0 {
		for _, j := range joins {
			if j.definition != "" {
				fmt.Fprintf(sb, "Join: %s\n", j.definition)
			} else {
				fmt.Fprintf(sb, "Join: %s\n", j.name)
			}
		}
	}
	if filters := collected["filters"]; len(filters) > 0 {
		for _, f := range filters {
			if f.definition != "" {
				fmt.Fprintf(sb, "Filter: %s — %s\n", f.name, f.definition)
			} else {
				fmt.Fprintf(sb, "Filter: %s\n", f.name)
			}
		}
	}
	if deps := collected["dependencies"]; len(deps) > 0 {
		names := make([]string, len(deps))
		for i, d := range deps {
			names[i] = d.name
		}
		fmt.Fprintf(sb, "Dependencies: %s\n", strings.Join(names, ", "))
	}
}

func assembleDefinitionBundle(sb *strings.Builder, skillName string, collected map[string][]collectedNode) {
	fmt.Fprintf(sb, "[%s]\n", skillName)
	labels := make([]string, 0, len(collected))
	for label := range collected {
		labels = append(labels, label)
	}
	sort.Strings(labels)
	for _, label := range labels {
		fmt.Fprintf(sb, "%s:\n", label)
		for _, n := range collected[label] {
			if n.definition != "" {
				fmt.Fprintf(sb, "  - %s: %s\n", n.name, n.definition)
			} else {
				fmt.Fprintf(sb, "  - %s\n", n.name)
			}
		}
	}
}

func formatPropValue(v any) string {
	if v == nil {
		return ""
	}
	switch val := v.(type) {
	case string:
		return val
	case []any:
		parts := make([]string, 0, len(val))
		for _, item := range val {
			if s, ok := item.(string); ok && s != "" {
				parts = append(parts, s)
			}
		}
		return strings.Join(parts, ", ")
	case []string:
		return strings.Join(val, ", ")
	default:
		return fmt.Sprintf("%v", v)
	}
}
