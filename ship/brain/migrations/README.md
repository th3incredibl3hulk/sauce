# Brain migrations

Migrations are managed by [goose](https://github.com/pressly/goose) and applied
by `brain/bin/brain migrate up`. Files in this directory are numbered
sequentially (`0000N_<short_name>.sql`).

## Migration 00013 — projects unique (tenant_id, lower(name)) preflight

`00013_projects_unique_name_preflight.sql` is a guard that runs before the
constraint migration `00014_projects_unique_name.sql`. Together they introduce
a case-insensitive unique index on `projects (tenant_id, lower(name))`. See
sauce-lsly design doc D2 for the rationale.

### What the preflight checks

It scans the `projects` table for any pair of rows that share both
`tenant_id` and `lower(name)`. If even one duplicate group exists the
migration raises an exception and goose aborts. We deliberately fail loud
rather than silently fix data — these deployments live in customer VPCs and
the operator must consciously rename or merge their data.

### What the operator sees

The error looks like:

```
ERROR: sauce-lsly preflight: duplicate (tenant_id, lower(name)) pairs detected;
  (tenant=<uuid>, name='acme', count=2), (tenant=<uuid>, name='foo', count=3)
HINT: see ship/brain/migrations/README.md for remediation SQL
```

### Remediation

1. Identify the offending rows. For each `(tenant_id, lower(name))` pair in
   the error message, list the project IDs:

   ```sql
   SELECT id, tenant_id, name, created_at
   FROM projects
   WHERE tenant_id = '<TENANT_UUID>'
     AND lower(name) = '<LOWER_NAME>'
   ORDER BY created_at ASC;
   ```

2. Decide which row keeps the canonical name. Rename the other(s) by
   suffixing the id so each name becomes unique:

   ```sql
   UPDATE projects
   SET name = name || ' (' || id || ')'
   WHERE id IN ('<DUP_ID_1>', '<DUP_ID_2>');
   ```

   Alternatively, merge the rows by re-pointing dependent foreign keys and
   deleting the duplicates — this is application-specific and must be done
   with care.

3. Re-run the migration:

   ```sh
   brain/bin/brain migrate up
   ```

The preflight has no DB side-effects when it passes; once duplicates are
resolved the `CREATE UNIQUE INDEX CONCURRENTLY` migration runs and the
write-path begins returning 409 Conflict on duplicate creates (see
sauce-lsly D3).

## If migration 00014 leaves an INVALID index

Migration `00014_projects_unique_name.sql` builds the unique index with
`CREATE UNIQUE INDEX CONCURRENTLY IF NOT EXISTS`. A `CONCURRENTLY` build
can fail mid-flight if a duplicate `(tenant_id, lower(name))` pair is
inserted between the preflight check (migration 00013) and when the
constraint becomes active. Postgres marks the partially-built index INVALID
and keeps the index name in the catalog. On retry, `IF NOT EXISTS` sees the
name already exists and skips creation — the unique constraint is silently
absent and the write-path does not return 409 Conflict as expected.

### Detect an INVALID index

Run this query:

```sql
SELECT i.indexrelname, x.indisvalid
FROM pg_stat_user_indexes i
JOIN pg_index x ON x.indexrelid = i.indexrelid
WHERE i.indexrelname = 'projects_tenant_id_lower_name_uidx';
```

If the query returns no rows, the index does not exist and migration 00014
has never run. If it returns `indisvalid = true`, the index is healthy and
no action is needed. If it returns `indisvalid = false`, the index is INVALID
and must be dropped and rebuilt.

### Remediation

Drop the INVALID index and re-run the migration:

```sql
DROP INDEX CONCURRENTLY projects_tenant_id_lower_name_uidx;
```

Then retry:

```sh
brain/bin/brain migrate up
```

The `DROP INDEX CONCURRENTLY` will not block writes. The `IF NOT EXISTS`
clause in 00014 will now proceed because the index name is gone from the
catalog. If the retry fails again, duplicates were inserted in the window
between preflight and index build — follow the **Remediation** steps in the
00013 section above, then retry migration again.
