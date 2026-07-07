#!/bin/zsh
set -euo pipefail

# @spec ING-011
# @spec ING-012
# @spec ING-013
# @spec ING-014
# @spec CRP-013
#
# PGN retry + per-game dedup under a failed SourceDocument.
#
# The staged-commit model gives every game its own transaction
# (Game + PositionOccurrence + MoveRecord), so a partial multi-game import may
# leave some games committed while the owning SourceDocument stays `failed`.
# This test locks in the retry contract:
#   - a completed content hash skips duplicate whole-file re-import (ING-011)
#   - a failed SourceDocument is reused and reset to pending (ING-012/ING-013)
#   - already committed games are skipped by external_game_key (ING-014/CRP-013)
#
# Per-game dedup is workflow-driven (existence check + skip the whole game
# subtree) rather than a schema IGNORE trigger, because a Game owns dependent
# PositionOccurrence/MoveRecord rows; silently ignoring only the game row would
# orphan duplicate positions. The schema backstops are asserted directly.

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
SCHEMA_PATH="$ROOT_DIR/schema/sqlite/schema.sql"
DB_PATH="$(mktemp /tmp/chess-core-pgn-retry-dedup.XXXXXX.sqlite)"
trap 'rm -f "$DB_PATH"' EXIT

sqlite3 "$DB_PATH" < "$SCHEMA_PATH"

# ---------------------------------------------------------------------------
# Helper: a one-ply mainline game (startpos + 1.e4) committed atomically.
# Arguments: $1 = game id, $2 = position hash prefix, $3 = source_document_id,
#            $4 = external_game_key, $5 = white_player, $6 = pgn_text tail.
# Uses hardcoded position ids derived from deterministic insert order.
# ---------------------------------------------------------------------------
import_one_ply_game() {
  local game_id="$1" hash_prefix="$2" sd_id="$3" key="$4" white="$5" pgn_tail="$6"
  local pos_from=$(( 2 * game_id - 1 ))
  local pos_to=$(( 2 * game_id ))
  sqlite3 "$DB_PATH" <<SQL
BEGIN;

INSERT INTO games (
  source_document_id, external_game_key, white_player, black_player,
  event, site, result, pgn_text
) VALUES (
  $sd_id, '$key', '$white', 'Black Opponent',
  'Retry Cup', 'Online', '1-0', '[White "$white"] $pgn_tail'
);

INSERT INTO position_occurrences (
  fen, side_to_move, position_hash, source_kind, source_ref_id, game_id,
  move_number, ply_index, is_mainline
) VALUES (
  'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
  'w', '${hash_prefix}-start', 'game', $game_id, $game_id, 1, 0, 1
), (
  'rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR b KQkq e3 0 1',
  'b', '${hash_prefix}-e4', 'game', $game_id, $game_id, 1, 1, 1
);

INSERT INTO move_records (
  game_id, from_position_occurrence_id, to_position_occurrence_id,
  ply_index, move_number, side, san, uci, piece, from_square, to_square,
  is_capture, is_check, is_checkmate
) VALUES (
  $game_id, $pos_from, $pos_to,
  1, 1, 'w', 'e4', 'e2e4', 'P', 'e2', 'e4', 0, 0, 0
);

COMMIT;
SQL
}

# ===========================================================================
# Section 1 — ING-011: completed content hash skips duplicate whole-file re-import
# ===========================================================================

sqlite3 "$DB_PATH" <<'SQL'
INSERT INTO source_documents (
  source_type, title, path, content_hash, import_status
) VALUES (
  'pgn', 'completed.pgn', '/tmp/completed.pgn', 'sha256:pgn-completed-001', 'pending'
);
SQL

import_one_ply_game 1 "completed" 1 "completed-game-001" "Completed White" "1. e4 1-0"

sqlite3 "$DB_PATH" <<'SQL'
UPDATE source_documents
SET import_status = 'complete', imported_at = '2026-07-07 09:00:00'
WHERE id = 1;
SQL

completed_doc="$(sqlite3 -tabs "$DB_PATH" "SELECT import_status, imported_at FROM source_documents WHERE id = 1;")"
[[ "$completed_doc" == $'complete\t2026-07-07 09:00:00' ]] \
  || { echo "completed source document assertion failed: got [$completed_doc]" >&2; exit 1; }

