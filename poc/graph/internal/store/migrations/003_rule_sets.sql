CREATE TABLE IF NOT EXISTS rule_sets (
    name        TEXT PRIMARY KEY,
    description TEXT NOT NULL DEFAULT '',
    version     INT NOT NULL DEFAULT 1,
    rules       TEXT NOT NULL,
    predicates  JSONB NOT NULL DEFAULT '[]',
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
