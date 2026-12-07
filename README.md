# Predictive search database

PostgreSQL schema, search functions, and seed data for the intelligence catalog. The .NET API and Angular app live in their own repositories. They should call the functions in `database/02_search.sql`.

Search behavior:

- An empty query returns the full catalog.
- An exact model name or provider (case-insensitive) returns only that name.
- Any other query matches by substring, then trigram similarity (`pg_trgm`) so small typos still hit.
- `intelligence.suggest` ranks exact names first. A score of `0` is the best match.
- `intelligence.search_models` sorts and pages in the database. The API should request 20 rows at a time.

## Apply

`psql` is installed with PostgreSQL 19 but is not on PATH. The script uses `C:\Program Files\PostgreSQL\19\bin\psql.exe`.

```powershell
.\database\apply.ps1 -Password 'YOUR_POSTGRES_PASSWORD'
```

That creates the `predictive_search` database, `intelligence.models`, trigram indexes, both functions, and 5,000,000 seed rows. The seed can take several minutes.

Sample calls are in `database/04_examples.sql`:

```powershell
$env:PGPASSWORD = 'YOUR_POSTGRES_PASSWORD'
& "C:\Program Files\PostgreSQL\19\bin\psql.exe" -h localhost -U postgres -d predictive_search -f database\04_examples.sql
```

## Functions the API should call

```sql
SELECT *
FROM intelligence.search_models('gemni', 'globalUsage', 'desc', 0, 20);

SELECT kind, value, score
FROM intelligence.suggest('gemni');
```

`search_models` returns `id`, `model_name`, `provider`, `launch_date`, `use_case`, `global_usage`, `reliability_score`, and `total_count`. Sort keys are `modelName`, `provider`, `launchDate`, `useCase`, `globalUsage`, and `reliabilityScore`. Direction is `asc` or `desc`.
