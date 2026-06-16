-- +goose NO TRANSACTION
-- +goose Up
CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS projects_tenant_id_lower_name_uidx
  ON projects (tenant_id, lower(name));

-- +goose Down
DROP INDEX CONCURRENTLY IF EXISTS projects_tenant_id_lower_name_uidx;
