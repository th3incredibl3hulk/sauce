-- +goose Up
-- Phase-0: only 'explore' and 'admin' server IDs are supported.
-- This two-value list is intentional; extend it when new server types are added.
--
-- NOT VALID adds the constraint without scanning existing rows, avoiding an
-- ACCESS EXCLUSIVE lock on the full table. VALIDATE CONSTRAINT then scans
-- under a weaker ShareUpdateExclusiveLock (concurrent reads and writes proceed).
-- Both statements run in the same transaction; that is intentional and correct —
-- the two-step lock downgrade works even within a transaction.
ALTER TABLE mcp_servers
    ADD CONSTRAINT mcp_servers_server_id_check CHECK (server_id IN ('explore', 'admin')) NOT VALID;
ALTER TABLE mcp_servers VALIDATE CONSTRAINT mcp_servers_server_id_check;

-- +goose Down
ALTER TABLE mcp_servers DROP CONSTRAINT mcp_servers_server_id_check;
