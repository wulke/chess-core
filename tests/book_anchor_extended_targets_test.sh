#!/bin/zsh
set -euo pipefail

# @spec CRP-035
# @spec CRP-037
# @spec CRP-050
# @spec ING-020
# @spec ING-026

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCHEMA_PATH="$ROOT_DIR/schema/sqlite/schema.sql"
DB_PATH="$(mktemp /tmp/chess-core-book-anchor-extended-targets.XXXXXX.sqlite)"
trap 'rm -f "$DB_PATH"' EXIT

sqlite3 "$DB_PATH" < "$SCHEMA_PATH"

# --- Fixtures ---
# A source PDF + BookChunk is the anchor source. A separate PGN source + Game +
# game-root PositionOccurrence back an AnalysisSession + AnalysisNode. A
# standalone StudyLine rounds out the four target types activated by issue #28.

sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
INSERT INTO source_documents (
  source_type,
  title,
  path,
  content_hash,
  import_status,
  imported_at
) VALUES (
  'pdf',
  'book-anchor-extended-book.pdf',
  '/tmp/book-anchor-extended-book.pdf',
  'sha256:ba-ext-book',
  'complete',
  '2026-07-07 10:00:00'
);

INSERT INTO book_chunks (
  source_document_id,
  chapter_label,
  section_label,
  page_start,
  page_end,
  chunk_index,
  text
) VALUES (
  1,
  'Chapter 1',
  'Anchoring targets',
  7,
  8,
  0,
  'Source prose that must remain unchanged after extended-target linking.'
);

INSERT INTO source_documents (
  source_type,
  title,
  path,
  content_hash,
  import_status,
  imported_at
) VALUES (
  'pgn',
  'book-anchor-extended-game.pgn',
  '/tmp/book-anchor-extended-game.pgn',
  'sha256:ba-ext-game',
  'complete',
  '2026-07-07 10:05:00'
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
  2,
  'ba-ext-game-001',
  'White',
  'Black',
  'Extended Anchor Game',
  'Local',
  '1-0',
  '[Event "Extended Anchor Game"] 1. e4 e5 1-0'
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
  1,
  'r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3',
  'w',
  'ba-ext-game-root-hash',
  'game',
  1,
  1,
  3,
  4,
  1
);
SQL

# An AnalysisSession needs at least one AnalysisNode to satisfy its deferred
# nonempty-guard foreign key, so seed both in one transaction.
sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
BEGIN;

INSERT INTO analysis_sessions (
  root_position_occurrence_id,
  author_type,
  session_kind,
  title,
  started_at
) VALUES (
  1,
  'user',
  'postgame',
  'Review feeding extended book anchors',
  '2026-07-07 10:10:00'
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
  position_hash_after
) VALUES (
  1,
  NULL,
  1,
  0,
  1,
  0,
  'Bb5',
  'f1b5',
  'r1bqkbnr/pppp1ppp/2n5/1B2p3/4P3/5N2/PPPP1PPP/RNBQK2R b KQkq - 0 3',
  'ba-ext-node-hash-001'
);

COMMIT;
SQL

sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
INSERT INTO study_lines (
  title,
  line_purpose,
  root_fen,
  canonical_line_uci,
  origin_analysis_session_id,
  summary,
  status
) VALUES (
  'Extended anchor reference line',
  'opening-reference',
  'r1bqkbnr/pppp1ppp/2n5/4p3/4P3/5N2/PPPP1PPP/RNBQKB1R w KQkq - 2 3',
  'f1b5',
  NULL,
  NULL,
  'active'
);
SQL

# --- CRP-037 / CRP-050 / ING-020: happy path ---
# Link one BookChunk to each newly-activated target type in a single atomic
# submission (one BookAnchor per target, multiple targets per source chunk).
sqlite3 -cmd 'PRAGMA foreign_keys = ON' "$DB_PATH" <<'SQL'
BEGIN;

INSERT INTO book_anchors (
  book_chunk_id,
  target_type,
  target_id,
  anchor_kind
) VALUES (
  1,
  'game',
  1,
  'example'
);

INSERT INTO book_anchors (
  book_chunk_id,
  target_type,
  target_id,
  anchor_kind
) VALUES (
  1,
  'analysis_session',
  1,
  'discussion'
);

INSERT INTO book_anchors (
  book_chunk_id,
  target_type,
  target_id,
  anchor_kind
) VALUES (
  1,
  'analysis_node',
  1,
  'reference'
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
  'exercise'
);

COMMIT;
SQL

anchor_rows="$(sqlite3 -tabs "$DB_PATH" "SELECT target_type, target_id, anchor_kind FROM book_anchors ORDER BY id;")"
[[ "$anchor_rows" == $'game\t1\texample\nanalysis_session\t1\tdiscussion\nanalysis_node\t1\treference\nstudy_line\t1\texercise' ]] \
  || { echo "extended anchor rows assertion failed: got [$anchor_rows]" >&2; exit 1; }

# CRP-035: the source BookChunk must remain unchanged after extended linking.
chunk_row="$(sqlite3 -tabs "$DB_PATH" "SELECT chapter_label, section_label, page_start, page_end, text FROM book_chunks WHERE id = 1;")"
[[ "$chunk_row" == $'Chapter 1\tAnchoring targets\t7\t8\tSource prose that must remain unchanged after extended-target linking.' ]] \
  || { echo "book chunk mutation assertion failed: got [$chunk_row]" >&2; exit 1; }

# --- ING-026: invalid target_id rejection for each extended target type ---
for target_type in game analysis_session analysis_node study_line; do
  if sqlite3 "$DB_PATH" 2>/dev/null <<SQL
INSERT INTO book_anchors (
  book_chunk_id,
  target_type,
  target_id,
  anchor_kind
) VALUES (
  1,
  '$target_type',
  999,
  'reference'
);
SQL
  then
    echo "expected invalid $target_type target_id insert to fail" >&2
    exit 1
  fi
done

count_after_rejections="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM book_anchors;")"
[[ "$count_after_rejections" == "4" ]] \
  || { echo "unexpected anchor count after invalid target rejections: got [$count_after_rejections]" >&2; exit 1; }

echo "book anchor extended targets test passed"
