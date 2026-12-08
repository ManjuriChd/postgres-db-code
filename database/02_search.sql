-- Predictive search queries.
--
-- Behaviour matches the reference intelligence grid:
--   1. Empty query returns the full catalog.
--   2. An exact model name or provider (case-insensitive) returns only those rows.
--   3. Otherwise match by substring, then trigram similarity (typo tolerance).
--   4. Suggestions rank exact matches first (score 0 is best), then prefix, then fuzzy.
-- Sorting and paging happen in the database. Page size is chosen by the caller (API default 20).
-- An empty query pages with an ordered index and an estimated total. It does not
-- recount or re-sort the catalog on every scroll. Exact names do the same with a
-- single count, then LIMIT/OFFSET. Fuzzy matches still scan.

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
    v_total bigint;
    v_has_model boolean := false;
    v_has_provider boolean := false;
    v_where text;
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

    -- Empty catalog: index order + LIMIT. Counting 5M rows here is what made every
    -- scroll page take as long as the first page.
    IF v_term = '' THEN
        SELECT CASE
                   WHEN c.reltuples > 0 THEN c.reltuples::bigint
                   ELSE (SELECT count(*) FROM intelligence.models)
               END
        INTO v_total
        FROM pg_class c
        WHERE c.oid = 'intelligence.models'::regclass;

        v_total := coalesce(v_total, 0);

        v_sql := format($query$
            SELECT
                m.id,
                m.model_name,
                m.provider,
                m.launch_date,
                m.use_case,
                m.global_usage,
                m.reliability_score,
                %s::bigint
            FROM intelligence.models m
            ORDER BY m.%I %s, m.id ASC
            OFFSET %s
            LIMIT %s
        $query$, v_total, v_sort, v_dir, v_offset, v_limit);

        RETURN QUERY EXECUTE v_sql;
        RETURN;
    END IF;

    SELECT EXISTS (
               SELECT 1 FROM intelligence.models m WHERE lower(m.model_name) = v_term
           ),
           EXISTS (
               SELECT 1 FROM intelligence.models m WHERE lower(m.provider) = v_term
           )
    INTO v_has_model, v_has_provider;

    -- Exact model or provider: one indexed count, then a page. Not a window over the sort.
    IF v_has_model OR v_has_provider THEN
        IF v_has_model AND NOT v_has_provider THEN
            v_where := format('lower(m.model_name) = %L', v_term);
        ELSIF v_has_provider AND NOT v_has_model THEN
            v_where := format('lower(m.provider) = %L', v_term);
        ELSE
            v_where := format(
                '(lower(m.model_name) = %L OR lower(m.provider) = %L)',
                v_term,
                v_term);
        END IF;

        EXECUTE format('SELECT count(*) FROM intelligence.models m WHERE %s', v_where)
            INTO v_total;

        v_sql := format($query$
            SELECT
                m.id,
                m.model_name,
                m.provider,
                m.launch_date,
                m.use_case,
                m.global_usage,
                m.reliability_score,
                %s::bigint
            FROM intelligence.models m
            WHERE %s
            ORDER BY m.%I %s, m.id ASC
            OFFSET %s
            LIMIT %s
        $query$, v_total, v_where, v_sort, v_dir, v_offset, v_limit);

        RETURN QUERY EXECUTE v_sql;
        RETURN;
    END IF;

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

-- Page the catalog and exact-name results from an index instead of sorting the match set.
CREATE INDEX IF NOT EXISTS models_model_name_sort_idx
    ON intelligence.models (model_name, id);

CREATE INDEX IF NOT EXISTS models_provider_sort_idx
    ON intelligence.models (provider, id);

CREATE INDEX IF NOT EXISTS models_launch_date_sort_idx
    ON intelligence.models (launch_date, id);

CREATE INDEX IF NOT EXISTS models_use_case_sort_idx
    ON intelligence.models (use_case, id);

CREATE INDEX IF NOT EXISTS models_reliability_sort_idx
    ON intelligence.models (reliability_score, id);

CREATE INDEX IF NOT EXISTS models_name_usage_idx
    ON intelligence.models (lower(model_name), global_usage DESC, id);

CREATE INDEX IF NOT EXISTS models_provider_usage_idx
    ON intelligence.models (lower(provider), global_usage DESC, id);
