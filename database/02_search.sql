-- Predictive search queries.
--
-- Behaviour matches the reference intelligence grid:
--   1. Empty query returns the full catalog.
--   2. An exact model name or provider (case-insensitive) returns only those rows.
--   3. Otherwise match by substring, then trigram similarity (typo tolerance).
--   4. Suggestions rank exact matches first (score 0 is best), then prefix, then fuzzy.
-- Sorting and paging happen in the database. Page size is chosen by the caller (API default 20).

CREATE OR REPLACE FUNCTION intelligence.search_models(
    p_q text,
    p_sort_key text,
    p_sort_dir text,
    p_offset integer,
    p_limit integer
)
RETURNS TABLE (
    id bigint,
    model_name text,
    provider text,
    launch_date date,
    use_case text,
    global_usage smallint,
    reliability_score smallint,
    total_count bigint
)
LANGUAGE plpgsql
STABLE
AS $$
DECLARE
    v_term text := lower(btrim(coalesce(p_q, '')));
    v_sort text;
    v_dir text;
    v_offset integer := GREATEST(coalesce(p_offset, 0), 0);
    v_limit integer := LEAST(GREATEST(coalesce(p_limit, 20), 1), 100);
    v_sql text;
BEGIN
    v_sort := CASE p_sort_key
        WHEN 'modelName' THEN 'model_name'
        WHEN 'provider' THEN 'provider'
        WHEN 'launchDate' THEN 'launch_date'
        WHEN 'useCase' THEN 'use_case'
        WHEN 'globalUsage' THEN 'global_usage'
        WHEN 'reliabilityScore' THEN 'reliability_score'
        ELSE 'global_usage'
    END;

    v_dir := CASE lower(coalesce(p_sort_dir, 'desc'))
        WHEN 'asc' THEN 'ASC'
        ELSE 'DESC'
    END;

    -- %% becomes a single % after format(). %L quotes the term. %I quotes the sort column.
    v_sql := format($query$
        WITH params AS (
            SELECT %L::text AS term
        ),
        exact AS (
            SELECT
                EXISTS (
                    SELECT 1
                    FROM intelligence.models m
                    CROSS JOIN params p
                    WHERE lower(m.model_name) = p.term
                ) AS has_model,
                EXISTS (
                    SELECT 1
                    FROM intelligence.models m
                    CROSS JOIN params p
                    WHERE lower(m.provider) = p.term
                ) AS has_provider
        ),
        filtered AS (
            SELECT m.*
            FROM intelligence.models m
            CROSS JOIN params p
            CROSS JOIN exact e
            WHERE p.term = ''
               OR (
                    (e.has_model OR e.has_provider)
                    AND (lower(m.model_name) = p.term OR lower(m.provider) = p.term)
                  )
               OR (
                    p.term <> ''
                    AND NOT (e.has_model OR e.has_provider)
                    AND (
                        lower(m.model_name) LIKE '%%' || p.term || '%%'
                        OR lower(m.provider) LIKE '%%' || p.term || '%%'
                        OR (
                            char_length(p.term) > 2
                            AND (
                                similarity(lower(m.model_name), p.term) > 0.28
                                OR similarity(lower(m.provider), p.term) > 0.28
                                OR word_similarity(p.term, lower(m.model_name)) > 0.40
                                OR word_similarity(p.term, lower(m.provider)) > 0.40
                            )
                        )
                    )
                  )
        )
        SELECT
            f.id,
            f.model_name,
            f.provider,
            f.launch_date,
            f.use_case,
            f.global_usage,
            f.reliability_score,
            COUNT(*) OVER() AS total_count
        FROM filtered f
        ORDER BY f.%I %s, f.id ASC
        OFFSET %s
        LIMIT %s
    $query$, v_term, v_sort, v_dir, v_offset, v_limit);

    RETURN QUERY EXECUTE v_sql;
END;
$$;

CREATE OR REPLACE FUNCTION intelligence.suggest(p_q text)
RETURNS TABLE (
    kind text,
    value text,
    score real
)
LANGUAGE sql
STABLE
AS $$
    WITH params AS (
        SELECT lower(btrim(coalesce(p_q, ''))) AS term
    ),
    model_hits AS (
        SELECT
            'model'::text AS kind,
            m.model_name AS value,
            CASE
                WHEN lower(m.model_name) = p.term THEN 0::real
                WHEN lower(m.model_name) LIKE p.term || '%' THEN 0.05::real
                WHEN lower(m.model_name) LIKE '%' || p.term || '%' THEN 0.20::real
                ELSE (1 - GREATEST(
                    similarity(lower(m.model_name), p.term),
                    word_similarity(p.term, lower(m.model_name))
                ))::real
            END AS score
        FROM (SELECT DISTINCT model_name FROM intelligence.models) m
        CROSS JOIN params p
        WHERE p.term <> ''
          AND (
                lower(m.model_name) LIKE '%' || p.term || '%'
                OR similarity(lower(m.model_name), p.term) > 0.25
                OR word_similarity(p.term, lower(m.model_name)) > 0.35
          )
        ORDER BY score, value
        LIMIT 6
    ),
    provider_hits AS (
        SELECT
            'provider'::text AS kind,
            m.provider AS value,
            CASE
                WHEN lower(m.provider) = p.term THEN 0::real
                WHEN lower(m.provider) LIKE p.term || '%' THEN 0.05::real
                WHEN lower(m.provider) LIKE '%' || p.term || '%' THEN 0.20::real
                ELSE (1 - GREATEST(
                    similarity(lower(m.provider), p.term),
                    word_similarity(p.term, lower(m.provider))
                ))::real
            END AS score
        FROM (SELECT DISTINCT provider FROM intelligence.models) m
        CROSS JOIN params p
        WHERE p.term <> ''
          AND (
                lower(m.provider) LIKE '%' || p.term || '%'
                OR similarity(lower(m.provider), p.term) > 0.25
                OR word_similarity(p.term, lower(m.provider)) > 0.35
          )
        ORDER BY score, value
        LIMIT 6
    )
    SELECT kind, value, score
    FROM (
        SELECT * FROM model_hits
        UNION ALL
        SELECT * FROM provider_hits
    ) hits
    ORDER BY score, value
    LIMIT 8;
$$;
