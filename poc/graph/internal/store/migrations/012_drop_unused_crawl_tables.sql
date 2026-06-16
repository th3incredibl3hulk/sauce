-- Drop unused connector/crawl tables.
-- These were created in 003_connector_crawls.sql but never used —
-- the application uses an in-memory FakeCrawlStore instead.

-- crawl_documents and crawl_runs have FK references to connector_configs,
-- so they must be dropped first.
BEGIN;
DROP TABLE IF EXISTS crawl_runs;
DROP TABLE IF EXISTS crawl_documents;
DROP TABLE IF EXISTS connector_configs;
DROP TABLE IF EXISTS oauth_tokens;
COMMIT;