# A retry that sees a completed SourceDocument for this content hash must skip
# the whole file. The schema backstop enforces that: registering a fresh pending
# SourceDocument against an already-complete hash is rejected.
if sqlite3 "$DB_PATH" 2>/dev/null <<'SQL'
INSERT INTO source_documents (
  source_type, title, path, content_hash, import_status
) VALUES (
  'pgn', 'completed-retry.pgn', '/tmp/completed-retry.pgn', 'sha256:pgn-completed-001', 'pending'
);
SQL
then
  echo "expected duplicate completed PGN content_hash insert to be rejected" >&2
  exit 1
fi

whole_file_skip_doc="$(sqlite3 -tabs "$DB_PATH" "SELECT COUNT(*), import_status FROM source_documents WHERE content_hash = 'sha256:pgn-completed-001';")"
[[ "$whole_file_skip_doc" == $'1\tcomplete' ]] \
  || { echo "whole-file skip assertion failed: got [$whole_file_skip_doc]" >&2; exit 1; }

whole_file_skip_game_count="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM games WHERE source_document_id = 1;")"
[[ "$whole_file_skip_game_count" == "1" ]] \
  || { echo "whole-file skip game count assertion failed: got [$whole_file_skip_game_count]" >&2; exit 1; }

# ===========================================================================
# Section 2 — ING-012 / ING-013: retry under a failed SourceDocument reuses the
# same record and resets import_status to pending before resuming.
# ===========================================================================

sqlite3 "$DB_PATH" <<'SQL'
INSERT INTO source_documents (
  source_type, title, path, content_hash, import_status
) VALUES (
  'pgn', 'partial.pgn', '/tmp/partial.pgn', 'sha256:pgn-partial-001', 'pending'
);
SQL

# A prior attempt committed game A in its own transaction, then failed on a
# later game and left the SourceDocument in failed state (provenance retained).
import_one_ply_game 2 "partial-a" 2 "partial-game-a" "Partial White A" "1. e4 1-0"

sqlite3 "$DB_PATH" <<'SQL'
UPDATE source_documents SET import_status = 'failed' WHERE id = 2;
SQL

failed_doc="$(sqlite3 -tabs "$DB_PATH" "SELECT import_status, imported_at IS NULL FROM source_documents WHERE id = 2;")"
[[ "$failed_doc" == $'failed\t1' ]] \
  || { echo "failed source document assertion failed: got [$failed_doc]" >&2; exit 1; }

failed_game_count="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM games WHERE source_document_id = 2;")"
[[ "$failed_game_count" == "1" ]] \
  || { echo "partial failure should retain committed game A: got [$failed_game_count]" >&2; exit 1; }

# Retry: the workflow locates the failed SourceDocument by content_hash and
# reuses it (no new row), resetting import_status to pending before resuming.
pre_retry_doc_count="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM source_documents WHERE content_hash = 'sha256:pgn-partial-001';")"
[[ "$pre_retry_doc_count" == "1" ]] \
  || { echo "expected a single failed SourceDocument to reuse: got [$pre_retry_doc_count]" >&2; exit 1; }

sqlite3 "$DB_PATH" <<'SQL'
UPDATE source_documents SET import_status = 'pending' WHERE id = 2;
SQL

reset_doc="$(sqlite3 -tabs "$DB_PATH" "SELECT import_status, imported_at IS NULL FROM source_documents WHERE id = 2;")"
[[ "$reset_doc" == $'pending\t1' ]] \
  || { echo "ING-013 reset-to-pending assertion failed: got [$reset_doc]" >&2; exit 1; }

reuse_doc_count="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM source_documents WHERE content_hash = 'sha256:pgn-partial-001';")"
[[ "$reuse_doc_count" == "1" ]] \
  || { echo "retry must reuse the existing SourceDocument, not create a new row: got [$reuse_doc_count]" >&2; exit 1; }

# ===========================================================================
# Section 3 — ING-014 / CRP-013: per-game dedup by external_game_key within the
# same SourceDocument. Game A is skipped; game B is imported.
# ===========================================================================

# Workflow existence check for game A: a guarded insert is a no-op because the
# game already committed under this SourceDocument in the partial attempt.
sqlite3 "$DB_PATH" <<'SQL'
INSERT INTO games (
  source_document_id, external_game_key, white_player, black_player,
  event, site, result, pgn_text
)
SELECT 2, 'partial-game-a', 'Partial White A', 'Black Opponent',
       'Retry Cup', 'Online', '1-0', '[White "Partial White A"] 1. e4 1-0'
WHERE NOT EXISTS (
  SELECT 1
  FROM games
  WHERE source_document_id = 2 AND external_game_key = 'partial-game-a'
);
SQL

dedup_game_a_count="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM games WHERE source_document_id = 2 AND external_game_key = 'partial-game-a';")"
[[ "$dedup_game_a_count" == "1" ]] \
  || { echo "ING-014 game A dedup assertion failed: got [$dedup_game_a_count]" >&2; exit 1; }

