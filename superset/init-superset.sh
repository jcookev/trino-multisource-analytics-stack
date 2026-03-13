#!/bin/sh
set -eu

superset db upgrade

superset fab create-admin \
  --username "${SUPERSET_ADMIN_USERNAME:-admin}" \
  --firstname "${SUPERSET_ADMIN_FIRSTNAME:-Superset}" \
  --lastname "${SUPERSET_ADMIN_LASTNAME:-Admin}" \
  --email "${SUPERSET_ADMIN_EMAIL:-admin@superset.local}" \
  --password "${SUPERSET_ADMIN_PASSWORD:-admin}" || true

superset init

python - <<'PY'
import json
import os

from superset.app import create_app

base_uri = os.getenv("SUPERSET_TRINO_BASE_URI", "trino://superset@trino:8080").rstrip("/")
database_name = os.getenv("SUPERSET_TRINO_DATABASE_NAME", "trino")
sqlalchemy_uri = os.getenv("SUPERSET_TRINO_URI", base_uri)

database_configs = [
    (database_name, sqlalchemy_uri, True),
    (
        os.getenv("SUPERSET_TRINO_HIVE_DATABASE_NAME", "trino_hive"),
        os.getenv("SUPERSET_TRINO_HIVE_URI", f"{base_uri}/hive"),
        False,
    ),
    (
        os.getenv("SUPERSET_TRINO_MONGODB_DATABASE_NAME", "trino_mongodb"),
        os.getenv("SUPERSET_TRINO_MONGODB_URI", f"{base_uri}/mongodb"),
        False,
    ),
    (
        os.getenv("SUPERSET_TRINO_MONGODB_DEV_DATABASE_NAME", "trino_mongodb_dev"),
        os.getenv("SUPERSET_TRINO_MONGODB_DEV_URI", f"{base_uri}/mongodb_dev"),
        False,
    ),
    (
        os.getenv("SUPERSET_TRINO_POSTGRESQL_DATABASE_NAME", "trino_postgresql"),
        os.getenv("SUPERSET_TRINO_POSTGRESQL_URI", f"{base_uri}/postgresql"),
        False,
    ),
    (
        os.getenv("SUPERSET_TRINO_INTEGRATION_DATABASE_NAME", "trino_integration"),
        os.getenv("SUPERSET_TRINO_INTEGRATION_URI", f"{base_uri}/hive/integration"),
        False,
    ),
]

app = create_app()
with app.app_context():
    from superset.extensions import db
    from superset.models.core import Database

    seen_names = set()
    configured = []

    for name, uri, allow_multi_catalog in database_configs:
        if not name or not uri or name in seen_names:
            continue
        seen_names.add(name)

        database = (
            db.session.query(Database)
            .filter(Database.database_name == name)
            .one_or_none()
        )

        if database is None:
            database = Database(
                database_name=name,
                sqlalchemy_uri=uri,
                expose_in_sqllab=True,
                allow_ctas=True,
                allow_cvas=True,
                allow_dml=False,
            )
            db.session.add(database)
        else:
            database.sqlalchemy_uri = uri
            database.expose_in_sqllab = True
            database.allow_ctas = True
            database.allow_cvas = True
            database.allow_dml = False

        try:
            extra = json.loads(database.extra) if database.extra else {}
        except json.JSONDecodeError:
            extra = {}

        if allow_multi_catalog:
            # Keep one generic connection suitable for cross-catalog SQL Lab queries.
            extra["allow_multi_catalog"] = True
        else:
            extra.pop("allow_multi_catalog", None)

        database.extra = json.dumps(extra) if extra else None
        configured.append((name, uri, allow_multi_catalog))

    db.session.commit()
    for name, uri, allow_multi_catalog in configured:
        mode = "multi-catalog" if allow_multi_catalog else "single-catalog"
        print(f"Configured Superset database '{name}' ({mode}) -> {uri}")
PY

python - <<'PY'
import os
from datetime import date, datetime
from decimal import Decimal

from bson import Binary, Decimal128, ObjectId
from pymongo import MongoClient


SYSTEM_DATABASES = {"admin", "local", "config"}
TYPE_MAP = {
    "bool": "boolean",
    "int": "bigint",
    "long": "bigint",
    "double": "double",
    "decimal": "double",
    "date": "timestamp(3)",
    "timestamp": "timestamp(3)",
    "string": "varchar",
    "symbol": "varchar",
    "objectId": "varchar",
    "binData": "varchar",
    "array": "varchar",
    "object": "varchar",
    "null": "varchar",
}


