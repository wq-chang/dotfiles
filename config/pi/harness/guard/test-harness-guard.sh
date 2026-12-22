#!/usr/bin/env bash
# Fixture-based tests for harness-guard.sh. Run: bash test-harness-guard.sh
set -uo pipefail

GUARD="$(cd "$(dirname "$0")" && pwd)/harness-guard.sh"
PASS=0
FAIL=0

# Portable past/future mtimes (touch -t is POSIX; -d is GNU-only).
PAST=202001010000.00
FUTURE=203801010000.00

# --- temp dir cleanup --------------------------------------------------------
TMPDIRS=()
cleanup() { [ "${#TMPDIRS[@]}" -gt 0 ] && rm -rf "${TMPDIRS[@]}"; }
trap cleanup EXIT

# Isolate harness state/artifacts from the real ~/.local/share.
XDG_DATA_HOME="$(mktemp -d)"
TMPDIRS+=("$XDG_DATA_HOME")
export XDG_DATA_HOME

# Parent-scope work root so repo fixtures are cleaned up from the parent shell.
WORKDIR="$(mktemp -d)"
TMPDIRS+=("$WORKDIR")

ok() {
	PASS=$((PASS + 1))
	echo "ok   - $1"
}
bad() {
	FAIL=$((FAIL + 1))
	echo "FAIL - $1"
}
check() { # name expected actual
	if [ "$2" -eq "$3" ]; then ok "$1"; else bad "$1 (expected exit $2, got $3)"; fi
}

setup_repo() {
	local dir
	dir="$(mktemp -d "$WORKDIR/repo.XXXXXX")"
	git -C "$dir" init -q
	git -C "$dir" config user.email test@test
	git -C "$dir" config user.name test
	echo "console.log('x')" >"$dir/app.ts"
	git -C "$dir" add app.ts
	git -C "$dir" commit -qm init
	echo "$dir"
}

setup_repo_proj() { # name — create a repo dir with spaces in the path
	local parent dir name="$1"
	parent="$(mktemp -d "$WORKDIR/repo.XXXXXX")"
	dir="$parent/$name"
	mkdir -p "$dir"
	git -C "$dir" init -q
	git -C "$dir" config user.email test@test
	git -C "$dir" config user.name test
	echo "console.log('x')" >"$dir/app.ts"
	git -C "$dir" add app.ts
	git -C "$dir" commit -qm init
	echo "$dir"
}

canon_root() { (cd "$1" && pwd -P); }

project_dir() { # repo → harness project data dir under XDG
	local r
	r="$(canon_root "$1")"
	printf '%s/pi-harness/%s' "$XDG_DATA_HOME" "${r#/}"
}

feature_dir() { printf '%s/runs/feat-x' "$(project_dir "$1")"; }

activate() { # repo — create active run pointing at feature dir with a stale log
	local p f
	p="$(project_dir "$1")"
	f="$p/runs/feat-x"
	mkdir -p "$f"
	echo "# sensor log" >"$f/sensor-log.md"
	touch -t "$PAST" "$f/sensor-log.md"
	echo "$f" >"$p/active"
}

make_git_shim() { # bindir — git wrapper that logs arguments to $GIT_TRACE_LOG
	local bindir="$1" real
	real="$(command -v git)"
	mkdir -p "$bindir"
	cat >"$bindir/git" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >>"\${GIT_TRACE_LOG}"
exec "$real" "\$@"
EOF
	chmod +x "$bindir/git"
}

# 1. No active marker → exit 0, clears stale guard state
R=$(setup_repo)
P="$(project_dir "$R")"
mkdir -p "$P"
echo "123 2" >"$P/.guard-state"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "no active marker exits 0" 0 $?
[ ! -f "$P/.guard-state" ] && ok "no active marker removes stale guard state" || bad "no active marker removes stale guard state"

# 2. Active run + fresh log (legacy mtime path) → exit 0
R=$(setup_repo)
P="$(project_dir "$R")"
F="$P/runs/feat-x"
mkdir -p "$F"
echo "# sensor log" >"$F/sensor-log.md"
touch -t "$FUTURE" "$F/sensor-log.md"
echo "$F" >"$P/active"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "fresh log exits 0" 0 $?

# 3. Active run + source newer than log → exit 1 + SENSOR GATE message on stdout
R=$(setup_repo)
activate "$R"
echo "// change" >>"$R/app.ts"
git -C "$R" add app.ts && git -C "$R" commit -qm change
OUT="$(cd "$R" && "$GUARD")"
RC=$?
check "stale exits 1" 1 $RC
echo "$OUT" | grep -q "SENSOR GATE" && ok "stdout contains SENSOR GATE" || bad "stdout contains SENSOR GATE"

# 4. Active run + missing sensor log → exit 1
R=$(setup_repo)
P="$(project_dir "$R")"
F="$P/runs/feat-x"
mkdir -p "$F"
echo "$F" >"$P/active"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "missing log exits 1" 1 $?

