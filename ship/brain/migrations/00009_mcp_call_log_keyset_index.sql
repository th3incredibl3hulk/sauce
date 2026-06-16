-- +goose NO TRANSACTION
-- +goose Up
-- CONCURRENT avoids ACCESS EXCLUSIVE lock during index rebuild.
DROP INDEX CONCURRENTLY IF EXISTS mcp_call_log_project_id_created_at_idx;
CREATE INDEX CONCURRENTLY mcp_call_log_project_id_created_at_id_idx
    ON mcp_call_log(project_id, created_at DESC, id DESC);

-- +goose Down
DROP INDEX CONCURRENTLY IF EXISTS mcp_call_log_project_id_created_at_id_idx;
CREATE INDEX CONCURRENTLY IF NOT EXISTS mcp_call_log_project_id_created_at_idx
    ON mcp_call_log(project_id, created_at DESC);
