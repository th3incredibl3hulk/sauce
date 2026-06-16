package main

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"strings"

	"github.com/collibra/distill/assemble"
	"github.com/collibra/distill/brainclient"
	"github.com/mark3labs/mcp-go/mcp"
	mcpserver "github.com/mark3labs/mcp-go/server"
)

func main() {
	brainURL := envOr("DISTILL_BRAIN_URL", "http://localhost:8787")
	secret := envOr("DISTILL_BRAIN_SECRET", "")
	tenantID := envOr("DISTILL_TENANT_ID", "")
	projectID := envOr("DISTILL_PROJECT_ID", "")

	if projectID == "" {
		fmt.Fprintln(os.Stderr, "DISTILL_PROJECT_ID is required")
		os.Exit(1)
	}

	bc := brainclient.NewClient(brainURL, secret, tenantID)
	asm := assemble.NewAssembler(bc, nil)

	srv := mcpserver.NewMCPServer("distill", "0.1.0",
		mcpserver.WithToolCapabilities(true),
	)

	searchTool := mcp.NewTool("search_context",
		mcp.WithDescription(`Search the project's knowledge base and return assembled context bundles.
Returns compact, pre-digested context: concept definitions with their facts, constraints, and source provenance.
Each result is a self-contained context unit - no follow-up queries needed.
Use this to ground your answers in verified business context.`),
		mcp.WithString("query",
			mcp.Required(),
			mcp.Description("Natural language search query (e.g. 'how is churn calculated', 'customer_transactions table')"),
		),
		mcp.WithNumber("limit",
			mcp.Description("Max results (default 5, max 20)"),
		),
	)

	srv.AddTool(searchTool, func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		query := strings.TrimSpace(req.GetString("query", ""))
		if query == "" {
			return mcp.NewToolResultText("error: query is required"), nil
		}

		limit := req.GetInt("limit", 5)
		if limit < 1 {
			limit = 1
		}
		if limit > 20 {
			limit = 20
		}

		slog.Info("search_context", "query", query, "limit", limit)

		bundles, err := asm.SearchAndAssemble(ctx, projectID, query, limit)
		if err != nil {
			slog.Error("search_context failed", "err", err)
			return mcp.NewToolResultText("error: " + err.Error()), nil
		}

		formatted := assemble.FormatBundles(bundles)

		slog.Info("search_context result", "query", query, "bundles", len(bundles),
			"tokens_approx", len(formatted)/4)

		return mcp.NewToolResultText(formatted), nil
	})

	// Also expose raw JSON variant for programmatic consumers.
	searchJSONTool := mcp.NewTool("search_context_json",
		mcp.WithDescription("Same as search_context but returns structured JSON instead of formatted markdown."),
		mcp.WithString("query",
			mcp.Required(),
			mcp.Description("Natural language search query"),
		),
		mcp.WithNumber("limit",
			mcp.Description("Max results (default 5, max 20)"),
		),
	)

	srv.AddTool(searchJSONTool, func(ctx context.Context, req mcp.CallToolRequest) (*mcp.CallToolResult, error) {
		query := strings.TrimSpace(req.GetString("query", ""))
		if query == "" {
			return mcp.NewToolResultText("error: query is required"), nil
		}

		limit := req.GetInt("limit", 5)
		if limit < 1 {
			limit = 1
		}
		if limit > 20 {
			limit = 20
		}

		bundles, err := asm.SearchAndAssemble(ctx, projectID, query, limit)
		if err != nil {
			return mcp.NewToolResultText("error: " + err.Error()), nil
		}

		b, _ := json.Marshal(bundles)
		return mcp.NewToolResultText(string(b)), nil
	})

	slog.Info("starting distill MCP server", "project", projectID, "brain", brainURL)

	if err := mcpserver.ServeStdio(srv); err != nil {
		slog.Error("MCP server error", "err", err)
		os.Exit(1)
	}
}

func envOr(key, fallback string) string {
	if v := os.Getenv(key); v != "" {
		return v
	}
	return fallback
}