# Game A's subtree is also skipped (no duplicate positions or moves).
dedup_pos_count="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM position_occurrences WHERE game_id = 2;")"
[[ "$dedup_pos_count" == "2" ]] \
  || { echo "game A position dedup assertion failed: got [$dedup_pos_count]" >&2; exit 1; }

dedup_move_count="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM move_records WHERE game_id = 2;")"
[[ "$dedup_move_count" == "1" ]] \
  || { echo "game A move dedup assertion failed: got [$dedup_move_count]" >&2; exit 1; }

# CRP-013 schema backstop: a direct duplicate game A insert (same SourceDocument
# plus external_game_key) is rejected instead of silently creating a duplicate.
if sqlite3 "$DB_PATH" 2>/dev/null <<'SQL'
INSERT INTO games (
  source_document_id, external_game_key, white_player, black_player,
  event, site, result, pgn_text
) VALUES (
  2, 'partial-game-a', 'Partial White A Dup', 'Black Opponent',
  'Retry Cup', 'Online', '1-0', 'duplicate'
);
SQL
then
  echo "expected duplicate external_game_key within a SourceDocument to be rejected" >&2
  exit 1
fi

# Game B is new to this SourceDocument, so the retry imports it. It uses a
# different opening (1.d4) so the two games are distinguishable after retry.
sqlite3 "$DB_PATH" <<'SQL'
BEGIN;

INSERT INTO games (
  source_document_id, external_game_key, white_player, black_player,
  event, site, result, pgn_text
) VALUES (
  2, 'partial-game-b', 'Partial White B', 'Black Opponent',
  'Retry Cup', 'Online', '1-0', '[White "Partial White B"] 1. d4 1-0'
);

INSERT INTO position_occurrences (
  fen, side_to_move, position_hash, source_kind, source_ref_id, game_id,
  move_number, ply_index, is_mainline
) VALUES (
  'rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1',
  'w', 'partial-b-start', 'game', 3, 3, 1, 0, 1
), (
  'rnbqkbnr/pppppppp/8/8/3P4/8/PPP1PPPP/RNBQKBNR b KQkq d3 0 1',
  'b', 'partial-b-d4', 'game', 3, 3, 1, 1, 1
);

INSERT INTO move_records (
  game_id, from_position_occurrence_id, to_position_occurrence_id,
  ply_index, move_number, side, san, uci, piece, from_square, to_square,
  is_capture, is_check, is_checkmate
) VALUES (
  3, 5, 6,
  1, 1, 'w', 'd4', 'd2d4', 'P', 'd2', 'd4', 0, 0, 0
);

UPDATE source_documents
SET import_status = 'complete', imported_at = '2026-07-07 10:00:00'
WHERE id = 2;

COMMIT;
SQL

retried_doc="$(sqlite3 -tabs "$DB_PATH" "SELECT import_status, imported_at FROM source_documents WHERE id = 2;")"
[[ "$retried_doc" == $'complete\t2026-07-07 10:00:00' ]] \
  || { echo "retried source document completion assertion failed: got [$retried_doc]" >&2; exit 1; }

retried_game_keys="$(sqlite3 -tabs "$DB_PATH" "SELECT external_game_key, san, uci FROM games JOIN move_records ON move_records.game_id = games.id WHERE games.source_document_id = 2 ORDER BY games.id;")"
[[ "$retried_game_keys" == $'partial-game-a\te4\te2e4\npartial-game-b\td4\td2d4' ]] \
  || { echo "retried games assertion failed: got [$retried_game_keys]" >&2; exit 1; }

retried_total_games="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM games WHERE source_document_id = 2;")"
[[ "$retried_total_games" == "2" ]] \
  || { echo "retried total game count assertion failed: got [$retried_total_games]" >&2; exit 1; }

retried_total_moves="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM move_records WHERE game_id IN (SELECT id FROM games WHERE source_document_id = 2);")"
[[ "$retried_total_moves" == "2" ]] \
  || { echo "retried total move count assertion failed: got [$retried_total_moves]" >&2; exit 1; }

retried_total_positions="$(sqlite3 "$DB_PATH" "SELECT COUNT(*) FROM position_occurrences WHERE game_id IN (SELECT id FROM games WHERE source_document_id = 2);")"
[[ "$retried_total_positions" == "4" ]] \
  || { echo "retried total position count assertion failed: got [$retried_total_positions]" >&2; exit 1; }

echo "pgn retry and per-game dedup test passed"
