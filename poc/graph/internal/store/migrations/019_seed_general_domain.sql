-- Intentionally one-way: the "general" domain is a bootstrap requirement.
-- Removing it requires first migrating all projects off this domain.
-- Seed the "general" domain node required by project creation defaults.
INSERT INTO nodes (slug, type, properties)
VALUES ('general', 'Domain', '{"name": "General", "definition": "Default domain for uncategorized concepts"}')
ON CONFLICT (slug) DO NOTHING;
