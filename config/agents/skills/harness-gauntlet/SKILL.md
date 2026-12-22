---
name: harness-gauntlet
description: "Implement an approved spec+plan through the constraint gauntlet: TDD with sensor checkpoints, acceptance tests, mutation testing, and independent code review. Ends with a GREEN/RED report. Use only after the human has approved spec.md and plan.md."
---

# Harness: The Gauntlet

Automates implementation of a human-approved spec+plan. The human reads only
the final report.md — GREEN means merge without reading code. The agent never
commits; on GREEN it leaves the implementation staged for the human to commit.

## Paths

Resolve the static absolute paths once at the start, before reading prompts,
writing artifacts, or spawning subagents; set `RUN_DIR` after deriving the
slug. Never pass literal `<...>` placeholders or relative prompt paths to
subagents or into human-facing output.

- `PROJECT_ROOT` — `cd "$(git rev-parse --show-toplevel)" && pwd -P` (canonical project root)
- `SKILL_DIR` — the directory containing this `SKILL.md`
- `HARNESS_DIR` — `$(cd -P "$SKILL_DIR/../.." && pwd -P)/harness`. The `-P` matters: skills are
  usually reached through symlinks (`~/.claude/skills/<name>`, `~/.pi/agent/skills`), and a plain
  `cd`/`pwd` would resolve `..` against the link (e.g. `~/.claude/harness`, which does not exist)
  instead of the real `config/agents/harness`
- `DATA_HOME` — `${XDG_DATA_HOME:-$HOME/.local/share}` with any trailing `/` stripped
- `ARTIFACTS` — `$DATA_HOME/agent-artifacts/${PROJECT_ROOT#/}` (this project's slot in the shared
  agent artifact store; sibling `specs/` and `plans/` belong to other skills)
- `PROJECT_DATA` — `$ARTIFACTS/harness`
- `RUN_DIR` — `$PROJECT_DATA/runs/<slug>` (set after slug step; absolute; outside the project tree)
- `ACTIVE_FILE` — `$PROJECT_DATA/active`
- `STATE_FILE` — `$PROJECT_DATA/.guard-state`
- `APPROVED_FILE` — `$RUN_DIR/approved` (written at arm time; see Preconditions)

**Git commands:** run every git command against the project root, never
the current directory: `git -C "$PROJECT_ROOT" …`. Do not add a `-- .`
pathspec — it limits the command to the cwd, so a session started in a
subdirectory would review and stage only part of the change.

Subagent spawning: follow the adapter for the CLI you are running in —
pi: `<HARNESS_DIR>/adapters/pi.md`; Claude Code:
`<HARNESS_DIR>/adapters/claude.md`. All run artifacts live under `<RUN_DIR>/`; all
reference prompts live under `<HARNESS_DIR>/`.

## Preconditions (verify, else stop)

- `<RUN_DIR>/spec.md` and `<RUN_DIR>/plan.md` exist.
- **Approval** — the gauntlet only runs an approved spec+plan:
  - *Fresh run* (`<RUN_DIR>/base` does not exist): the human has said
    "approved" (or equivalent) for this slug in this session. Step 1
    records that approval in `<APPROVED_FILE>`.
  - *Resume run* (`<RUN_DIR>/base` exists): the approval was given in an
    earlier session, so check the record instead. `<APPROVED_FILE>` must
    exist, and its `spec` and `plan` hashes must equal
    `git hash-object "$RUN_DIR/spec.md"` and
    `git hash-object "$RUN_DIR/plan.md"`. If the file is missing or a hash
    differs, spec/plan changed after approval: stop and ask the human to
    re-approve. Only after they say "approved" in this session, rewrite
    `<APPROVED_FILE>` (same format as step 1) and continue.
- Project `AGENTS.md` (or `harness.yaml`) declares sensors (format:
  `<HARNESS_DIR>/sensors.md`). Missing keys are legal — run what exists,
  list gaps in report.md.
