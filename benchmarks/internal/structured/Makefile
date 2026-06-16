.PHONY: test lint fmt fmt-check

test:
	go test ./... -race -count=1

lint:
	go vet ./...

fmt:
	gofmt -w .

fmt-check:
	@bad=$$(gofmt -l .); \
	if [ -n "$$bad" ]; then echo "gofmt needs:"; echo "$$bad"; exit 1; fi
