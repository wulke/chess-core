# LLD: Release & Versioning

## Interface / Data Model

### `schema_version` table (in `schema/sqlite/schema.sql`)
```sql
CREATE TABLE schema_version (
  id INTEGER PRIMARY KEY CHECK (id = 1),
  version TEXT NOT NULL CHECK (trim(version) <> ''),
  released_at TEXT NOT NULL
);

INSERT INTO schema_version (id, version, released_at)
VALUES (1, '1.0.0', '2026-07-07');
```
- Single-row table (`id` pinned to `1`) — there is exactly one current version per database built from `schema.sql`.
- `version` is a bare SemVer string (no leading `v`), matching the git tag with the `v` prefix stripped.
- `released_at` is the release date (`YYYY-MM-DD`), not a row-insert timestamp, so it stays correct if the schema is loaded into a database long after the release date.
- Every release updates this row's `version` and `released_at` in place (via `UPDATE`, expressed in `schema.sql` as the literal values in the single `INSERT`, since `schema.sql` is applied fresh to a new database rather than migrated).

### `CHANGELOG.md` (repo root)
```markdown
# Changelog

## [1.1.0] - 2026-08-01

### Added
- `book_anchor` trigger support for additional target types.

### Fixed
- PGN retry per-game dedup edge case.

## [1.0.0] - 2026-07-07

### Added
- Initial canonical corpus schema (source_documents, games, move_records, ...).
```
- Newest release first, each section titled `## [version] - YYYY-MM-DD`.
- Subsections limited to `Added`, `Changed`, `Fixed`, `Removed` — omit empty subsections.
- Entries are one-line, human-readable summaries, not spec IDs; specs remain the traceability source under `docs/specs/`.

### `scripts/release.sh`
```
Usage: scripts/release.sh <major|minor|patch> [--dry-run]
```
- Reads the current version from `schema_version` in `schema/sqlite/schema.sql` (single source of truth for "what version are we currently at").
- Computes the next version per the requested bump type.
- Refuses to run with a dirty working tree (uncommitted changes) or if the target tag already exists.
- Refuses to run if `git rev-parse --abbrev-ref HEAD` is not `main`.

## Logic Flow

1. Preconditions
   1. `git status --porcelain` must be empty -> abort with message if not.
   2. Current branch must be `main` -> abort with message if not.
   3. Extract current version from `schema_version` row in `schema/sqlite/schema.sql` via a small `sqlite3`-free regex/grep (schema.sql is static text, no need to spin up sqlite for this).
2. Compute next version from bump type (`major`/`minor`/`patch`) using standard SemVer increment rules (bumping `major` resets `minor`/`patch` to 0; bumping `minor` resets `patch` to 0).
3. Verify the target tag `v<next-version>` does not already exist locally or on `origin`.
4. Update `schema_version` row in `schema/sqlite/schema.sql` (`version` and `released_at` values) in place.
5. Prepend a new `## [<next-version>] - <today>` section to `CHANGELOG.md`, above the previous top section, seeded with a placeholder the release author fills in before confirming (script opens `$EDITOR` on the changelog, or accepts `--notes-file` for non-interactive use).
6. If `--dry-run`: print the diff and computed version, exit without committing/tagging/pushing.
7. Otherwise:
   1. `git add schema/sqlite/schema.sql CHANGELOG.md`
   2. `git commit -m "Release v<next-version>"`
   3. `git tag -a v<next-version> -m "v<next-version>"`
   4. `git push origin main`
   5. `git push origin v<next-version>`
   6. `gh release create v<next-version> --title v<next-version> --notes-file <(changelog section for this version)`

## Edge Case Probe
- Working tree has uncommitted changes -> abort before touching anything; message tells user to commit or stash first.
- Not on `main` -> abort; releases only cut from `main`.
- Target tag already exists (local or remote) -> abort; never overwrite an existing tag.
- `gh` not authenticated / `GH_TOKEN` missing or invalid -> commit, local tag, and push still succeed; only the GitHub Release creation step fails. Script reports this explicitly rather than silently swallowing it, since the git-level release is still valid without a GitHub Release.
- `schema_version` row missing or malformed in `schema.sql` (e.g. hand-edited incorrectly) -> abort with a clear error rather than guessing a version; this is a data-integrity precondition for the whole mechanism.
- Bump type omitted or invalid (`major`/`minor`/`patch` are the only accepted values) -> print usage and exit non-zero.
- `--dry-run` requested -> no git state changes, no push, no GitHub Release; safe to run repeatedly to preview the next version.
- Release cut with no schema.sql changes since last tag (docs/spec-only release) -> still valid as a PATCH release; `schema_version` version/date still update since they describe "what does main look like right now," not "did the table shapes change."