- If `<RUN_DIR>/report.md` exists, this slug already has a finished run:
  stop and tell the human to use a new slug or explicitly archive/clear the
  old run directory.
- **Fresh run** (`<RUN_DIR>/base` does not exist): the repository must have a
  commit and a clean working tree —
  `git -C "$PROJECT_ROOT" rev-parse --verify HEAD` succeeds and
  `git -C "$PROJECT_ROOT" status --porcelain` is empty. If not, stop before
  arming and tell the human to commit/stash their work or create an initial
  commit. The review diff and staged GREEN result must contain gauntlet work
  only.
- **Resume run** (`<RUN_DIR>/base` exists): in-progress implementation edits
  in the working tree are expected and allowed. Verify
  `git -C "$PROJECT_ROOT" rev-parse HEAD` equals the recorded
  `<RUN_DIR>/base`; if HEAD moved, stop and tell the human to restore the
  base or clear/restart the run.

## Flow

1. **Arm the guard** — verify the preconditions above, then:
   `mkdir -p "$RUN_DIR" "$PROJECT_DATA"`, remove any stale guard state
   (`rm -f "$STATE_FILE"`), and write the absolute `$RUN_DIR` into
   `"$ACTIVE_FILE"`. On a fresh run only, first record the approval, then
   the review base:

   ```bash
   {
     echo "approved-at $(date -u +%Y-%m-%dT%H:%M:%SZ)"
     echo "spec $(git hash-object "$RUN_DIR/spec.md")"
     echo "plan $(git hash-object "$RUN_DIR/plan.md")"
   } > "$RUN_DIR/approved"
   git -C "$PROJECT_ROOT" rev-parse HEAD > "$RUN_DIR/base"
   ```

   Never edit spec.md or plan.md after this point; a changed hash forces
   re-approval on resume. On resume, preserve the existing base and
   `approved` and never overwrite them (except the re-approval case above).
   Only one run can be active per project — arming overwrites any previous
   active marker and state.
2. **Implement** — read `<HARNESS_DIR>/prompts/implementer.md` and follow it:
   task-by-task TDD with mandatory sensor checkpoints logged to
   `<RUN_DIR>/sensor-log.md`. **Resume:** if `<RUN_DIR>/base` exists, this is
   a resumed run. Skip tasks already marked DONE in `<RUN_DIR>/progress` and
   resume from the first incomplete task. Verify the last DONE task's
   sensor-log entry is present before continuing — if missing, re-run that
   task from the RED step (its implementation may exist but was never
   validated).
   **Slice boundary:** when a slice's implementer tasks are done, read
   `<HARNESS_DIR>/prompts/acceptance-test-writer.md` and follow it for the
   slice's ACs: it writes the ATs in the existing runner, runs them, and
   creates/updates ALL statuses in `<RUN_DIR>/at-map.md`. The AT stage alone
   owns at-map.md; the implementer never edits it. If an AT fails, the AT
   stage reports the failure as a defect; the implementer fixes it as a task
   with a sensor checkpoint, then the AT stage is re-run to verify and
   refresh every status in at-map.md before continuing. Then re-run the test
   suite and log it.
3. **Final sweep** — coverage vs threshold; mutation testing (incremental,
   changed files only) vs `mutation_score_min`; any other declared sensors.
   Mutation survivors that matter → strengthen tests, re-run (max 2 rounds).
   Log every result to `<RUN_DIR>/sensor-log.md`, ending the final entry with
   `python3 -I <HARNESS_DIR>/guard/harness-guard.py --stamp` output (`SRC-FT ...`)
   so the guard sees the log as fresh after test changes.
