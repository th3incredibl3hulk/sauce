-- Source connector OAuth tokens.
CREATE TABLE IF NOT EXISTS oauth_tokens (
    connector     TEXT PRIMARY KEY,
    access_token  TEXT NOT NULL,
    refresh_token TEXT NOT NULL DEFAULT '',
    token_type    TEXT NOT NULL DEFAULT 'Bearer',
    expiry        TIMESTAMPTZ,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Connector configurations per project.
CREATE TABLE IF NOT EXISTS connector_configs (
    id           TEXT PRIMARY KEY,
    project_id   TEXT REFERENCES projects(id),
    connector    TEXT NOT NULL,
    config       JSONB NOT NULL DEFAULT '{}',
    enabled      BOOLEAN NOT NULL DEFAULT true,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS idx_connector_configs_project ON connector_configs(project_id);

-- Tracks documents processed by crawls (for incremental).
CREATE TABLE IF NOT EXISTS crawl_documents (
    id              SERIAL PRIMARY KEY,
    connector_id    TEXT NOT NULL REFERENCES connector_configs(id) ON DELETE CASCADE,
    external_id     TEXT NOT NULL,
    title           TEXT NOT NULL DEFAULT '',
    url             TEXT NOT NULL DEFAULT '',
    content_hash    TEXT NOT NULL DEFAULT '',
    last_modified   TIMESTAMPTZ,
    last_crawled    TIMESTAMPTZ NOT NULL DEFAULT now(),
    status          TEXT NOT NULL DEFAULT 'ok',
    concepts_found  INT NOT NULL DEFAULT 0,
    UNIQUE(connector_id, external_id)
);

CREATE INDEX IF NOT EXISTS idx_crawl_docs_connector ON crawl_documents(connector_id);

-- Crawl run history.
CREATE TABLE IF NOT EXISTS crawl_runs (
    id              SERIAL PRIMARY KEY,
    connector_id    TEXT NOT NULL REFERENCES connector_configs(id) ON DELETE CASCADE,
    project_id      TEXT REFERENCES projects(id),
    status          TEXT NOT NULL DEFAULT 'running',
    started_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    finished_at     TIMESTAMPTZ,
    docs_found      INT NOT NULL DEFAULT 0,
    docs_processed  INT NOT NULL DEFAULT 0,
    docs_skipped    INT NOT NULL DEFAULT 0,
    concepts_total  INT NOT NULL DEFAULT 0,
    error_message   TEXT NOT NULL DEFAULT ''
);

CREATE INDEX IF NOT EXISTS idx_crawl_runs_connector ON crawl_runs(connector_id);
CREATE INDEX IF NOT EXISTS idx_crawl_runs_status ON crawl_runs(status);
