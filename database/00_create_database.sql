-- Run against the maintenance database (postgres), not inside a transaction.
-- psql:  psql -h localhost -U postgres -d postgres -f 00_create_database.sql

SELECT 'CREATE DATABASE predictive_search'
WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = 'predictive_search')\gexec
