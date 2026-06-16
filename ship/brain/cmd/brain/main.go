// Command brain is the Go engine for Finch.
//
// Subcommands:
//
//	brain serve          — start the HTTP server (binds 127.0.0.1:8080 by default)
//	brain migrate up     — apply pending goose migrations
//	brain migrate down   — roll back the most recent migration
package main

import (
	"fmt"
	"log/slog"
	"os"

	"github.com/spf13/cobra"

	"github.com/collibra/finch/internal/config"
	"github.com/collibra/finch/internal/db"
	"github.com/collibra/finch/internal/server"
	"github.com/collibra/finch/internal/version"
)

func main() {
	if err := newRootCmd().Execute(); err != nil {
		fmt.Fprintln(os.Stderr, err)
		os.Exit(1)
	}
}

func newRootCmd() *cobra.Command {
	root := &cobra.Command{
		Use:           "brain",
		Short:         "Finch Brain — Go engine",
		Long:          "Brain is the Go engine for Finch. See finch-architecture.md.",
		SilenceUsage:  true,
		SilenceErrors: true,
		Version:       version.String(),
	}
	root.AddCommand(newServeCmd(), newMigrateCmd())
	return root
}

func newServeCmd() *cobra.Command {
	return &cobra.Command{
		Use:   "serve",
		Short: "Start the Brain HTTP server",
		RunE: func(cmd *cobra.Command, _ []string) error {
			cfg, logger, err := loadConfig()
			if err != nil {
				return err
			}
			logger.Info("starting brain", "version", version.String())
			return server.Run(cmd.Context(), cfg, logger)
		},
	}
}

func newMigrateCmd() *cobra.Command {
	cmd := &cobra.Command{
		Use:   "migrate",
		Short: "Run database migrations",
	}
	cmd.AddCommand(
		&cobra.Command{
			Use:   "up",
			Short: "Apply all pending migrations",
			RunE: func(cmd *cobra.Command, _ []string) error {
				cfg, logger, err := loadConfig()
				if err != nil {
					return err
				}
				logger.Info("migrate up")
				return db.MigrateUp(cmd.Context(), cfg.DatabaseURL)
			},
		},
		&cobra.Command{
			Use:   "down",
			Short: "Roll back the most recent migration",
			RunE: func(cmd *cobra.Command, _ []string) error {
				cfg, logger, err := loadConfig()
				if err != nil {
					return err
				}
				logger.Info("migrate down")
				return db.MigrateDown(cmd.Context(), cfg.DatabaseURL)
			},
		},
	)
	return cmd
}

func loadConfig() (*config.Config, *slog.Logger, error) {
	cfg, err := config.Load()
	if err != nil {
		return nil, nil, fmt.Errorf("load config: %w", err)
	}
	logger := config.SetupLogging(cfg)
	slog.SetDefault(logger)
	return cfg, logger, nil
}
