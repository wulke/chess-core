#!/bin/bash
set -euo pipefail

# @spec REL-003
# @spec REL-004
# @spec REL-005
# @spec REL-006
# @spec REL-007
# @spec REL-008
# @spec REL-009
# @spec REL-010
# @spec REL-011

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCHEMA_PATH="$ROOT_DIR/schema/sqlite/schema.sql"
CHANGELOG_PATH="$ROOT_DIR/CHANGELOG.md"

usage() {
  echo "Usage: $(basename "$0") <major|minor|patch> [--dry-run] [--notes-file <path>]" >&2
}

BUMP_TYPE=""
DRY_RUN=0
NOTES_FILE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    major|minor|patch)
      BUMP_TYPE="$1"
      shift
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    --notes-file)
      [[ -z "${2:-}" ]] && { echo "Error: --notes-file requires a path." >&2; exit 1; }
      NOTES_FILE="$2"
      shift 2
      ;;
    *)
      usage
      exit 1
      ;;
  esac
done

if [[ -z "$BUMP_TYPE" ]]; then
  usage
  exit 1
fi

if [[ -n "$(git -C "$ROOT_DIR" status --porcelain)" ]]; then
  echo "Error: working tree has uncommitted changes. Commit or stash before releasing." >&2
  exit 1
fi

current_branch="$(git -C "$ROOT_DIR" rev-parse --abbrev-ref HEAD)"
if [[ "$current_branch" != "main" ]]; then
  echo "Error: releases must be cut from main (currently on $current_branch)." >&2
  exit 1
fi

current_version="$(grep -A2 "^CREATE TABLE schema_version" "$SCHEMA_PATH" >/dev/null 2>&1 && grep -oE "VALUES \(1, '[0-9]+\.[0-9]+\.[0-9]+'" "$SCHEMA_PATH" | grep -oE "[0-9]+\.[0-9]+\.[0-9]+" || true)"
if [[ -z "$current_version" ]]; then
  echo "Error: could not find a schema_version row in $SCHEMA_PATH." >&2
  exit 1
fi

IFS='.' read -r cur_major cur_minor cur_patch <<< "$current_version"

case "$BUMP_TYPE" in
  major)
    next_version="$((cur_major + 1)).0.0"
    ;;
  minor)
    next_version="${cur_major}.$((cur_minor + 1)).0"
    ;;
  patch)
    next_version="${cur_major}.${cur_minor}.$((cur_patch + 1))"
    ;;
esac

next_tag="v${next_version}"

if git -C "$ROOT_DIR" rev-parse "$next_tag" >/dev/null 2>&1; then
  echo "Error: tag $next_tag already exists locally." >&2
  exit 1
fi

if git -C "$ROOT_DIR" ls-remote --tags origin "$next_tag" | grep -q "$next_tag"; then
  echo "Error: tag $next_tag already exists on origin." >&2
  exit 1
fi

today="$(date +%Y-%m-%d)"

echo "Current version: $current_version"
echo "Next version:     $next_version ($BUMP_TYPE)"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "Dry run: no files changed, no commit, no tag, no push."
  exit 0
fi

sed -i.bak -E "s/VALUES \(1, '${current_version}', '[0-9]{4}-[0-9]{2}-[0-9]{2}'\)/VALUES (1, '${next_version}', '${today}')/" "$SCHEMA_PATH"
rm -f "${SCHEMA_PATH}.bak"

if [[ -n "$NOTES_FILE" ]]; then
  notes="$(cat "$NOTES_FILE")"
else
  notes="### Changed
- (fill in release notes)"
fi

notes_file_tmp="$(mktemp)"
printf '%s\n' "$notes" > "$notes_file_tmp"

tmp_changelog="$(mktemp)"
awk -v ver="$next_version" -v date="$today" -v notesfile="$notes_file_tmp" '
  !inserted && /^## \[/ {
    print "## [" ver "] - " date
    print ""
    while ((getline line < notesfile) > 0) print line
    print ""
    inserted = 1
  }
  { print }
' "$CHANGELOG_PATH" > "$tmp_changelog"
mv "$tmp_changelog" "$CHANGELOG_PATH"
rm -f "$notes_file_tmp"

git -C "$ROOT_DIR" add "$SCHEMA_PATH" "$CHANGELOG_PATH"
git -C "$ROOT_DIR" commit -m "Release ${next_tag}"
git -C "$ROOT_DIR" tag -a "$next_tag" -m "$next_tag"
git -C "$ROOT_DIR" push origin main
git -C "$ROOT_DIR" push origin "$next_tag"

release_notes_file="$(mktemp)"
printf '%s\n' "$notes" > "$release_notes_file"

if ! gh release create "$next_tag" --title "$next_tag" --notes-file "$release_notes_file" --repo "$(git -C "$ROOT_DIR" remote get-url origin | sed -E 's#.*github.com[:/]##; s/\.git$//')"; then
  echo "Warning: git commit/tag/push succeeded, but 'gh release create' failed." >&2
  echo "The release ${next_tag} exists in git; create the GitHub Release manually if needed." >&2
  rm -f "$release_notes_file"
  exit 1
fi

rm -f "$release_notes_file"
echo "Released ${next_tag}."