def env(name, default=""):
    value = os.getenv(name, default)
    return value.strip() if isinstance(value, str) else value


def parse_csv(value):
    if not value:
        return set()
    return {part.strip() for part in value.split(",") if part.strip()}


def parse_targets(value):
    targets = {}
    if not value:
        return targets
    for raw in value.split(","):
        item = raw.strip()
        if not item or "." not in item:
            continue
        db_name, collection_name = item.split(".", 1)
        db_name = db_name.strip()
        collection_name = collection_name.strip()
        if not db_name or not collection_name:
            continue
        targets.setdefault(db_name.lower(), set()).add(collection_name.lower())
    return targets


def mongo_type_to_trino(mongo_type):
    return TYPE_MAP.get(mongo_type, "varchar")


def merge_trino_types(types):
    normalized = {type_name for type_name in types if type_name}
    if not normalized:
        return "varchar"
    if normalized <= {"bigint", "double"}:
        return "double" if "double" in normalized else "bigint"
    if len(normalized) == 1:
        return next(iter(normalized))
    return "varchar"


def python_value_to_mongo_type(value):
    if value is None:
        return "null"
    if isinstance(value, bool):
        return "bool"
    if isinstance(value, int):
        return "long"
    if isinstance(value, float):
        return "double"
    if isinstance(value, (Decimal, Decimal128)):
        return "decimal"
    if isinstance(value, (datetime, date)):
        return "date"
    if isinstance(value, str):
        return "string"
    if isinstance(value, (bytes, bytearray, Binary)):
        return "binData"
    if isinstance(value, ObjectId):
        return "objectId"
    if isinstance(value, list):
        return "array"
    if isinstance(value, dict):
        return "object"
    return "string"


def infer_collection_fields(collection, sample_size, full_scan):
    doc_count = collection.estimated_document_count()
    if doc_count <= 0:
        return []

    sample_n = min(sample_size, doc_count)
    type_sets = {}
    cursor = collection.find({})
    if not full_scan:
        cursor = cursor.limit(sample_n)
    for document in cursor:
        if not isinstance(document, dict):
            continue
        for field_name, field_value in document.items():
            if not isinstance(field_name, str):
                continue
            type_sets.setdefault(field_name, set()).add(python_value_to_mongo_type(field_value))

    inferred = []
    for field_name, mongo_types in type_sets.items():
        if field_name == "_id":
            continue
        trino_types = {mongo_type_to_trino(type_name) for type_name in mongo_types}
        inferred.append(
            {
                "name": field_name,
                "type": merge_trino_types(trino_types),
                "hidden": False,
            }
        )

    inferred.sort(key=lambda item: item["name"].lower())
    return inferred


def sync_schema_for_catalog(label, uri, db_filter, collection_filter, sample_size, full_scan):
    if not uri:
        print(f"Skipping schema sync for {label}: URI is empty")
        return

    include_databases = parse_csv(db_filter)
    include_targets = parse_targets(collection_filter)
    print(
        f"Mongo schema sync for {label}: sample_size={sample_size}, "
        f"databases={'ALL' if not include_databases else ','.join(sorted(include_databases))}, "
        f"full_scan={'true' if full_scan else 'false'}"
    )

    updated_tables = 0
    skipped_tables = 0
    failed_tables = 0
    processed_databases = 0

    try:
        client = MongoClient(uri, serverSelectionTimeoutMS=15000)
        client.admin.command("ping")
    except Exception as exc:
        print(f"Skipping schema sync for {label}: connection failed: {exc}")
        return

    try:
        db_names = sorted(client.list_database_names())
    except Exception as exc:
        print(f"Skipping schema sync for {label}: could not list databases: {exc}")
        return

    for db_name in db_names:
        if db_name in SYSTEM_DATABASES:
            continue
        db_name_lower = db_name.lower()
        if include_databases and db_name not in include_databases:
            continue
        if include_targets and db_name_lower not in include_targets:
            continue

        processed_databases += 1
        database = client[db_name]

        try:
            collection_names = sorted(database.list_collection_names())
        except Exception as exc:
            print(f"  {label}.{db_name}: unable to list collections: {exc}")
            continue

        schema_collection = database.get_collection("_trino_schema")

        for collection_name in collection_names:
            if collection_name == "_trino_schema" or collection_name.startswith("system."):
                continue
            if include_targets:
                allowed_collections = include_targets.get(db_name_lower, set())
                if collection_name.lower() not in allowed_collections:
                    continue

            collection = database.get_collection(collection_name)
            try:
                inferred_fields = infer_collection_fields(collection, sample_size, full_scan)
            except Exception as exc:
                failed_tables += 1
                print(f"  {label}.{db_name}.{collection_name}: schema inference failed: {exc}")
                continue

            if not inferred_fields:
                skipped_tables += 1
                continue

            fields = [{"name": "_id", "type": "varchar", "hidden": False}] + inferred_fields
            try:
                schema_collection.update_one(
                    {"table": collection_name},
                    {"$set": {"table": collection_name, "fields": fields}},
                    upsert=True,
                )
                updated_tables += 1
            except Exception as exc:
                failed_tables += 1
                print(f"  {label}.{db_name}.{collection_name}: _trino_schema update failed: {exc}")

    print(
        f"Mongo schema sync for {label} complete: "
        f"databases={processed_databases}, updated={updated_tables}, "
        f"skipped_empty={skipped_tables}, failed={failed_tables}"
    )