4. **Independent review** — before EVERY round:
   a. Stage all implementation files so new files appear in the diff:
      `git -C "$PROJECT_ROOT" add -A` (never commit).
   b. Regenerate the review artifacts from the recorded base:
      `git -C "$PROJECT_ROOT" diff "$(cat "$RUN_DIR/base")" > "$RUN_DIR/review-diff.patch"`
      `git -C "$PROJECT_ROOT" diff --name-status "$(cat "$RUN_DIR/base")" > "$RUN_DIR/review-files.txt"`
   c. Spawn a fresh-context subagent (per adapter; use the bundled read-only
      `reviewer` agent — it has no shell/git access) with this task:
      "Read <HARNESS_DIR>/prompts/code-reviewer.md and follow it. Use the
      output format required by `<HARNESS_DIR>/prompts/code-reviewer.md`
      (`VERDICT: GREEN` or `VERDICT: REJECT`), overriding your default
      template. Project root: <PROJECT_ROOT>. Spec: <RUN_DIR>/spec.md. Plan:
      <RUN_DIR>/plan.md. Review diff: <RUN_DIR>/review-diff.patch. Changed
      files: <RUN_DIR>/review-files.txt. Test files: read from the project
      root using paths listed in <RUN_DIR>/at-map.md and the diff. Sensor log:
      <RUN_DIR>/sensor-log.md. AC→AT map: <RUN_DIR>/at-map.md. Sensor
      declarations: <abs path to AGENTS.md> (or <abs path to harness.yaml>
      if AGENTS.md has no ## Sensors block)."
      Substitute every `<...>` path placeholder with the resolved absolute
      path before spawning. For rounds ≥2, append: "Prior review rounds:
      <RUN_DIR>/code-review.md — mark each finding NEW or REPEAT."
   d. Append the reviewer's full output to `<RUN_DIR>/code-review.md` under a
      `## Round N` heading.
5. **Fix loop** — VERDICT: REJECT → fix findings as new tasks (with sensor
   checkpoints). If any fix task adds, changes, or repairs an AT or test,
   re-run the acceptance-test stage afterward so it re-runs the ATs and
   updates ALL statuses in `<RUN_DIR>/at-map.md`; then run the full test
   suite, log command/result to `<RUN_DIR>/sensor-log.md`, and append
   `python3 -I <HARNESS_DIR>/guard/harness-guard.py --stamp` output (`SRC-FT ...`)
   so the log stays fresh. Then return to step 4 (restage, regenerate the
   diff, review again). Convergence escape: if a round's blocker findings are
   all REPEATs (the same issues surviving a fix attempt), stop looping and
   report RED with the unresolved findings — the human breaks the tie. Hard
   cap: 3 rounds, then report RED with unresolved findings.
6. **Report + disarm + stage** — write `<RUN_DIR>/report.md`: verdict line
   (GREEN/RED), AC→AT mapping table (from at-map.md), sensor summary
   (coverage %, mutation score, thresholds), findings (if any),
   declared-but-missing sensors, any "Notes for human" entries from
   sensor-log.md, and the absolute path of every artifact.
   **On GREEN:**
   - Stage the implementation only: `git -C "$PROJECT_ROOT" add -A`, then
     verify nothing is left unstaged or untracked
     (`git -C "$PROJECT_ROOT" diff --quiet` succeeds and
     `git -C "$PROJECT_ROOT" ls-files --others --exclude-standard` prints
     nothing).
   - Do NOT run `git commit` — the agent has no commit configuration or
     permission. Tell the human the implementation is staged and ready to
     commit, and include the staged summary
     (`git -C "$PROJECT_ROOT" diff --cached --stat`).
   - Delete `"$ACTIVE_FILE"` and `"$STATE_FILE"` (disarm).
   **On RED:**
   - Leave `"$ACTIVE_FILE"` and `"$STATE_FILE"` armed and leave the
     implementation uncommitted; tell the human exactly what to look at, and
     include the exact abandon command with resolved absolute paths:
     `cd <PROJECT_ROOT> && python3 -I <HARNESS_DIR>/guard/harness-guard.py --abandon`.
   Never write unresolved `<...>` placeholders or relative paths into
   human-facing output.
