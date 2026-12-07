-- Intelligence catalog used by the predictive search.
-- Re-runnable: drops and recreates the intelligence schema.

DROP SCHEMA IF EXISTS intelligence CASCADE;
CREATE SCHEMA intelligence;

CREATE EXTENSION IF NOT EXISTS pg_trgm;

CREATE TABLE intelligence.models (
    id                  bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    model_name          text NOT NULL,
    provider            text NOT NULL,
    launch_date         date NOT NULL,
    use_case            text NOT NULL,
    global_usage        smallint NOT NULL CHECK (global_usage BETWEEN 0 AND 100),
    reliability_score   smallint NOT NULL CHECK (reliability_score BETWEEN 0 AND 100)
);

COMMENT ON TABLE intelligence.models IS
    'AI model catalog. Search matches model name and provider, with exact names winning over fuzzy matches.';

-- Indexes are created in 03_seed.sql after the 5 million row load.
