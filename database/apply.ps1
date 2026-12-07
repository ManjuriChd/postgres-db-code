param(
    [string]$DbHost = "localhost",
    [int]$Port = 5432,
    [string]$User = "postgres",
    [Parameter(Mandatory = $true)]
    [string]$Password
)

$ErrorActionPreference = "Stop"
$psql = "C:\Program Files\PostgreSQL\19\bin\psql.exe"
if (-not (Test-Path $psql)) {
    throw "psql was not found at $psql"
}

$env:PGPASSWORD = $Password
$root = $PSScriptRoot

function Invoke-Psql {
    param(
        [string]$Database,
        [string]$File
    )
    Write-Host "Applying $File to $Database"
    & $psql -h $DbHost -p $Port -U $User -d $Database -v ON_ERROR_STOP=1 -f (Join-Path $root $File)
    if ($LASTEXITCODE -ne 0) {
        throw "psql failed on $File (exit $LASTEXITCODE)"
    }
}

Invoke-Psql -Database "postgres" -File "00_create_database.sql"
Invoke-Psql -Database "predictive_search" -File "01_schema.sql"
Invoke-Psql -Database "predictive_search" -File "02_search.sql"
Invoke-Psql -Database "predictive_search" -File "03_seed.sql"

Write-Host "Database predictive_search is ready."