enabled = env("TRINO_MONGO_SCHEMA_SYNC_ENABLED", "true").lower() in ("1", "true", "yes", "on")
if not enabled:
    print("Skipping Mongo schema sync: TRINO_MONGO_SCHEMA_SYNC_ENABLED is false")
    raise SystemExit(0)

sample_size_raw = env("TRINO_MONGO_SCHEMA_SYNC_SAMPLE_SIZE", "500")
try:
    sample_size = max(1, int(sample_size_raw))
except ValueError:
    sample_size = 500

full_scan_main = env("TRINO_MONGO_SCHEMA_SYNC_FULL_SCAN", "false").lower() in ("1", "true", "yes", "on")
full_scan_dev = env("TRINO_MONGO_DEV_SCHEMA_SYNC_FULL_SCAN", "false").lower() in ("1", "true", "yes", "on")

sync_schema_for_catalog(
    "mongodb",
    env("TRINO_MONGO_URI"),
    env("TRINO_MONGO_SCHEMA_SYNC_DATABASES"),
    env("TRINO_MONGO_SCHEMA_SYNC_COLLECTIONS"),
    sample_size,
    full_scan_main,
)
sync_schema_for_catalog(
    "mongodb_dev",
    env("TRINO_MONGO_DEV_URI"),
    env("TRINO_MONGO_DEV_SCHEMA_SYNC_DATABASES"),
    env("TRINO_MONGO_DEV_SCHEMA_SYNC_COLLECTIONS"),
    sample_size,
    full_scan_dev,
)
PY

python - <<'PY'
import hashlib
import os
import re
import time

import boto3
from botocore.config import Config
import trino


def env(*names, default=""):
    for name in names:
        value = os.getenv(name)
        if value is not None and value.strip():
            return value.strip()
    return default


def normalize_s3_uri(uri):
    if not uri:
        return ""
    normalized = uri.strip()
    if normalized.startswith("s3a://"):
        normalized = "s3://" + normalized[6:]
    if not normalized.startswith("s3://"):
        return ""
    if not normalized.endswith("/"):
        normalized += "/"
    return normalized


def parse_s3_uri(uri):
    if not uri.startswith("s3://"):
        raise ValueError(f"Invalid S3 URI: {uri}")
    without_scheme = uri[5:]
    bucket, _, prefix = without_scheme.partition("/")
    if prefix and not prefix.endswith("/"):
        prefix += "/"
    return bucket, prefix


def quote_identifier(name):
    return '"' + name.replace('"', '""') + '"'


def escape_literal(value):
    return value.replace("'", "''")


def slugify_prefix(prefix):
    if not prefix:
        return "root"
    slug = re.sub(r"[^0-9A-Za-z_]+", "_", prefix.lower()).strip("_")
    if not slug:
        slug = "prefix"
    if slug[0].isdigit():
        slug = "p_" + slug
    return slug[:40]


def aliased_view_name(source, schema_name, table_name):
    source_slug = slugify_prefix(source)
    schema_slug = slugify_prefix(schema_name)
    table_slug = slugify_prefix(table_name)
    digest = hashlib.md5(f"{source}:{schema_name}:{table_name}".encode("utf-8")).hexdigest()[:8]
    base = f"{source_slug}__{schema_slug}__{table_slug}"
    return f"{base[:52]}_{digest}"


