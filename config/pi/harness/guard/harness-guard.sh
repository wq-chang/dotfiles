#!/usr/bin/env bash
# harness-guard.sh — end-of-session sensor enforcement for the agent harness.
#
# Modes:
#   harness-guard.sh            generic/pi mode: remediation on stdout, exit 1 when stale
#   harness-guard.sh --claude   Claude Stop hook mode: reads hook JSON on stdin,
#                               remediation on stderr, exit 2 when stale
#   harness-guard.sh --stamp    print "SRC-FT <newest-src-mtime>" on stdout; the
#                               implementer appends this line to sensor-log.md at
#                               each checkpoint
#   harness-guard.sh --abandon  disarm an active run: delete active marker and
#                               guard state, exit 0
#
# State and artifacts live outside the project tree:
#   $XDG_DATA_HOME/pi-harness/<canonical-repo-root-path>/
#     active          single line: absolute path of the active run dir
#     .guard-state    "<newest-src-mtime> <consecutive-block-count>"
#     runs/<slug>/    spec, plan, sensor-log, review artifacts, report
#
# Exit 0 = allow finish (no active run | log fresh | block budget exhausted).
# Non-zero = stale: source files are newer than the sensor log.
#
# Freshness check: if sensor-log.md contains SRC-FT lines (written via --stamp at
# each checkpoint), the newest stamp must be >= the current source fingerprint.
# A stamp shows that content was appended through the guard after the sources
# last changed — a bare `touch` of the log does not pass. Stamps deter
# accidental staleness; they are NOT forgery-proof (a hand-written future stamp
# passes). Honesty is enforced by the code reviewer's diff/log cross-check.
# Logs without any stamp fall back to plain mtime comparison (legacy/human-
# written logs).
#
# Source fingerprint: newest mtime among git-tracked AND untracked, non-ignored
# files (untracked files are sources too). Known limitation: deleting a file
# moves no mtime; the code reviewer catches deletions in the diff.
#
# Portability: Linux (stat -c) and macOS (stat -f), bash 3.2+. Requires git.

set -euo pipefail

MODE="${1:-}"

ROOT="$(git rev-parse --show-toplevel 2>/dev/null || pwd)"
ROOT="$(cd "$ROOT" && pwd -P)"
SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
cd "$ROOT"

if [ -z "${XDG_DATA_HOME:-}" ] && [ -z "${HOME:-}" ]; then
	echo "harness-guard: XDG_DATA_HOME or HOME must be set" >&2
	exit 2
fi
DATA_HOME="${XDG_DATA_HOME:-${HOME}/.local/share}"
PROJECT_DIR="${DATA_HOME%/}/pi-harness/${ROOT#/}"
ACTIVE_FILE="$PROJECT_DIR/active"
STATE_FILE="$PROJECT_DIR/.guard-state"

# stat flavor detection (GNU vs BSD), done once.
if stat -c '%Y' . >/dev/null 2>&1; then
	STAT_FMT=(stat -c %Y)
else
	STAT_FMT=(stat -f %m)
fi

# Newest mtime among git-tracked + untracked non-ignored files. Batched: one
# stat call for the whole list instead of one fork per file. Prints nothing
# when there are no candidate files.
newest_src_mtime() {
	local -a files=()
	local f
	while IFS= read -r -d '' f; do
		[ -e "$f" ] || continue # tracked but deleted
		files+=("$f")
	done < <(git ls-files -z -c -o --exclude-standard 2>/dev/null || true)
	[ "${#files[@]}" -eq 0 ] && return 0
	# `|| true`: a file vanishing mid-run must not kill the guard (set -e/pipefail).
	# printf+xargs chunking keeps argv under ARG_MAX (E2BIG) on huge repos.
	printf '%s\0' "${files[@]}" | xargs -0 -n 1000 "${STAT_FMT[@]}" 2>/dev/null |
		awk '$1 > m { m = $1 } END { if (m > 0) print m }' || true
}

mtime() { stat -c '%Y' "$1" 2>/dev/null || stat -f '%m' "$1" 2>/dev/null || echo 0; }

# --- utility modes -----------------------------------------------------------

if [ "$MODE" = "--stamp" ]; then
	SRC_MTIME="$(newest_src_mtime)"
	[ -n "$SRC_MTIME" ] && echo "SRC-FT $SRC_MTIME"
	exit 0
fi

if [ "$MODE" = "--abandon" ]; then
	rm -f "$ACTIVE_FILE" "$STATE_FILE"
	echo "harness run disarmed ($ACTIVE_FILE removed)"
	exit 0
fi

# --- enforcement mode --------------------------------------------------------

