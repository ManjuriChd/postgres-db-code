-- Sample calls. Run after apply.ps1, against the predictive_search database.
-- Score 0 is the best suggestion. Exact model or provider names filter the grid to that name only.

SELECT kind, value, score
FROM intelligence.suggest('gemni');

SELECT kind, value, score
FROM intelligence.suggest('open');

SELECT model_name, provider, global_usage, total_count
FROM intelligence.search_models('Google', 'globalUsage', 'desc', 0, 20);

SELECT model_name, provider, use_case, total_count
FROM intelligence.search_models('gpt', 'modelName', 'asc', 0, 20);

SELECT model_name, provider, launch_date, global_usage, total_count
FROM intelligence.search_models('', 'globalUsage', 'desc', 0, 20);
