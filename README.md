# Trino Multi-Source Analytics Stack (Portfolio Copy)

Containerized analytics platform that federates MongoDB, PostgreSQL, and S3/MinIO through Trino, with Apache Superset for dashboarding.

## Why this repo exists

This is a shareable, portfolio-ready copy of a production-style data platform setup.

- Private `.env` files and credentials were removed.
- Verification output artifacts were removed.
- CI compose validation and architecture docs were added.

## What it demonstrates

- Data federation via Trino catalogs (`mongodb`, `postgresql`, `hive`).
- Cross-source SQL patterns for BI workloads.
- Superset bootstrapping and Trino database provisioning.
- Reproducible local and real-environment verification scripts.

## Stack

- Trino
- Apache Superset
- PostgreSQL
- MongoDB
- Hive Metastore
- MinIO (local S3-compatible storage)
- Docker Compose

## Repository structure

```text
trino_showcase/
  docker-compose.yml
  scripts/
    verify-trino.ps1
    verify-trino.sh
  trino/
    catalog/
    etc/
    hive/
  superset/
    init-superset.sh
    superset_config.py
  seed/
    mongo/
    postgres/
  docs/
    architecture.md
    portfolio_notes.md
```

## Quick start (local)

```bash
docker compose up -d --build
```

Optional verification:

- PowerShell: `./scripts/verify-trino.ps1 -EnvFile .env.example`
- Bash: `./scripts/verify-trino.sh .env.example`

Local UI endpoints:

- Trino: `http://localhost:8088`
- Superset: `http://localhost:8089`

## Real environment usage

1. Copy `.env.real.example` to `.env.real`
2. Populate with your environment values
3. Run verification using `.env.real`

```bash
./scripts/verify-trino.sh .env.real
```

## Example federated query

```sql
SELECT 'mongo' AS source, count(*) AS rows FROM mongodb."mydb".events
UNION ALL
SELECT 'postgres' AS source, count(*) AS rows FROM postgresql.public.users
UNION ALL
SELECT 'hive' AS source, count(*) AS rows FROM hive.integration.some_table;
```

## Security and publishing notes

- Never commit `.env` or `.env.real` files.
- Use placeholders in templates only (`.env.example`, `.env.real.example`).
- See `docs/portfolio_notes.md` for all publication-safe adjustments.
