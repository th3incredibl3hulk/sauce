package server

import (
	"context"
	"io"
	"log/slog"
	"strings"
	"testing"
	"time"

	"github.com/collibra/finch/internal/config"
)

// Run must refuse to start if cfg.Addr is not a loopback bind. It returns
// before net.Listen — i.e., the error message must NOT mention "bind" (the
// wrapping message used after a real net.Listen failure in server.go).
//
// Mutation note: an implementation that calls net.Listen("tcp", "0.0.0.0:0")
// first and only checks afterwards would still bind to a public interface
// briefly. Asserting "before bind" via the error wording catches that.
func TestRun_RefusesNonLoopbackAddr(t *testing.T) {
	t.Parallel()

	cases := []string{
		"0.0.0.0:0",
		"[::]:0",
		"192.168.1.10:0",
	}

	for _, addr := range cases {
		addr := addr
		t.Run(addr, func(t *testing.T) {
			t.Parallel()
			cfg := &config.Config{
				Addr:                  addr,
				BirdBrainSharedSecret: "secret-with-enough-bytes-to-be-real",
			}
			ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
			defer cancel()

			err := Run(ctx, cfg, slog.New(slog.NewTextHandler(io.Discard, nil)))
			if err == nil {
				t.Fatalf("Run(%q): want error, got nil", addr)
			}
			msg := err.Error()
			if !strings.Contains(msg, "loopback") {
				t.Fatalf("Run(%q): error %q must mention 'loopback'", addr, msg)
			}
			// Refusal happens BEFORE net.Listen — must not be the
			// "bind %s: %w" envelope from a real listen failure.
			if strings.HasPrefix(msg, "bind ") {
				t.Fatalf("Run(%q): refusal happened after net.Listen (got %q)", addr, msg)
			}
		})
	}
}

// Run must refuse to start if BirdBrainSharedSecret is empty. The Brain has
// no other authentication; binding without a secret would expose unauth'd
// endpoints on loopback. Loud-refusal-at-startup per bead spec.
func TestRun_RefusesEmptySharedSecret(t *testing.T) {
	t.Parallel()

	cfg := &config.Config{
		Addr:                  "127.0.0.1:0",
		BirdBrainSharedSecret: "",
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()

	err := Run(ctx, cfg, slog.New(slog.NewTextHandler(io.Discard, nil)))
	if err == nil {
		t.Fatalf("Run with empty secret: want error, got nil")
	}
	msg := strings.ToLower(err.Error())
	if !strings.Contains(msg, "secret") {
		t.Fatalf("Run with empty secret: error %q must mention 'secret'", err.Error())
	}
}
