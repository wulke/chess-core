# Specs: Release & Versioning

| ID | Requirement | Status |
|---|---|---|
| REL-001 | WHEN `schema.sql` is applied to a fresh database THE SYSTEM SHALL create a single-row `schema_version` table populated with the current release's SemVer string and release date. | [x] |
| REL-002 | WHEN a release is cut THE SYSTEM SHALL require the `schema_version` row's `version` value to match the git tag applied to that release, with the tag using a `v` prefix and the row storing the bare SemVer string. | [x] |
| REL-003 | WHEN `scripts/release.sh` is invoked THE SYSTEM SHALL refuse to proceed if the working tree has uncommitted changes. | [x] |
| REL-004 | WHEN `scripts/release.sh` is invoked THE SYSTEM SHALL refuse to proceed if the current branch is not `main`. | [x] |
| REL-005 | WHEN `scripts/release.sh` computes the next version THE SYSTEM SHALL derive it from the current `schema_version` value in `schema/sqlite/schema.sql` and the requested bump type (`major`, `minor`, or `patch`), following standard SemVer increment rules. | [x] |
| REL-006 | WHEN `scripts/release.sh` computes a target tag THE SYSTEM SHALL abort if that tag already exists locally or on `origin`, rather than overwrite it. | [x] |
| REL-007 | WHEN `scripts/release.sh` is invoked without `--dry-run` THE SYSTEM SHALL update the `schema_version` row in `schema/sqlite/schema.sql`, prepend a dated section to `CHANGELOG.md`, commit both files, create an annotated git tag, and push the commit and tag to `origin`. | [x] |
| REL-008 | WHEN `scripts/release.sh` is invoked with `--dry-run` THE SYSTEM SHALL print the computed next version and pending changes without committing, tagging, or pushing. | [x] |
| REL-009 | WHEN the git-level release steps (commit, tag, push) succeed but GitHub Release creation via `gh` fails THE SYSTEM SHALL report the `gh` failure explicitly rather than exit silently or roll back the already-completed git steps. | [x] |
| REL-010 | WHEN `scripts/release.sh` cannot find or parse the `schema_version` row in `schema/sqlite/schema.sql` THE SYSTEM SHALL abort with an explicit error rather than compute a version from a guess or default. | [x] |
| REL-011 | WHEN `scripts/release.sh` is invoked with a bump type other than `major`, `minor`, or `patch` THE SYSTEM SHALL print usage and exit non-zero without making changes. | [x] |

*Status: `[ ]` Active, `[x]` Implemented, `[D]` Deferred.*
