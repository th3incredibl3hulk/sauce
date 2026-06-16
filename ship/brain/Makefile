VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo "dev")
COMMIT  ?= $(shell git rev-parse --short HEAD 2>/dev/null || echo "unknown")
LDFLAGS  = -ldflags "-X github.com/collibra/finch/internal/version.Version=$(VERSION) -X github.com/collibra/finch/internal/version.Commit=$(COMMIT)"

# Resolve mise-pinned tools (see ship/mise.toml) so targets work without
# relying on the caller's shell having mise activated. `mise exec --` is
# a no-op when the tool is already on PATH, so this is safe everywhere.
GOLANGCI_LINT ?= mise exec -- golangci-lint

.PHONY: build test lint fmt run clean

build:
	go build $(LDFLAGS) -o bin/brain ./cmd/brain

test:
	go test ./... -race -count=1

lint:
	@bad=$$(gofmt -l .); if [ -n "$$bad" ]; then echo "gofmt needs:"; echo "$$bad"; exit 1; fi
	go vet ./...
	$(GOLANGCI_LINT) run ./...

fmt:
	gofmt -w .

run: build
	./bin/brain serve

clean:
	rm -rf bin/
