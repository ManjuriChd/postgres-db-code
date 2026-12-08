-- Deterministic catalog of 5,000,000 rows built from the same model, provider,
-- and use-case lists as the reference predictive search.
-- Indexes are dropped for the load and rebuilt afterward.

SET maintenance_work_mem = '512MB';
SET synchronous_commit = off;

DROP INDEX IF EXISTS intelligence.models_model_name_trgm_idx;
DROP INDEX IF EXISTS intelligence.models_provider_trgm_idx;
DROP INDEX IF EXISTS intelligence.models_model_name_lower_idx;
DROP INDEX IF EXISTS intelligence.models_provider_lower_idx;
DROP INDEX IF EXISTS intelligence.models_global_usage_idx;
DROP INDEX IF EXISTS intelligence.models_model_name_sort_idx;
DROP INDEX IF EXISTS intelligence.models_provider_sort_idx;
DROP INDEX IF EXISTS intelligence.models_launch_date_sort_idx;
DROP INDEX IF EXISTS intelligence.models_use_case_sort_idx;
DROP INDEX IF EXISTS intelligence.models_reliability_sort_idx;
DROP INDEX IF EXISTS intelligence.models_name_usage_idx;
DROP INDEX IF EXISTS intelligence.models_provider_usage_idx;

TRUNCATE intelligence.models RESTART IDENTITY;

WITH catalogs AS (
    SELECT
        ARRAY[
            'Gemini 3',
            'Gemini 2.5 Pro',
            'Gemini 2.0 Flash',
            'GPT-5',
            'GPT-4.1',
            'o3',
            'Claude 3.7 Sonnet',
            'Claude 3.5 Haiku',
            'Llama 4',
            'Llama 3.3',
            'Mistral Large',
            'Mixtral 8x22B',
            'Command R+',
            'Grok 3',
            'DeepSeek R1',
            'Qwen 2.5',
            'Yi 34B',
            'Stable Diffusion 4',
            'Sora',
            'Nova'
        ]::text[] AS models,
        ARRAY[
            'Google',
            'OpenAI',
            'Anthropic',
            'Meta',
            'Microsoft',
            'Amazon',
            'Mistral',
            'Cohere',
            'xAI',
            'DeepSeek',
            'Hugging Face',
            'NVIDIA',
            'Alibaba',
            'Baidu',
            'Stability AI'
        ]::text[] AS providers,
        ARRAY[
            'Code Generation',
            'Customer Support',
            'Search',
            'Analytics',
            'Content Creation',
            'Security',
            'Science',
            'Education',
            'Multimodal',
            'Agentic Workflows'
        ]::text[] AS use_cases
)
INSERT INTO intelligence.models (
    model_name,
    provider,
    launch_date,
    use_case,
    global_usage,
    reliability_score
)
SELECT
    c.models[1 + (abs(hashtextextended(gs.n::text, 1::bigint)) % cardinality(c.models))::int],
    c.providers[1 + (abs(hashtextextended(gs.n::text, 2::bigint)) % cardinality(c.providers))::int],
    DATE '2018-01-01' + (abs(hashtextextended(gs.n::text, 3::bigint)) % (365 * 9))::int,
    c.use_cases[1 + (abs(hashtextextended(gs.n::text, 4::bigint)) % cardinality(c.use_cases))::int],
    (abs(hashtextextended(gs.n::text, 5::bigint)) % 101)::smallint,
    (35 + (abs(hashtextextended(gs.n::text, 6::bigint)) % 66))::smallint
FROM generate_series(1, 5000000) AS gs(n)
CROSS JOIN catalogs c;

CREATE INDEX models_model_name_trgm_idx
    ON intelligence.models USING gin (lower(model_name) gin_trgm_ops);

CREATE INDEX models_provider_trgm_idx
    ON intelligence.models USING gin (lower(provider) gin_trgm_ops);

CREATE INDEX models_model_name_lower_idx
    ON intelligence.models (lower(model_name));

CREATE INDEX models_provider_lower_idx
    ON intelligence.models (lower(provider));

CREATE INDEX models_global_usage_idx
    ON intelligence.models (global_usage DESC, id);

CREATE INDEX models_model_name_sort_idx
    ON intelligence.models (model_name, id);

CREATE INDEX models_provider_sort_idx
    ON intelligence.models (provider, id);

CREATE INDEX models_launch_date_sort_idx
    ON intelligence.models (launch_date, id);

CREATE INDEX models_use_case_sort_idx
    ON intelligence.models (use_case, id);

CREATE INDEX models_reliability_sort_idx
    ON intelligence.models (reliability_score, id);

CREATE INDEX models_name_usage_idx
    ON intelligence.models (lower(model_name), global_usage DESC, id);

CREATE INDEX models_provider_usage_idx
    ON intelligence.models (lower(provider), global_usage DESC, id);

ANALYZE intelligence.models;
