# Changelog

All notable changes to `chess-core` are documented here. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/); versioning follows
[SemVer](https://semver.org/), with bump rules recorded in
[docs/high-level-design.md](docs/high-level-design.md#release--versioning-strategy).

## [1.0.0] - 2026-07-08

### Added
- Initial canonical corpus schema: `source_documents`, `games`, `move_records`,
  `position_occurrences`, `analysis_sessions`, `analysis_nodes`, `study_lines`,
  `book_chunks`, `book_anchors`, `annotations`, and `puzzles`, with their
  supporting triggers and constraints.
- PGN ingestion with per-game retry and deduplication.
- `book_anchor` trigger support for multiple target types.
- `schema_version` table and release tooling (`scripts/release.sh`) for
  tagging and publishing future releases.
