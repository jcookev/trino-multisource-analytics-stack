#!/usr/bin/env bash
set -euo pipefail

ENV_FILE="${1:-.env.real}"

if [[ ! -f "$ENV_FILE" ]]; then
  echo "Missing env file: $ENV_FILE" >&2
  exit 1
fi

set -a
# shellcheck disable=SC1090
source "$ENV_FILE"
set +a

set_if_empty() {
  local name="$1"
  local value="${2:-}"
  if [[ -z "${!name:-}" && -n "$value" ]]; then
    export "$name=$value"
  fi
}

quote_ident() {
  local raw="$1"
  printf '"%s"' "${raw//\"/\"\"}"
}

# Reuse TARGET_* values when TRINO_* values are not set.
set_if_empty TRINO_MONGO_URI "${TARGET_MONGO_URI:-}"
set_if_empty TRINO_MONGO_DATABASE "${TARGET_MONGO_DATABASE:-}"
set_if_empty TRINO_MONGO_COLLECTION "${TARGET_MONGO_COLLECTION:-}"
set_if_empty TRINO_POSTGRES_JDBC_URL "${TARGET_POSTGRES_JDBC_URL:-}"
set_if_empty TRINO_POSTGRES_USER "${TARGET_POSTGRES_USER:-}"
set_if_empty TRINO_POSTGRES_PASSWORD "${TARGET_POSTGRES_PASSWORD:-}"
set_if_empty TRINO_POSTGRES_TABLE "${TARGET_POSTGRES_TABLE:-}"
set_if_empty TRINO_S3_REGION "${TARGET_AWS_REGION:-}"
set_if_empty TRINO_S3_ACCESS_KEY "${TARGET_AWS_ACCESS_KEY_ID:-}"
set_if_empty TRINO_S3_SECRET_KEY "${TARGET_AWS_SECRET_ACCESS_KEY:-}"
set_if_empty TRINO_S3_SESSION_TOKEN "${TARGET_AWS_SESSION_TOKEN:-}"
set_if_empty TRINO_S3_ENDPOINT "${TARGET_S3_ENDPOINT:-}"
set_if_empty TRINO_S3_PATH_STYLE_ACCESS "${TARGET_S3_PATH_STYLE_ACCESS:-}"
set_if_empty TRINO_S3_REGION "${AWS_REGION:-}"
set_if_empty TRINO_S3_ACCESS_KEY "${AWS_ACCESS_KEY_ID:-}"
set_if_empty TRINO_S3_SECRET_KEY "${AWS_SECRET_ACCESS_KEY:-}"
set_if_empty TRINO_S3_SESSION_TOKEN "${AWS_SESSION_TOKEN:-}"
set_if_empty TRINO_POSTGRES_JDBC_URL "jdbc:postgresql://postgres:5432/${POSTGRES_DB:-appdb}"
set_if_empty TRINO_POSTGRES_USER "${POSTGRES_USER:-}"
set_if_empty TRINO_POSTGRES_PASSWORD "${POSTGRES_PASSWORD:-}"
set_if_empty TRINO_S3_ACCESS_KEY "${MINIO_ROOT_USER:-}"
set_if_empty TRINO_S3_SECRET_KEY "${MINIO_ROOT_PASSWORD:-}"

if [[ -z "${TRINO_MONGO_URI:-}" && -n "${MONGO_INITDB_ROOT_USERNAME:-}" && -n "${MONGO_INITDB_ROOT_PASSWORD:-}" ]]; then
  TRINO_MONGO_URI="mongodb://${MONGO_INITDB_ROOT_USERNAME}:${MONGO_INITDB_ROOT_PASSWORD}@mongo:27017/?authSource=admin"
  export TRINO_MONGO_URI
fi

# Local defaults
set_if_empty TRINO_MONGO_URI "mongodb://root:rootpass@mongo:27017/?authSource=admin"
set_if_empty TRINO_MONGO_DATABASE "mydb"
set_if_empty TRINO_MONGO_COLLECTION "events"
set_if_empty TRINO_POSTGRES_JDBC_URL "jdbc:postgresql://postgres:5432/appdb"
set_if_empty TRINO_POSTGRES_USER "pguser"
set_if_empty TRINO_POSTGRES_PASSWORD "pgpass"
set_if_empty TRINO_POSTGRES_SCHEMA "public"
set_if_empty TRINO_POSTGRES_TABLE "users"
set_if_empty TRINO_HIVE_SCHEMA "integration"
set_if_empty TRINO_S3_ACCESS_KEY "minioadmin"
set_if_empty TRINO_S3_SECRET_KEY "minioadmin"

if [[ -z "${TRINO_HIVE_SCHEMA_LOCATION:-}" && -n "${TARGET_S3_OUTPUT_PATH:-}" ]]; then
  TRINO_HIVE_SCHEMA_LOCATION="${TARGET_S3_OUTPUT_PATH/s3a:\/\//s3://}"
  TRINO_HIVE_SCHEMA_LOCATION="${TRINO_HIVE_SCHEMA_LOCATION%/}/trino_hive/"
  export TRINO_HIVE_SCHEMA_LOCATION
