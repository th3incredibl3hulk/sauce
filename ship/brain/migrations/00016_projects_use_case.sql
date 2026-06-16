-- +goose Up
ALTER TABLE projects ADD COLUMN IF NOT EXISTS use_case TEXT;

-- +goose Down
ALTER TABLE projects DROP COLUMN IF EXISTS use_case;