# 5. Claude mode → exit 2 + SENSOR GATE message on stderr, stdin drained
R=$(setup_repo)
activate "$R"
echo "// change" >>"$R/app.ts"
git -C "$R" add app.ts && git -C "$R" commit -qm change
ERR="$(cd "$R" && echo '{"stop_hook_active":false}' | "$GUARD" --claude 2>&1 >/dev/null)"
RC=$?
check "claude stale exits 2" 2 $RC
echo "$ERR" | grep -q "SENSOR GATE" && ok "stderr contains SENSOR GATE" || bad "stderr contains SENSOR GATE"

# 5b. Claude mode ignores stop_hook_active on the first stale block
R=$(setup_repo)
activate "$R"
(cd "$R" && printf '{"stop_hook_active":true}' | "$GUARD" --claude >/dev/null 2>&1)
check "claude ignores stop_hook_active on first block (exit 2)" 2 $?

# 5c. Claude mode drains stdin on an early exit (no active marker)
R=$(setup_repo)
FIFODIR="$(mktemp -d)"
TMPDIRS+=("$FIFODIR")
FIFO="$FIFODIR/stdin.fifo"
mkfifo "$FIFO"
(dd if=/dev/zero bs=1024 count=256 2>/dev/null >"$FIFO") &
WRITER=$!
(cd "$R" && "$GUARD" --claude <"$FIFO" >/dev/null 2>&1)
RC=$?
wait "$WRITER"
WRC=$?
check "claude no-active exits 0" 0 $RC
[ "$WRC" -eq 0 ] && ok "claude drains stdin on early exit" || bad "claude drains stdin on early exit (writer exit $WRC)"

# 6. Loop prevention: 3rd consecutive block with unchanged sources → exit 0
R=$(setup_repo)
activate "$R"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
B1=$?
(cd "$R" && "$GUARD" >/dev/null 2>&1)
B2=$?
(cd "$R" && "$GUARD" >/dev/null 2>&1)
B3=$?
check "block 1 exits 1" 1 $B1
check "block 2 exits 1" 1 $B2
check "block 3 allows stop (exit 0)" 0 $B3

# 7. Guard state resets when log becomes fresh again
R=$(setup_repo)
activate "$R"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
touch -t "$FUTURE" "$(feature_dir "$R")/sensor-log.md"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "fresh log after block exits 0" 0 $?
[ ! -f "$(project_dir "$R")/.guard-state" ] && ok "fresh log removes guard state" || bad "fresh log removes guard state"

# 8. Untracked new source file counts as a source change → exit 1
R=$(setup_repo)
activate "$R"
echo "console.log('new')" >"$R/new-file.ts" # untracked, newer than the log
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "untracked newer file exits 1" 1 $?

# 9. Stamped log passes even when log mtime is older than sources
R=$(setup_repo)
activate "$R"
F="$(feature_dir "$R")"
(cd "$R" && "$GUARD" --stamp >>"$F/sensor-log.md")
touch -t "$PAST" "$F/sensor-log.md" # mtime stale, content fresh
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "stamped log with old mtime exits 0" 0 $?

# 9b. Garbage stamp (e.g. pasted placeholder) falls back to legacy mtime path → stale
R=$(setup_repo)
activate "$R"
F="$(feature_dir "$R")"
echo "SRC-FT <mtime>" >>"$F/sensor-log.md"
touch -t "$PAST" "$F/sensor-log.md"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "garbage stamp exits 1 (legacy fallback)" 1 $?

# 9c. Garbage stamp on an otherwise-fresh log does not break the fresh path
R=$(setup_repo)
activate "$R"
F="$(feature_dir "$R")"
echo "SRC-FT <mtime>" >>"$F/sensor-log.md"
touch -t "$FUTURE" "$F/sensor-log.md"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "garbage stamp + fresh mtime exits 0" 0 $?

# 10. Stale stamp (sources changed after the checkpoint) → exit 1
R=$(setup_repo)
activate "$R"
F="$(feature_dir "$R")"
(cd "$R" && "$GUARD" --stamp >>"$F/sensor-log.md")
sleep 1
echo "// change" >>"$R/app.ts"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "source newer than stamp exits 1" 1 $?

# 11. --stamp prints a SRC-FT fingerprint line
R=$(setup_repo)
OUT="$(cd "$R" && "$GUARD" --stamp)"
RC=$?
check "--stamp exits 0" 0 $RC
echo "$OUT" | grep -qE '^SRC-FT [0-9]+$' && ok "--stamp prints SRC-FT line" || bad "--stamp prints SRC-FT line (got: $OUT)"

# 12. --abandon disarms the run and removes state
R=$(setup_repo)
activate "$R"
P="$(project_dir "$R")"
echo "123 1" >"$P/.guard-state"
(cd "$R" && "$GUARD" --abandon >/dev/null 2>&1)
RC=$?
check "--abandon exits 0" 0 $RC
[ ! -f "$P/active" ] && ok "--abandon removes active marker" || bad "--abandon removes active marker"
[ ! -f "$P/.guard-state" ] && ok "--abandon removes guard state" || bad "--abandon removes guard state"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "guard passes after --abandon" 0 $?

