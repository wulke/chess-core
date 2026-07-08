#!/bin/zsh
set -euo pipefail

# @spec REL-001
# @spec REL-002

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCHEMA_PATH="$ROOT_DIR/schema/sqlite/schema.sql"
DB_PATH="$(mktemp /tmp/chess-core-schema-version.XXXXXX.sqlite)"
trap 'rm -f "$DB_PATH"' EXIT

sqlite3 "$DB_PATH" < "$SCHEMA_PATH"

row_count="$(sqlite3 "$DB_PATH" "SELECT count(*) FROM schema_version;")"
[[ "$row_count" == "1" ]]

version_row="$(sqlite3 -tabs "$DB_PATH" "SELECT id, version, released_at FROM schema_version;")"
[[ "$version_row" =~ ^1$'\t'[0-9]+\.[0-9]+\.[0-9]+$'\t'[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]

changelog_top_version="$(grep -m1 -oE '## \[[0-9]+\.[0-9]+\.[0-9]+\]' "$ROOT_DIR/CHANGELOG.md" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+')"
schema_version_value="$(sqlite3 "$DB_PATH" "SELECT version FROM schema_version;")"
[[ "$changelog_top_version" == "$schema_version_value" ]]

if sqlite3 "$DB_PATH" "INSERT INTO schema_version (id, version, released_at) VALUES (2, '1.0.1', '2026-07-09');" 2>/dev/null; then
  echo "expected second schema_version row to be rejected" >&2
  exit 1
fi

echo "ok"
