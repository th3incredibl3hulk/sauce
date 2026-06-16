BEGIN;

-- Add extraction_method column to facts table
ALTER TABLE facts ADD COLUMN IF NOT EXISTS extraction_method TEXT NOT NULL DEFAULT 'llm';

COMMIT;