# 13. Active marker pointing at a vanished feature dir → disarm + exit 0
R=$(setup_repo)
P="$(project_dir "$R")"
mkdir -p "$P"
echo "123 2" >"$P/.guard-state"
echo "$P/runs/gone" >"$P/active"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "missing feature dir exits 0" 0 $?
[ ! -f "$P/active" ] && ok "missing feature dir removes active marker" || bad "missing feature dir removes active marker"
[ ! -f "$P/.guard-state" ] && ok "missing feature dir removes guard state" || bad "missing feature dir removes guard state"

# 14. Blocks counter resets when sources change between guard calls
R=$(setup_repo)
activate "$R"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "block 1 exits 1" 1 $?
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "block 2 exits 1" 1 $?
# edit source = new mtime → counter should reset
sleep 1
echo "// change" >>"$R/app.ts"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "after source change exits 1 (reset to block 1)" 1 $?
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "block 2 again exits 1" 1 $?
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "block 3 allows stop (exit 0)" 0 $?

# 15. Repo with spaces in path — active marker under XDG works
R="$(setup_repo_proj 'my project')"
activate "$R"
echo "// change" >>"$R/app.ts"
git -C "$R" add app.ts && git -C "$R" commit -qm change
OUT="$(cd "$R" && "$GUARD")"
RC=$?
check "space-in-path stale exits 1" 1 $RC
echo "$OUT" | grep -q "SENSOR GATE" && ok "space-in-path remediation shows" || bad "space-in-path remediation shows"

# 16. Empty repo (no candidate source files) + active run → exit 0, clears state
R=$(setup_repo)
rm "$R/app.ts"
git -C "$R" rm -q app.ts && git -C "$R" commit -qm empty
P="$(project_dir "$R")"
F="$P/runs/feat-x"
mkdir -p "$F"
echo "# log" >"$F/sensor-log.md"
echo "$F" >"$P/active"
echo "123 2" >"$P/.guard-state"
(cd "$R" && "$GUARD" >/dev/null 2>&1)
check "empty repo exits 0" 0 $?
[ ! -f "$P/.guard-state" ] && ok "empty repo clears guard state" || bad "empty repo clears guard state"

# 17. Fast-path: stamp >= last commit time + clean tree → exit 0 without file walk
R=$(setup_repo)
activate "$R"
F="$(feature_dir "$R")"
touch -t "$FUTURE" "$R/app.ts" # mtime >= commit time; content unchanged → clean tree
(cd "$R" && "$GUARD" --stamp >>"$F/sensor-log.md")
P="$(project_dir "$R")"
echo "123 2" >"$P/.guard-state"
BIN="$(mktemp -d)"
TMPDIRS+=("$BIN")
make_git_shim "$BIN"
TRACE="$BIN/git.log"
(cd "$R" && PATH="$BIN:$PATH" GIT_TRACE_LOG="$TRACE" "$GUARD" >/dev/null 2>&1)
RC=$?
check "fast-path (stamp fresh + clean tree) exits 0" 0 $RC
grep -q "ls-files" "$TRACE" && bad "fast-path skips source walk" || ok "fast-path skips source walk"
[ ! -f "$P/.guard-state" ] && ok "fast-path clears guard state" || bad "fast-path clears guard state"

# 18. Fast-path does NOT trigger when tree is dirty (untracked file newer than stamp)
R=$(setup_repo)
activate "$R"
F="$(feature_dir "$R")"
(cd "$R" && "$GUARD" --stamp >>"$F/sensor-log.md")
BIN="$(mktemp -d)"
TMPDIRS+=("$BIN")
make_git_shim "$BIN"
TRACE="$BIN/git.log"
sleep 1
echo "// new" >"$R/dirty.ts" # untracked file newer than the stamp
(cd "$R" && PATH="$BIN:$PATH" GIT_TRACE_LOG="$TRACE" "$GUARD" >/dev/null 2>&1)
check "fast-path skipped (dirty tree) exits 1" 1 $?
grep -q "ls-files" "$TRACE" && ok "dirty tree runs source walk" || bad "dirty tree runs source walk"

# 19. Active run is scoped to its project repo
R1=$(setup_repo)
R2=$(setup_repo)
activate "$R1"
(cd "$R2" && "$GUARD" >/dev/null 2>&1)
check "active run in another project is ignored" 0 $?

# 20. Remediation message mentions harness.yaml and uses the absolute guard path
R=$(setup_repo)
activate "$R"
OUT="$(cd "$R" && "$GUARD")"
echo "$OUT" | grep -q "harness.yaml" && ok "remediation mentions harness.yaml" || bad "remediation mentions harness.yaml"
echo "$OUT" | grep -qF "bash \"$GUARD\" --stamp" && ok "remediation uses absolute guard path" || bad "remediation uses absolute guard path"

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
