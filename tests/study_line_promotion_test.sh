#!/bin/zsh
set -euo pipefail

# @spec CRP-031
# @spec CRP-032
# @spec CRP-033
# @spec CRP-037
# @spec CRP-038
# @spec CRP-050
# @spec ING-026

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCHEMA_PATH="$ROOT_DIR/schema/sqlite/schema.sql"
DB_PATH="$(mktemp /tmp/chess-core-study-line-promotion.XXXXXX.sqlite)"
trap 'rm -f "$DB_PATH"' EXIT

sqlite3 "$DB_PATH" < "$SCHEMA_PATH"

# Seed a game-root PositionOccurrence and an AnalysisSession tree so a durable
# variation can be promoted into a reusable StudyLine with session provenance.
sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
INSERT INTO source_documents (
  source_type,
  title,
  path,
  content_hash,
  import_status,
  imported_at
) VALUES (
  'pgn',
  'promotion-source.pgn',
  '/tmp/promotion-source.pgn',
  'sha256:promotion-source-pgn-001',
  'complete',
  '2026-07-07 09:00:00'
);

INSERT INTO games (
  source_document_id,
  external_game_key,
  white_player,
  black_player,
  event,
  site,
  result,
  pgn_text
) VALUES (
  1,
  'promotion-source-game-001',
  'White',
  'Black',
  'Promotion Source Game',
  'Local',
  '1-0',
  '[Event "Promotion Source Game"] 1. e4 e5 2. Nf3 Nc6 1-0'
);

INSERT INTO position_occurrences (
  id,
  fen,
  side_to_move,
  position_hash,
  source_kind,
  source_ref_id,
  game_id,
  move_number,
  ply_index,
  is_mainline
) VALUES (
  10,
  'r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3',
  'w',
  'promotion-source-game-root-hash',
  'game',
  1,
  1,
  3,
  4,
  1
);
SQL

sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
BEGIN;

INSERT INTO analysis_sessions (
  root_position_occurrence_id,
  author_type,
  session_kind,
  title,
  started_at
) VALUES (
  10,
  'user',
  'postgame',
  'Postgame review producing a durable plan',
  '2026-07-07 09:30:00'
);

INSERT INTO analysis_nodes (
  analysis_session_id,
  parent_node_id,
  root_position_occurrence_id,
  node_index,
  ply_depth,
  branch_order,
  move_san,
  move_uci,
  fen_after,
  position_hash_after,
  user_note
) VALUES (
  1,
  NULL,
  10,
  0,
  1,
  0,
  'Bb5',
  'f1b5',
  'r1bqkbnr/pppp1ppp/2n5/1B2p3/4P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 0 3',
  'promotion-node-hash-001',
  'Ruyorsa-style plan worth promoting into a reusable study line.'
);

COMMIT;
SQL

# CRP-031 / CRP-032 / CRP-033: promote a durable variation from the analysis
# session into a reusable StudyLine with full core fields and session provenance.
sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
INSERT INTO study_lines (
  title,
  line_purpose,
  root_fen,
  canonical_line_uci,
  origin_analysis_session_id,
  summary,
  status,
  created_at,
  updated_at
) VALUES (
  'Ruyorsa-style Bb5 plan from postgame review',
  'opening-reference',
  'r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3',
  'f1b5 b8c6 f3g1',
  1,
  'Promoted durable plan preserving the reviewed candidate line.',
  'active',
  '2026-07-07 09:35:00',
  '2026-07-07 09:35:00'
);

# CRP-031: a reusable StudyLine may also be created without analysis provenance.
INSERT INTO study_lines (
  title,
  line_purpose,
  root_fen,
  canonical_line_uci,
  origin_analysis_session_id,
  summary,
  status
) VALUES (
  'Standalone K+P endgame technique',
  'endgame-technique',
  '8/8/8/8/8/8/4P3/4K2k w - - 0 1',
  'e1e2 h1h2 e2e4',
  NULL,
  NULL,
  'active'
);
SQL

promoted_row="$(sqlite3 -tabs "$DB_PATH" "SELECT title, line_purpose, root_fen, canonical_line_uci, origin_analysis_session_id, summary, status FROM study_lines WHERE id = 1;")"
[[ "$promoted_row" == $'Ruyorsa-style Bb5 plan from postgame review\topening-reference\tr1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3\tf1b5 b8c6 f3g1\t1\tPromoted durable plan preserving the reviewed candidate line.\tactive' ]] \
  || { echo "promoted study line core fields assertion failed: got [$promoted_row]" >&2; exit 1; }

# CRP-033: provenance must resolve back to the originating analysis session and
# through it to the root PositionOccurrence the session was rooted at.
provenance_row="$(sqlite3 -tabs "$DB_PATH" "SELECT sl.origin_analysis_session_id, s.session_kind, s.root_position_occurrence_id, po.source_kind FROM study_lines AS sl JOIN analysis_sessions AS s ON s.id = sl.origin_analysis_session_id JOIN position_occurrences AS po ON po.id = s.root_position_occurrence_id WHERE sl.id = 1;")"
[[ "$provenance_row" == $'1\tpostgame\t10\tgame' ]] \
  || { echo "study line provenance assertion failed: got [$provenance_row]" >&2; exit 1; }

