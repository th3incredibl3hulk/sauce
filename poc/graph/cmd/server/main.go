package main

import (
	"context"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	"github.com/collibra/context-engine/internal/api"
	"github.com/collibra/context-engine/internal/decompose"
	"github.com/collibra/context-engine/internal/embed"
	"github.com/collibra/context-engine/internal/store"
)

func main() {
	listenAddr := os.Getenv("CE_LISTEN_ADDR")
	if listenAddr == "" {
		listenAddr = ":8080"
	}
	databaseURL := os.Getenv("CE_DATABASE_URL")
	if databaseURL == "" {
		databaseURL = os.Getenv("DATABASE_URL")
	}
	if databaseURL == "" {
		slog.Error("CE_DATABASE_URL or DATABASE_URL must be set")
		os.Exit(1)
	}

	logLevel := slog.LevelInfo
	if os.Getenv("CE_LOG_LEVEL") == "debug" {
		logLevel = slog.LevelDebug
	}
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stderr, &slog.HandlerOptions{Level: logLevel})))

	ctx, stop := signal.NotifyContext(context.Background(), syscall.SIGINT, syscall.SIGTERM)
	defer stop()

	var pg *store.PostgresStore
	var err error
	for attempt := 1; attempt <= 15; attempt++ {
		pg, err = store.NewPostgres(ctx, databaseURL)
		if err == nil {
			break
		}
		if attempt < 15 {
			slog.Info("waiting for postgres", "attempt", attempt, "error", err)
			time.Sleep(2 * time.Second)
		}
	}
	if err != nil {
		slog.Error("connect postgres after retries", "error", err)
		os.Exit(1)
	}
	defer pg.Close()
	slog.Info("postgres connected")

	if err := pg.RunMigrations(ctx); err != nil {
		slog.Error("run migrations", "error", err)
		os.Exit(1)
	}

	var emb *embed.Client
	if embedURL := os.Getenv("CE_EMBEDDING_URL"); embedURL != "" {
		emb = embed.NewClient(embedURL)
		if emb.Healthy(ctx) {
			slog.Info("embedding sidecar connected", "url", embedURL)
		} else {
			slog.Warn("embedding sidecar not reachable, search will be text-only", "url", embedURL)
			emb = nil
		}
	}

	var dec *decompose.Client
	if key := os.Getenv("ANTHROPIC_API_KEY"); key != "" {
		dec = decompose.NewClient(key)
		slog.Info("query decomposition enabled")
	} else {
		slog.Warn("ANTHROPIC_API_KEY not set — query decomposition disabled, complex searches will not be broken into sub-queries")
	}

	router := api.NewRouter(pg, emb, dec)

	srv := &http.Server{
		Addr:         listenAddr,
		Handler:      router,
		ReadTimeout:  30 * time.Second,
		WriteTimeout: 120 * time.Second,
		IdleTimeout:  120 * time.Second,
	}

	go func() {
		if err := srv.ListenAndServe(); err != nil && err != http.ErrServerClosed {
			slog.Error("http server", "error", err)
			os.Exit(1)
		}
	}()

	slog.Info("graph server listening", "addr", listenAddr)
	<-ctx.Done()
	slog.Info("shutting down")

	shutdownCtx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
	defer cancel()
	if err := srv.Shutdown(shutdownCtx); err != nil {
		slog.Error("shutdown", "error", err)
	}
}