fi
set_if_empty TRINO_HIVE_SCHEMA_LOCATION "s3://demo-bucket/trino_hive/"

set_if_empty TRINO_S3_REGION "eu-west-1"
if [[ -z "${TRINO_S3_ENDPOINT:-}" ]]; then
  if [[ "${TRINO_S3_ACCESS_KEY:-}" == "minioadmin" && "${TRINO_S3_SECRET_KEY:-}" == "minioadmin" ]]; then
    TRINO_S3_ENDPOINT="http://minio:9000"
  else
    TRINO_S3_ENDPOINT="https://s3.${TRINO_S3_REGION}.amazonaws.com"
  fi
  export TRINO_S3_ENDPOINT
fi
set_if_empty TRINO_S3_PATH_STYLE_ACCESS "false"

if [[ "${TRINO_POSTGRES_TABLE:-}" == *.* ]]; then
  if [[ -z "${TRINO_POSTGRES_SCHEMA:-}" ]]; then
    TRINO_POSTGRES_SCHEMA="${TRINO_POSTGRES_TABLE%%.*}"
    export TRINO_POSTGRES_SCHEMA
  fi
  TRINO_POSTGRES_TABLE="${TRINO_POSTGRES_TABLE#*.}"
  export TRINO_POSTGRES_TABLE
fi
set_if_empty TRINO_POSTGRES_SCHEMA "public"

required=(
  TRINO_MONGO_URI
  TRINO_MONGO_DATABASE
  TRINO_MONGO_COLLECTION
  TRINO_POSTGRES_JDBC_URL
  TRINO_POSTGRES_USER
  TRINO_POSTGRES_PASSWORD
  TRINO_POSTGRES_SCHEMA
  TRINO_POSTGRES_TABLE
  TRINO_S3_REGION
  TRINO_S3_ENDPOINT
  TRINO_S3_PATH_STYLE_ACCESS
  TRINO_S3_ACCESS_KEY
  TRINO_S3_SECRET_KEY
  TRINO_HIVE_SCHEMA
  TRINO_HIVE_SCHEMA_LOCATION
)

missing=()
for var_name in "${required[@]}"; do
  if [[ -z "${!var_name:-}" ]]; then
    missing+=("$var_name")
  fi
done

if (( ${#missing[@]} > 0 )); then
  echo "Missing required variables in $ENV_FILE: ${missing[*]}" >&2
  exit 1
fi

docker compose --env-file "$ENV_FILE" up -d --build

ready=0
for _ in {1..60}; do
  if docker compose --env-file "$ENV_FILE" exec -T trino trino --execute "SELECT 1" >/dev/null 2>&1; then
    ready=1
    break
  fi
  sleep 2
done
if [[ "$ready" != "1" ]]; then
  echo "Trino was not ready in time" >&2
  exit 1
fi

hive_ready=0
for _ in {1..60}; do
  if docker compose --env-file "$ENV_FILE" exec -T trino trino --execute "SHOW SCHEMAS FROM hive" >/dev/null 2>&1; then
    hive_ready=1
    break
  fi
  sleep 2
done
if [[ "$hive_ready" != "1" ]]; then
  echo "Hive metastore was not ready in time" >&2
  exit 1
fi

mongo_db_sql=$(quote_ident "$TRINO_MONGO_DATABASE")
mongo_collection_sql=$(quote_ident "$TRINO_MONGO_COLLECTION")
pg_schema_sql=$(quote_ident "$TRINO_POSTGRES_SCHEMA")
pg_table_sql=$(quote_ident "$TRINO_POSTGRES_TABLE")
hive_schema_literal=${TRINO_HIVE_SCHEMA//\'/\'\'}

query=$(cat <<SQL
SHOW CATALOGS;
SELECT count(*) AS mongo_rows FROM (SELECT 1 FROM mongodb.${mongo_db_sql}.${mongo_collection_sql} LIMIT 1000);
SELECT count(*) AS postgres_rows FROM (SELECT 1 FROM postgresql.${pg_schema_sql}.${pg_table_sql} LIMIT 1000);
SELECT count(*) AS hive_rows
FROM hive.information_schema.tables
WHERE table_schema = '${hive_schema_literal}';
SELECT *
FROM (
  SELECT 'mongo' AS source, count(*) AS rows FROM (SELECT 1 FROM mongodb.${mongo_db_sql}.${mongo_collection_sql} LIMIT 1000)
  UNION ALL
  SELECT 'postgres' AS source, count(*) AS rows FROM (SELECT 1 FROM postgresql.${pg_schema_sql}.${pg_table_sql} LIMIT 1000)
  UNION ALL
  SELECT 'hive_objects' AS source, count(*) AS rows
  FROM hive.information_schema.tables
  WHERE table_schema = '${hive_schema_literal}'
)
ORDER BY source;
SQL
)

docker compose --env-file "$ENV_FILE" exec -T trino trino --execute "$query"
echo "Trino verification passed"
