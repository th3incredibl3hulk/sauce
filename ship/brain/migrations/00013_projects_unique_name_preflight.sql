-- +goose Up
-- +goose StatementBegin
DO $$
DECLARE
  dup_count INT;
  dup_summary TEXT;
BEGIN
  SELECT count(*), string_agg(format('(tenant=%s, name=%L, count=%s)', tenant_id, lname, c), ', ')
    INTO dup_count, dup_summary
  FROM (
    SELECT tenant_id, lower(name) AS lname, count(*) AS c
    FROM projects
    GROUP BY tenant_id, lower(name)
    HAVING count(*) > 1
  ) d;
  IF dup_count > 0 THEN
    RAISE EXCEPTION 'sauce-lsly preflight: duplicate (tenant_id, lower(name)) pairs detected; %', dup_summary
      USING HINT = 'see ship/brain/migrations/README.md for remediation SQL';
  END IF;
END $$;
-- +goose StatementEnd

-- +goose Down
-- no-op (preflight has no DB effect when it passes)
SELECT 1;