nullable_origin_row="$(sqlite3 -tabs "$DB_PATH" "SELECT COALESCE(origin_analysis_session_id, 'NULL'), COALESCE(summary, 'NULL'), status FROM study_lines WHERE id = 2;")"
[[ "$nullable_origin_row" == $'NULL\tNULL\tactive' ]] \
  || { echo "nullable origin study line assertion failed: got [$nullable_origin_row]" >&2; exit 1; }

# CRP-032: lifecycle metadata. The schema auto-touches updated_at on update when
# the caller does not supply a new value, while still respecting an explicit value.
sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" "UPDATE study_lines SET status = 'archived' WHERE id = 2;"
auto_touched_updated_at="$(sqlite3 "$DB_PATH" "SELECT updated_at FROM study_lines WHERE id = 2;")"
[[ "$auto_touched_updated_at" != '2026-07-07 09:35:00' ]] \
  || { echo "auto-touched updated_at assertion failed: got [$auto_touched_updated_at]" >&2; exit 1; }
archived_status="$(sqlite3 "$DB_PATH" "SELECT status FROM study_lines WHERE id = 2;")"
[[ "$archived_status" == 'archived' ]] \
  || { echo "archived status assertion failed: got [$archived_status]" >&2; exit 1; }

sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" "UPDATE study_lines SET summary = 'Caller-supplied edit', updated_at = '2026-06-15 12:00:00' WHERE id = 1;"
respected_updated_at="$(sqlite3 -tabs "$DB_PATH" "SELECT updated_at, summary FROM study_lines WHERE id = 1;")"
[[ "$respected_updated_at" == $'2026-06-15 12:00:00\tCaller-supplied edit' ]] \
  || { echo "caller-supplied updated_at assertion failed: got [$respected_updated_at]" >&2; exit 1; }

# CRP-032: approved enum enforcement.
if sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" 2>/dev/null "INSERT INTO study_lines (title, line_purpose, root_fen, canonical_line_uci, status) VALUES ('bad purpose', 'not-a-purpose', '8/8/8/8/8/8/8/K6k w - - 0 1', 'a1a2', 'active');"
then
  echo "expected invalid line_purpose to fail" >&2
  exit 1
fi

if sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" 2>/dev/null "INSERT INTO study_lines (title, line_purpose, root_fen, canonical_line_uci, status) VALUES ('bad status', 'memorize', '8/8/8/8/8/8/8/K6k w - - 0 1', 'a1a2', 'not-a-status');"
then
  echo "expected invalid status to fail" >&2
  exit 1
fi

# CRP-032: required core fields must be non-empty.
if sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" 2>/dev/null "INSERT INTO study_lines (title, line_purpose, root_fen, canonical_line_uci, status) VALUES ('', 'memorize', '8/8/8/8/8/8/8/K6k w - - 0 1', 'a1a2', 'active');"
then
  echo "expected empty title to fail" >&2
  exit 1
fi

if sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" 2>/dev/null "INSERT INTO study_lines (title, line_purpose, root_fen, canonical_line_uci, status) VALUES ('empty fen', 'memorize', '   ', 'a1a2', 'active');"
then
  echo "expected empty root_fen to fail" >&2
  exit 1
fi

# CRP-033: provenance must point at an existing analysis session when set.
if sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" 2>/dev/null "INSERT INTO study_lines (title, line_purpose, root_fen, canonical_line_uci, origin_analysis_session_id, status) VALUES ('dangling provenance', 'memorize', '8/8/8/8/8/8/8/K6k w - - 0 1', 'a1a2', 9999, 'active');"
then
  echo "expected dangling origin_analysis_session_id to fail" >&2
  exit 1
fi

# CRP-038: now that the study_lines table exists, a StudyLine is a valid
# Annotation target (the enum already promised this; activation resolves the
# earlier 'not yet annotatable' placeholder).
sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
INSERT INTO annotations (
  target_type,
  target_id,
  author_type,
  annotation_kind,
  body,
  payload_json
) VALUES (
  'study_line',
  1,
  'user',
  'summary',
  'This line became the default postgame reference.',
  '{"promoted_from":"analysis_session","session_id":1}'
);
SQL

study_line_annotation_row="$(sqlite3 -tabs "$DB_PATH" "SELECT target_type, target_id, annotation_kind FROM annotations WHERE id = 1;")"
[[ "$study_line_annotation_row" == $'study_line\t1\tsummary' ]] \
  || { echo "study_line annotation assertion failed: got [$study_line_annotation_row]" >&2; exit 1; }

# CRP-037 / CRP-050 / ING-026: now that Issue #28 activated the study_line
# linking workflow, a BookAnchor to a study_line is accepted and resolves
# against the existing study_lines table (the manual-linking contract no longer
# rejects this approved target type).
sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
INSERT INTO book_chunks (
  source_document_id,
  chunk_index,
  text
) VALUES (
  1,
  0,
  'Source prose for a chunk.'
);

INSERT INTO book_anchors (
  book_chunk_id,
  target_type,
  target_id,
  anchor_kind
) VALUES (
  1,
  'study_line',
  1,
  'reference'
);
SQL

study_line_anchor_row="$(sqlite3 -tabs "$DB_PATH" "SELECT book_chunk_id, target_type, target_id, anchor_kind FROM book_anchors WHERE target_type = 'study_line';")"
[[ "$study_line_anchor_row" == $'1\tstudy_line\t1\treference' ]] \
  || { echo "study_line book anchor assertion failed: got [$study_line_anchor_row]" >&2; exit 1; }

echo "study line promotion test passed"
