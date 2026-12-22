#!/usr/bin/env -S python3 -I
"""harness-guard — end-of-session sensor enforcement for the agent harness.

Modes:
  harness-guard.py            generic/pi mode: remediation on stdout, exit 1 when stale
  harness-guard.py --claude   Claude Stop hook mode: reads hook JSON on stdin,
                              remediation on stderr, exit 2 when stale
  harness-guard.py --stamp    print "SRC-FT <newest-src-mtime>" on stdout; the
                              implementer appends this line to sensor-log.md at
                              each checkpoint
  harness-guard.py --abandon  disarm an active run: delete active marker and
                              guard state, exit 0

State and artifacts live outside the project tree, in the shared agent
artifact store (see config/agents/harness/HARNESS-FLOW.md):
  ${XDG_DATA_HOME:-$HOME/.local/share}/agent-artifacts/<canonical-repo-root-path>/
    harness/
      active          single line: absolute path of the active run dir
      .guard-state    "<newest-src-mtime> <consecutive-block-count>"
      runs/<slug>/    spec, plan, sensor-log, review artifacts, report
    specs/, plans/    written by other skills; the guard ignores them

Exit 0 = allow finish (no active run | log fresh | block budget exhausted).
Non-zero = stale: source files are newer than the sensor log.

Freshness check: if sensor-log.md contains SRC-FT lines (written via --stamp at
each checkpoint), the newest stamp must be >= the current source fingerprint.
A stamp shows that content was appended through the guard after the sources
last changed — a bare `touch` of the log does not pass. Stamps deter
accidental staleness; they are NOT forgery-proof (a hand-written future stamp
passes). Honesty is enforced by the code reviewer's diff/log cross-check.
Logs without any stamp fall back to plain mtime comparison (legacy/human-
written logs).

Source fingerprint: newest mtime among git-tracked AND untracked, non-ignored
files (untracked files are sources too). Known limitation: deleting a file
moves no mtime; the code reviewer catches deletions in the diff.

Portability: Python 3.9+ (stdlib only; `from __future__ import annotations`
keeps the `X | None` hints from being evaluated on 3.9), runs with -I
(isolated mode), requires git.
"""

from __future__ import annotations

import contextlib
import os
import subprocess
import sys

MODE = sys.argv[1] if len(sys.argv) > 1 else ""


