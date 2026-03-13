import os


SECRET_KEY = os.getenv("SUPERSET_SECRET_KEY", "trino-superset-dev-secret-key-change-me")
SQLALCHEMY_DATABASE_URI = os.getenv(
    "SUPERSET_DATABASE_URI",
    "postgresql+psycopg2://superset:superset@superset-db:5432/superset",
)

WTF_CSRF_ENABLED = True
TALISMAN_ENABLED = False

FEATURE_FLAGS = {
    # Required for DeckGL custom tooltip and JS controls in Explore.
    "ENABLE_JAVASCRIPT_CONTROLS": True,
}