def relation_type(cursor, schema_name, object_name):
    schema_literal = escape_literal(schema_name)
    object_literal = escape_literal(object_name)
    cursor.execute(
        f"""SELECT table_type
FROM hive.information_schema.tables
WHERE table_schema = '{schema_literal}'
  AND table_name = '{object_literal}'
LIMIT 1"""
    )
    row = cursor.fetchone()
    return row[0] if row else None


public_location = normalize_s3_uri(
    env(
        "TRINO_S3_PUBLIC_LOCATION",
        "TARGET_S3_OUTPUT_PATH",
    )
)

if not public_location:
    print("Skipping S3 public bootstrap: set TRINO_S3_PUBLIC_LOCATION or TARGET_S3_OUTPUT_PATH")
    raise SystemExit(0)

schema = env("TRINO_HIVE_SCHEMA", default="integration")
schema_location = normalize_s3_uri(env("TRINO_HIVE_SCHEMA_LOCATION"))
if not schema_location:
    schema_location = normalize_s3_uri(public_location.rstrip("/") + "/trino_hive/")
allow_table_create = env("TRINO_ALLOW_TABLE_CREATE", default="false").lower() in ("1", "true", "yes", "on")

aws_region = env("TRINO_S3_REGION", "TARGET_AWS_REGION", "AWS_REGION", "AWS_DEFAULT_REGION", default="eu-west-1")
aws_access_key = env("AWS_ACCESS_KEY_ID", "TRINO_S3_ACCESS_KEY", "TARGET_AWS_ACCESS_KEY_ID")
aws_secret_key = env("AWS_SECRET_ACCESS_KEY", "TRINO_S3_SECRET_KEY", "TARGET_AWS_SECRET_ACCESS_KEY")
aws_session_token = env("AWS_SESSION_TOKEN", "TRINO_S3_SESSION_TOKEN", "TARGET_AWS_SESSION_TOKEN")
s3_endpoint = env("TRINO_S3_ENDPOINT", "TARGET_S3_ENDPOINT")
path_style_raw = env("TRINO_S3_PATH_STYLE_ACCESS", "TARGET_S3_PATH_STYLE_ACCESS", default="false").lower()
path_style = path_style_raw in ("1", "true", "yes", "on")

client_kwargs = {
    "region_name": aws_region,
    "config": Config(s3={"addressing_style": "path" if path_style else "auto"}),
}
if aws_access_key and aws_secret_key:
    client_kwargs["aws_access_key_id"] = aws_access_key
    client_kwargs["aws_secret_access_key"] = aws_secret_key
if aws_session_token:
    client_kwargs["aws_session_token"] = aws_session_token
if s3_endpoint:
    client_kwargs["endpoint_url"] = s3_endpoint

s3 = boto3.client("s3", **client_kwargs)
bucket, key_prefix = parse_s3_uri(public_location)

prefix_json_counts = {"": 0}
paginator = s3.get_paginator("list_objects_v2")
for page in paginator.paginate(Bucket=bucket, Prefix=key_prefix):
    for obj in page.get("Contents", []):
        key = obj.get("Key", "")
        if not key or key.endswith("/"):
            continue
        if not key.lower().endswith(".json"):
            continue
        relative = key[len(key_prefix):] if key.startswith(key_prefix) else key
        if "/" in relative:
            top_prefix = relative.split("/", 1)[0]
        else:
            top_prefix = ""
        prefix_json_counts[top_prefix] = prefix_json_counts.get(top_prefix, 0) + 1

total_json_files = sum(prefix_json_counts.values())
if total_json_files == 0:
    print(f"No JSON objects found under {public_location}; skipping S3 dataset bootstrap")
    raise SystemExit(0)

trino_host = env("TRINO_HOST", default="trino")
trino_port = int(env("TRINO_PORT", default="8080"))
trino_user = env("TRINO_BOOTSTRAP_USER", default="superset-bootstrap")

connection = None
for _ in range(90):
    try:
        connection = trino.dbapi.connect(
            host=trino_host,
            port=trino_port,
            user=trino_user,
            catalog="hive",
            schema=schema,
        )
        cursor = connection.cursor()
        cursor.execute("SELECT 1")
        cursor.fetchone()
        break
    except Exception:
        connection = None
        time.sleep(2)

if connection is None:
    raise RuntimeError("Trino is not ready for S3 bootstrap")

cursor = connection.cursor()
schema_sql = quote_identifier(schema)
schema_location_sql = escape_literal(schema_location.rstrip("/"))
cursor.execute(
    f"CREATE SCHEMA IF NOT EXISTS hive.{schema_sql} WITH (location = '{schema_location_sql}')"
)

