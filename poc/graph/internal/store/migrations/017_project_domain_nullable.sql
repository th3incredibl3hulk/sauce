-- Drop the FK constraint on projects.domain_slug so projects can be created
-- without a pre-existing domain node. Domains are now derived from content,
-- not required at project creation time.
ALTER TABLE projects DROP CONSTRAINT IF EXISTS projects_domain_slug_fkey;
ALTER TABLE projects ALTER COLUMN domain_slug DROP NOT NULL;
ALTER TABLE projects ALTER COLUMN domain_slug SET DEFAULT '';