# Drain hook JSON up front in --claude mode so every exit path consumes stdin.
# stop_hook_active is deliberately ignored: the guard's own .guard-state
# budget blocks twice and allows stop on the third stale check.
if [ "$MODE" = "--claude" ]; then
	cat >/dev/null 2>&1 || true
fi

# No active harness run → never interfere with normal sessions. Clear any
# stale loop-prevention state left by a previously disarmed/vanished run.
if [ ! -f "$ACTIVE_FILE" ]; then
	rm -f "$STATE_FILE"
	exit 0
fi

# Preserve interior whitespace (paths may contain spaces); strip a
# trailing CR for CRLF-written markers.
IFS= read -r FEATURE_DIR <"$ACTIVE_FILE" || true
FEATURE_DIR="${FEATURE_DIR%$'\r'}"

# Active marker is empty or points at a vanished run → treat as abandoned:
# disarm instead of blocking every session forever.
if [ -z "$FEATURE_DIR" ] || [ ! -d "$FEATURE_DIR" ]; then
	rm -f "$ACTIVE_FILE" "$STATE_FILE"
	exit 0
fi

LOG="$FEATURE_DIR/sensor-log.md"

# Fast path: if the log has a stamp newer than the last commit AND there are
# no uncommitted/untracked changes, no file walk is needed.
if [ -f "$LOG" ]; then
	LAST_STAMP="$(awk '$1 == "SRC-FT" { v = $2 } END { if (v != "") print v }' "$LOG")"
	case "$LAST_STAMP" in *[!0-9]*) LAST_STAMP="" ;; esac
	if [ -n "$LAST_STAMP" ]; then
		LAST_COMMIT_T="$(git log -1 --format=%ct 2>/dev/null)" || true
		LAST_COMMIT_T="${LAST_COMMIT_T:-0}"
		if [ "$LAST_STAMP" -ge "$LAST_COMMIT_T" ] && \
		   [ -z "$(git status --porcelain 2>/dev/null)" ]; then
			rm -f "$STATE_FILE"
			exit 0
		fi
	fi
fi

SRC_MTIME="$(newest_src_mtime)"
if [ -z "$SRC_MTIME" ]; then # no source files → nothing to enforce
	rm -f "$STATE_FILE"
	exit 0
fi

STALE=0
if [ ! -f "$LOG" ]; then
	STALE=1
else
	# Last stamp wins; empty when the log has no stamps. Non-numeric
	# garbage (e.g. a pasted "SRC-FT <mtime>" placeholder) is discarded
	# and falls through to the legacy mtime path.
	STAMP="$(awk '$1 == "SRC-FT" { v = $2 } END { if (v != "") print v }' "$LOG")"
	case "$STAMP" in *[!0-9]*) STAMP="" ;; esac
	if [ -n "$STAMP" ]; then
		[ "$SRC_MTIME" -gt "$STAMP" ] && STALE=1
	else
		# Legacy logs without stamps: mtime comparison.
		[ "$SRC_MTIME" -gt "$(mtime "$LOG")" ] && STALE=1
	fi
fi

if [ "$STALE" -eq 0 ]; then
	rm -f "$STATE_FILE"
	exit 0
fi

# Loop prevention: same source mtime across blocks → increment counter;
# on the third consecutive stale check with no new edits, allow the stop through.
LAST_MTIME=0
BLOCKS=0
if [ -f "$STATE_FILE" ]; then
	read -r LAST_MTIME BLOCKS <"$STATE_FILE" || true
fi
if [ "$SRC_MTIME" -le "$LAST_MTIME" ]; then
	BLOCKS=$((BLOCKS + 1))
else
	BLOCKS=1
fi
echo "$SRC_MTIME $BLOCKS" >"$STATE_FILE"
if [ "$BLOCKS" -ge 3 ]; then
	rm -f "$STATE_FILE"
	exit 0
fi

MSG="$(cat <<-EOF
	SENSOR GATE: finish blocked — source files are newer than the sensor log.
	Active harness run: $FEATURE_DIR
	Before finishing, do ONE of:
	  1. Run the declared sensors (typecheck → lint → test, per project AGENTS.md or harness.yaml),
	     then append each command + result to: $LOG
	     End the entry with a source-fingerprint stamp line:
	       bash "$SELF" --stamp >> "$LOG"
	  2. If the implementation is complete: run the full gauntlet sweep (coverage,
	     mutation, review), write report.md. On a GREEN verdict delete
	     "$ACTIVE_FILE" and "$STATE_FILE"; on RED leave it armed (or: bash "$SELF" --abandon)
	  3. If this run was abandoned by the human:
	       bash "$SELF" --abandon
	EOF
)"

if [ "$MODE" = "--claude" ]; then
	echo "$MSG" >&2
	exit 2
else
	echo "$MSG"
	exit 1
fi