registered_tables = []
for prefix, count in sorted(prefix_json_counts.items(), key=lambda item: item[0]):
    if count <= 0:
        continue

    if prefix:
        slug = slugify_prefix(prefix)
        suffix = hashlib.md5(prefix.encode("utf-8")).hexdigest()[:8]
        table_name = f"s3_public_{slug}_{suffix}_json_raw"
        location = public_location + prefix + "/"
    else:
        table_name = "s3_public_root_json_raw"
        location = public_location

    table_sql = quote_identifier(table_name)
    location_sql = escape_literal(location)
    existing_type = relation_type(cursor, schema, table_name)
    if existing_type == "BASE TABLE":
        registered_tables.append((prefix or "root", table_name, count))
        continue

    if not allow_table_create:
        print(
            f"Skipping creation of hive.{schema}.{table_name}: "
            "table does not exist and TRINO_ALLOW_TABLE_CREATE=false"
        )
        continue

    cursor.execute(
        f"""CREATE TABLE hive.{schema_sql}.{table_sql} (
  json_text varchar
)
WITH (
  format = 'TEXTFILE',
  external_location = '{location_sql}'
)"""
    )

    registered_tables.append((prefix or "root", table_name, count))

if registered_tables:
    docs_table_name = "s3_public_json_documents"
    docs_table_sql = quote_identifier(docs_table_name)
    union_parts = []
    for source_prefix, table_name, _ in registered_tables:
        table_sql = quote_identifier(table_name)
        source_literal = escape_literal(source_prefix)
        union_parts.append(
            f"""SELECT
  '{source_literal}' AS source_prefix,
  "$path" AS s3_path,
  json_extract_scalar(try(json_parse(json_text)), '$.id') AS envelope_id,
  json_extract_scalar(try(json_parse(json_text)), '$.type') AS envelope_type
FROM hive.{schema_sql}.{table_sql}
WHERE try(json_parse(json_text)) IS NOT NULL"""
        )

    docs_relation = relation_type(cursor, schema, docs_table_name)
    if docs_relation == "BASE TABLE":
        print(
            f"Skipping view refresh for hive.{schema}.{docs_table_name}: "
            "a table with the same name already exists"
        )
    else:
        cursor.execute(
            f"CREATE OR REPLACE VIEW hive.{schema_sql}.{docs_table_sql} AS\n" + "\nUNION ALL\n".join(union_parts)
        )
        print(f"Bootstrap S3 dataset view: hive.{schema}.{docs_table_name}")

    for source_prefix, table_name, count in registered_tables:
        print(f"  {source_prefix}: hive.{schema}.{table_name} ({count} JSON objects)")
    print(f"  total JSON objects discovered: {total_json_files}")

    jwt_table_name = "s3_public_jwt_documents"
    jwt_table_sql = quote_identifier(jwt_table_name)
    jwt_select_sql = f"""WITH jwt_tokens AS (
  SELECT
    source_prefix,
    s3_path,
    envelope_id,
    envelope_type,
    replace(envelope_id, 'data:application/vc+jwt,', '') AS jwt_token
  FROM hive.{schema_sql}.{docs_table_sql}
  WHERE strpos(envelope_id, 'data:application/vc+jwt,') = 1
),
jwt_parsed AS (
  SELECT
    source_prefix,
    s3_path,
    envelope_type,
    try(
      json_parse(
        from_utf8(
          from_base64(
            replace(replace((split(jwt_token, '.'))[2], '-', '+'), '_', '/')
            || substr(
              '===',
              1,
              (4 - length(replace(replace((split(jwt_token, '.'))[2], '-', '+'), '_', '/')) % 4) % 4
            )
          )
        )
      )
    ) AS jwt_payload
  FROM jwt_tokens
)
SELECT
  source_prefix,
  s3_path,
  envelope_type,
  json_extract_scalar(jwt_payload, '$.id') AS credential_id,
  json_format(json_extract(jwt_payload, '$.type')) AS credential_type,
  json_extract_scalar(jwt_payload, '$.issuer.name') AS issuer_name,
  json_extract_scalar(jwt_payload, '$.iss') AS issuer_did,
  json_extract_scalar(jwt_payload, '$.sub') AS subject_did,
  json_extract_scalar(jwt_payload, '$.validFrom') AS credential_valid_from,
  json_extract_scalar(jwt_payload, '$.credentialSubject.product.name') AS product_name,
  json_extract_scalar(jwt_payload, '$.credentialSubject.product.batchNumber') AS product_batch_number,
  try_cast(json_extract_scalar(jwt_payload, '$.iat') AS bigint) AS issued_at_epoch,
  CAST(from_unixtime(try_cast(json_extract_scalar(jwt_payload, '$.iat') AS bigint)) AS timestamp(3)) AS issued_at,
  try_cast(json_extract_scalar(jwt_payload, '$.exp') AS bigint) AS expires_at_epoch,
  CAST(from_unixtime(try_cast(json_extract_scalar(jwt_payload, '$.exp') AS bigint)) AS timestamp(3)) AS expires_at
FROM jwt_parsed
WHERE jwt_payload IS NOT NULL"""
    jwt_materialize = env("TRINO_S3_JWT_MATERIALIZE", default="false").lower() in ("1", "true", "yes", "on")
    jwt_relation = relation_type(cursor, schema, jwt_table_name)
    if jwt_materialize:
        if not allow_table_create:
            print(
                f"Skipping materialized JWT table hive.{schema}.{jwt_table_name}: "
                "TRINO_ALLOW_TABLE_CREATE=false"
            )
        elif jwt_relation is not None:
            print(
                f"Skipping materialized JWT table hive.{schema}.{jwt_table_name}: "
                "relation already exists"
            )
        else:
            cursor.execute(f"CREATE TABLE hive.{schema_sql}.{jwt_table_sql} AS\n{jwt_select_sql}")
            print(f"Bootstrap S3 decoded JWT table: hive.{schema}.{jwt_table_name}")
    else:
        if jwt_relation == "BASE TABLE":
            print(
                f"Skipping JWT view refresh for hive.{schema}.{jwt_table_name}: "
                "a table with the same name already exists"
            )
        else:
            cursor.execute(f"CREATE OR REPLACE VIEW hive.{schema_sql}.{jwt_table_sql} AS\n{jwt_select_sql}")
            print(f"Bootstrap S3 decoded JWT view: hive.{schema}.{jwt_table_name}")
