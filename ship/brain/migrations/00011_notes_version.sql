-- +goose Up
-- DEPLOY ORDER: run this migration before deploying the new Brain binary.
-- The new binary scans the version column; old binary is safe to run alongside new schema.
ALTER TABLE notes ADD COLUMN version BIGINT NOT NULL DEFAULT 1;

-- +goose Down
-- ROLLBACK ORDER: deploy old Brain binary before running goose down.
-- Dropping this column while the new binary serves traffic will crash scanNote.
ALTER TABLE notes DROP COLUMN version;
