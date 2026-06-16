FROM golang:1.26-alpine AS builder

RUN apk add --no-cache git

WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download

COPY . .

ARG VERSION=dev
ARG COMMIT=unknown

RUN CGO_ENABLED=0 go build \
    -ldflags "-X github.com/collibra/context-engine/internal/version.Version=${VERSION} -X github.com/collibra/context-engine/internal/version.Commit=${COMMIT}" \
    -o /bin/server ./cmd/server

RUN CGO_ENABLED=0 go build \
    -ldflags "-X github.com/collibra/context-engine/internal/version.Version=${VERSION} -X github.com/collibra/context-engine/internal/version.Commit=${COMMIT}" \
    -o /bin/ce ./cmd/cli

FROM alpine:3.21

RUN apk add --no-cache ca-certificates tzdata

COPY --from=builder /bin/server /usr/local/bin/server
COPY --from=builder /bin/ce /usr/local/bin/ce

EXPOSE 8080

ENTRYPOINT ["server"]