else:
    print(
        "No S3 JSON base tables are available; skipped S3 view bootstrap. "
        "Set TRINO_ALLOW_TABLE_CREATE=true once to bootstrap missing raw tables."
    )

# Create Superset-friendly integration views with safe names so users can query
# MongoDB/PostgreSQL tables without dealing with quoted identifiers.
mongo_view_count = 0
postgres_view_count = 0

try:
    cursor.execute(
        """SELECT table_schema, table_name
FROM mongodb.information_schema.tables
WHERE table_schema <> 'information_schema'
ORDER BY table_schema, table_name"""
    )
    mongo_rows = cursor.fetchall()
except Exception as exc:
    print(f"Skipping MongoDB integration aliases: {exc}")
    mongo_rows = []

for schema_name, table_name in mongo_rows:
    view_name = aliased_view_name("mongo", schema_name, table_name)
    source_schema_sql = quote_identifier(schema_name)
    source_table_sql = quote_identifier(table_name)
    view_sql = quote_identifier(view_name)
    try:
        cursor.execute(
            f"""CREATE OR REPLACE VIEW hive.{schema_sql}.{view_sql} AS
SELECT * FROM mongodb.{source_schema_sql}.{source_table_sql}"""
        )
        mongo_view_count += 1
    except Exception as exc:
        print(f"Skipping MongoDB alias {schema_name}.{table_name}: {exc}")

try:
    cursor.execute(
        """SELECT table_schema, table_name
FROM postgresql.information_schema.tables
WHERE table_schema NOT IN ('information_schema', 'pg_catalog')
ORDER BY table_schema, table_name"""
    )
    postgres_rows = cursor.fetchall()
except Exception as exc:
    print(f"Skipping PostgreSQL integration aliases: {exc}")
    postgres_rows = []

for schema_name, table_name in postgres_rows:
    view_name = aliased_view_name("pg", schema_name, table_name)
    source_schema_sql = quote_identifier(schema_name)
    source_table_sql = quote_identifier(table_name)
    view_sql = quote_identifier(view_name)
    try:
        cursor.execute(
            f"""CREATE OR REPLACE VIEW hive.{schema_sql}.{view_sql} AS
SELECT * FROM postgresql.{source_schema_sql}.{source_table_sql}"""
        )
        postgres_view_count += 1
    except Exception as exc:
        print(f"Skipping PostgreSQL alias {schema_name}.{table_name}: {exc}")

print(
    "Bootstrap integration aliases: "
    f"{mongo_view_count} mongodb views, {postgres_view_count} postgresql views in hive.{schema}"
)
PY
