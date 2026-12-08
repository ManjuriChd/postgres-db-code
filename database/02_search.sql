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
-- single count, then LIMIT/OFFSET. Partial matches and suggestions use the small
-- distinct name lists, not a scan of the catalog.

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
#variable_conflict use_column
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
    v_model_names text[] := ARRAY[]::text[];
    v_provider_names text[] := ARRAY[]::text[];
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

    -- Partial and typo searches match the small name lists, then page those exact
    -- names. Scanning all 5M rows here is what left the grid blank while typing.
    EXECUTE format($names$
        SELECT coalesce(array_agg(lower(matched.name)), ARRAY[]::text[])
        FROM (
            WITH RECURSIVE names AS (
                (
                    SELECT m.model_name AS name
                    FROM intelligence.models m
                    ORDER BY m.model_name
                    LIMIT 1
                )
                UNION ALL
                SELECT next_name.name
                FROM names
                CROSS JOIN LATERAL (
                    SELECT m.model_name AS name
                    FROM intelligence.models m
                    WHERE m.model_name > names.name
                    ORDER BY m.model_name
                    LIMIT 1
                ) AS next_name
            )
            SELECT names.name
            FROM names
            WHERE lower(names.name) LIKE '%%' || %L || '%%'
               OR (
                    char_length(%L) > 2
                    AND (
                        similarity(lower(names.name), %L) > 0.28
                        OR word_similarity(%L, lower(names.name)) > 0.40
                    )
               )
        ) AS matched
    $names$, v_term, v_term, v_term, v_term)
        INTO v_model_names;

    EXECUTE format($names$
        SELECT coalesce(array_agg(lower(matched.name)), ARRAY[]::text[])
        FROM (
            WITH RECURSIVE names AS (
                (
                    SELECT m.provider AS name
                    FROM intelligence.models m
                    ORDER BY m.provider
                    LIMIT 1
                )
                UNION ALL
                SELECT next_name.name
                FROM names
                CROSS JOIN LATERAL (
                    SELECT m.provider AS name
                    FROM intelligence.models m
                    WHERE m.provider > names.name
                    ORDER BY m.provider
                    LIMIT 1
                ) AS next_name
            )
            SELECT names.name
            FROM names
            WHERE lower(names.name) LIKE '%%' || %L || '%%'
               OR (
                    char_length(%L) > 2
                    AND (
                        similarity(lower(names.name), %L) > 0.28
                        OR word_similarity(%L, lower(names.name)) > 0.40
                    )
               )
        ) AS matched
    $names$, v_term, v_term, v_term, v_term)
        INTO v_provider_names;

    IF coalesce(cardinality(v_model_names), 0) = 0
       AND coalesce(cardinality(v_provider_names), 0) = 0 THEN
        RETURN;
    END IF;

    EXECUTE format(
        $count$
        SELECT count(*)
        FROM intelligence.models m
        WHERE lower(m.model_name) = ANY(%L::text[])
           OR lower(m.provider) = ANY(%L::text[])
        $count$,
        v_model_names,
        v_provider_names)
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
        WHERE lower(m.model_name) = ANY(%L::text[])
           OR lower(m.provider) = ANY(%L::text[])
        ORDER BY m.%I %s, m.id ASC
        OFFSET %s
        LIMIT %s
    $query$, v_total, v_model_names, v_provider_names, v_sort, v_dir, v_offset, v_limit);

    RETURN QUERY EXECUTE v_sql;
END;
$$;

CREATE OR REPLACE FUNCTION intelligence.suggest(p_q text)
RETURNS TABLE (
    kind text,
    value text,
    score real
)
LANGUAGE plpgsql
STABLE
AS $$
#variable_conflict use_column
DECLARE
    v_term text := lower(btrim(coalesce(p_q, '')));
BEGIN
    IF v_term = '' OR char_length(v_term) > 200 THEN
        RETURN;
    END IF;

    -- Distinct names are a few dozen values. Walking the name index keeps
    -- type-ahead off the 5M-row scan that made this dropdown lag the grid.
    RETURN QUERY
    WITH model_names AS (
        WITH RECURSIVE names AS (
            (
                SELECT m.model_name AS name
                FROM intelligence.models m
                ORDER BY m.model_name
                LIMIT 1
            )
            UNION ALL
            SELECT next_name.name
            FROM names
            CROSS JOIN LATERAL (
                SELECT m.model_name AS name
                FROM intelligence.models m
                WHERE m.model_name > names.name
                ORDER BY m.model_name
                LIMIT 1
            ) AS next_name
        )
        SELECT names.name
        FROM names
    ),
    provider_names AS (
        WITH RECURSIVE names AS (
            (
                SELECT m.provider AS name
                FROM intelligence.models m
                ORDER BY m.provider
                LIMIT 1
            )
            UNION ALL
            SELECT next_name.name
            FROM names
            CROSS JOIN LATERAL (
                SELECT m.provider AS name
                FROM intelligence.models m
                WHERE m.provider > names.name
                ORDER BY m.provider
                LIMIT 1
            ) AS next_name
        )
        SELECT names.name
        FROM names
    ),
    model_hits AS (
        SELECT
            'model'::text AS kind,
            n.name AS value,
            CASE
                WHEN lower(n.name) = v_term THEN 0::real
                WHEN lower(n.name) LIKE v_term || '%' THEN 0.05::real
                WHEN lower(n.name) LIKE '%' || v_term || '%' THEN 0.20::real
                ELSE (1 - GREATEST(
                    similarity(lower(n.name), v_term),
                    word_similarity(v_term, lower(n.name))
                ))::real
            END AS score
        FROM model_names n
        WHERE lower(n.name) LIKE '%' || v_term || '%'
           OR similarity(lower(n.name), v_term) > 0.25
           OR word_similarity(v_term, lower(n.name)) > 0.35
        ORDER BY score, n.name
        LIMIT 6
    ),
    provider_hits AS (
        SELECT
            'provider'::text AS kind,
            n.name AS value,
            CASE
                WHEN lower(n.name) = v_term THEN 0::real
                WHEN lower(n.name) LIKE v_term || '%' THEN 0.05::real
                WHEN lower(n.name) LIKE '%' || v_term || '%' THEN 0.20::real
                ELSE (1 - GREATEST(
                    similarity(lower(n.name), v_term),
                    word_similarity(v_term, lower(n.name))
                ))::real
            END AS score
        FROM provider_names n
        WHERE lower(n.name) LIKE '%' || v_term || '%'
           OR similarity(lower(n.name), v_term) > 0.25
           OR word_similarity(v_term, lower(n.name)) > 0.35
        ORDER BY score, n.name
        LIMIT 6
    )
    SELECT hits.kind, hits.value, hits.score
    FROM (
        SELECT * FROM model_hits
        UNION ALL
        SELECT * FROM provider_hits
    ) hits
    ORDER BY hits.score, hits.value
    LIMIT 8;
END;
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
