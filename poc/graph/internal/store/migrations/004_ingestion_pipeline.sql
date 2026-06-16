-- Staging table for ingested documents
CREATE TABLE IF NOT EXISTS ingest_documents (
  id            BIGSERIAL PRIMARY KEY,
  source        TEXT NOT NULL,
  path          TEXT NOT NULL,
  mime_type     TEXT NOT NULL DEFAULT '',
  content_hash  TEXT NOT NULL DEFAULT '',
  raw_text      TEXT,
  char_count    INT NOT NULL DEFAULT 0,
  status        TEXT NOT NULL DEFAULT 'pending',  -- pending | extracted | chunked | failed
  error         TEXT NOT NULL DEFAULT '',
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE(source, path)
);

-- Document chunks with embeddings
CREATE TABLE IF NOT EXISTS chunks (
  id            BIGSERIAL PRIMARY KEY,
  document_id   BIGINT NOT NULL REFERENCES ingest_documents(id) ON DELETE CASCADE,
  chunk_index   INT NOT NULL,
  text          TEXT NOT NULL,
  heading       TEXT NOT NULL DEFAULT '',
  char_offset   INT NOT NULL DEFAULT 0,
  embedding     vector(768),
  cluster_id    INT,
  sensitivity   TEXT,  -- sensitive | public | null
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
  UNIQUE(document_id, chunk_index)
);

CREATE INDEX IF NOT EXISTS idx_chunks_document ON chunks(document_id);
CREATE INDEX IF NOT EXISTS idx_chunks_cluster ON chunks(cluster_id);

-- Chunk clusters
CREATE TABLE IF NOT EXISTS clusters (
  id            SERIAL PRIMARY KEY,
  centroid      vector(768),
  chunk_count   INT NOT NULL DEFAULT 0,
  label         TEXT NOT NULL DEFAULT '',
  sensitivity   TEXT,
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Extracted facts (bridge between chunks and concepts)
CREATE TABLE IF NOT EXISTS facts (
  id            BIGSERIAL PRIMARY KEY,
  chunk_id      BIGINT REFERENCES chunks(id) ON DELETE SET NULL,
  cluster_id    INT REFERENCES clusters(id) ON DELETE SET NULL,
  statement     TEXT NOT NULL,
  subject       TEXT NOT NULL DEFAULT '',
  domain        TEXT NOT NULL DEFAULT '',
  fact_type     TEXT NOT NULL DEFAULT 'definition',  -- definition | relationship | constraint | policy
  confidence    REAL NOT NULL DEFAULT 0,
  embedding     vector(768),
  concept_slug  TEXT NOT NULL DEFAULT '',
  status        TEXT NOT NULL DEFAULT 'extracted',  -- extracted | merged | discarded
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_facts_cluster ON facts(cluster_id);
CREATE INDEX IF NOT EXISTS idx_facts_status ON facts(status);
