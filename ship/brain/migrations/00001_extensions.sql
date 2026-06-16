-- +goose Up
-- pgvector is pre-installed by ship/init-db.sql at container start, but
-- declaring it here keeps the schema self-documenting and ensures the
-- extension exists even on a Postgres instance that didn't run our init
-- script (Phase 2+ customer DBs, ad-hoc test setups).
CREATE EXTENSION IF NOT EXISTS vector;

-- +goose Down
DROP EXTENSION IF EXISTS vector;