def find_root() -> str:
    """Canonical project root: git toplevel, or cwd outside a repo."""
    try:
        proc = subprocess.run(
            ["git", "rev-parse", "--show-toplevel"],
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    except OSError:
        proc = None
    root = ""
    if proc is not None and proc.returncode == 0:
        root = os.fsdecode(proc.stdout).rstrip("\n")
    return os.path.realpath(root or os.getcwd())


ROOT = find_root()
SELF = os.path.abspath(__file__)
os.chdir(ROOT)


def git(*args: str) -> bytes | None:
    """Run git in the project root; stdout bytes, or None on failure."""
    try:
        proc = subprocess.run(
            ["git", *args],
            cwd=ROOT,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=False,
        )
    except OSError:
        return None
    return proc.stdout if proc.returncode == 0 else None


xdg_data_home = os.environ.get("XDG_DATA_HOME") or ""
home = os.environ.get("HOME") or ""
if not xdg_data_home and not home:
    print("harness-guard: XDG_DATA_HOME or HOME must be set", file=sys.stderr)
    sys.exit(2)

DATA_HOME = xdg_data_home or f"{home}/.local/share"
PROJECT_DIR = f"{DATA_HOME.rstrip('/')}/agent-artifacts/{ROOT.lstrip('/')}/harness"
ACTIVE_FILE = f"{PROJECT_DIR}/active"
STATE_FILE = f"{PROJECT_DIR}/.guard-state"


def newest_src_mtime() -> int | None:
    """Newest mtime among git-tracked + untracked non-ignored files.

    Returns None when there are no candidate files (or all mtimes are 0).
    """
    out = git("ls-files", "-z", "-c", "-o", "--exclude-standard")
    if not out:
        return None
    root_b = os.fsencode(ROOT)
    best = 0
    for raw in out.split(b"\0"):
        if not raw:
            continue
        try:
            # One lstat per candidate; a tracked-but-deleted or vanishing file
            # is skipped instead of aborting the guard. lstat, not stat: git
            # tracks a symlink itself, so its target's mtime must not count.
            mtime = int(os.lstat(os.path.join(root_b, raw)).st_mtime)
        except OSError:
            continue
        best = max(best, mtime)
    return best if best > 0 else None


def file_mtime(path: str) -> int:
    try:
        return int(os.stat(path).st_mtime)
    except OSError:
        return 0


def last_stamp(log_path: str) -> int | None:
    """Numeric value of the last SRC-FT line, or None if absent/garbage."""
    value: str | None = None
    try:
        with open(log_path, "r", encoding="utf-8", errors="surrogateescape") as fh:
            for line in fh:
                fields = line.split()
                if fields and fields[0] == "SRC-FT":
                    value = fields[1] if len(fields) > 1 else ""
    except OSError:
        return None
    if value is None or not (value.isascii() and value.isdigit()):
        return None
    return int(value)


def remove(path: str) -> None:
    try:
        os.unlink(path)
    except FileNotFoundError:
        pass


def read_active() -> str:
    """Active run dir: first line, interior whitespace preserved, CR stripped."""
    try:
        with open(ACTIVE_FILE, "r", encoding="utf-8", errors="surrogateescape") as fh:
            line = fh.readline()
    except OSError:
        return ""
    return line.removesuffix("\n").removesuffix("\r")


# --- utility modes -----------------------------------------------------------

if MODE == "--stamp":
    src_mtime = newest_src_mtime()
    if src_mtime is not None:
        print(f"SRC-FT {src_mtime}")
    sys.exit(0)

if MODE == "--abandon":
    remove(ACTIVE_FILE)
    remove(STATE_FILE)
    print(f"harness run disarmed ({ACTIVE_FILE} removed)")
    sys.exit(0)

# --- enforcement mode --------------------------------------------------------

# Drain hook JSON up front in --claude mode so every exit path consumes stdin.
# stop_hook_active is deliberately ignored: the guard's own .guard-state
# budget blocks twice and allows stop on the third stale check.
if MODE == "--claude":
    with contextlib.suppress(OSError, ValueError):
        _ = sys.stdin.buffer.read()

# No active harness run → never interfere with normal sessions. Clear any
# stale loop-prevention state left by a previously disarmed/vanished run.
if not os.path.isfile(ACTIVE_FILE):
    remove(STATE_FILE)
    sys.exit(0)

FEATURE_DIR = read_active()

# Active marker is empty or points at a vanished run → treat as abandoned:
# disarm instead of blocking every session forever.
if not FEATURE_DIR or not os.path.isdir(FEATURE_DIR):
    remove(ACTIVE_FILE)
    remove(STATE_FILE)
    sys.exit(0)

LOG = f"{FEATURE_DIR}/sensor-log.md"

# Fast path: if the log has a stamp newer than the last commit AND there are
# no uncommitted/untracked changes, no file walk is needed.
if os.path.isfile(LOG):
    last = last_stamp(LOG)
    if last is not None:
        commit_t = 0
        commit_raw = git("log", "-1", "--format=%ct")
        if commit_raw:
            try:
                commit_t = int(commit_raw.strip() or b"0")
            except ValueError:
                commit_t = 0
        status = git("status", "--porcelain")
        if last >= commit_t and not (status or b"").strip():
            remove(STATE_FILE)
            sys.exit(0)

SRC_MTIME = newest_src_mtime()
if SRC_MTIME is None:  # no source files → nothing to enforce
    remove(STATE_FILE)
    sys.exit(0)

if not os.path.isfile(LOG):
    stale = True
else:
    # Last stamp wins; None when the log has no valid stamps. Non-numeric
    # garbage (e.g. a pasted "SRC-FT <mtime>" placeholder) is discarded and
    # falls through to the legacy mtime path.
    stamp = last_stamp(LOG)
    if stamp is not None:
        stale = SRC_MTIME > stamp
    else:
        # Legacy logs without stamps: mtime comparison.
        stale = SRC_MTIME > file_mtime(LOG)

if not stale:
    remove(STATE_FILE)
    sys.exit(0)

# Loop prevention: same source mtime across blocks → increment counter;
# on the third consecutive stale check with no new edits, allow the stop through.
last_mtime = 0
blocks = 0
if os.path.isfile(STATE_FILE):
    try:
        with open(STATE_FILE, "r", encoding="utf-8", errors="surrogateescape") as fh:
            parts = fh.readline().split()
        last_mtime = int(parts[0]) if len(parts) >= 1 else 0
        blocks = int(parts[1]) if len(parts) >= 2 else 0
    except (OSError, ValueError):
        last_mtime = 0
        blocks = 0
if SRC_MTIME <= last_mtime:
    blocks += 1
else:
    blocks = 1
with open(STATE_FILE, "w", encoding="utf-8") as fh:
    _ = fh.write(f"{SRC_MTIME} {blocks}\n")
if blocks >= 3:
    remove(STATE_FILE)
    sys.exit(0)

MSG = f"""SENSOR GATE: finish blocked — source files are newer than the sensor log.
Active harness run: {FEATURE_DIR}
Before finishing, do ONE of:
  1. Run the declared sensors (typecheck → lint → test, per project AGENTS.md or harness.yaml),
     then append each command + result to: {LOG}
     End the entry with a source-fingerprint stamp line:
       python3 -I "{SELF}" --stamp >> "{LOG}"
     Failing results count too: if you are stopping because you are blocked
     (a sensor still fails after 3 fix attempts, or you need the human),
     log the failing result and the blocker, add the stamp, then stop and
     report the blocker to the human.
  2. If the implementation is complete: run the full gauntlet sweep (coverage,
     mutation, review), write report.md. On a GREEN verdict delete
     "{ACTIVE_FILE}" and "{STATE_FILE}"; on RED leave it armed (or: python3 -I "{SELF}" --abandon)
  3. If this run was abandoned by the human:
       python3 -I "{SELF}" --abandon"""

if MODE == "--claude":
    print(MSG, file=sys.stderr)
    sys.exit(2)
print(MSG)
sys.exit(1)
