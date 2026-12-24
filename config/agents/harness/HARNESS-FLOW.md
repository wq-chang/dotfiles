# Harness Flow

Two-phase workflow for autonomous AI-driven feature development with mandatory
sensor enforcement and independent review.

---

## Storage and paths

All agent artifacts live outside the project tree, in one shared store with
one slot per project (the project never contains harness files and needs no
`.gitignore` entry):

```
${XDG_DATA_HOME:-~/.local/share}/agent-artifacts/<project-root-path>/
  harness/        ← this harness (PROJECT_DATA)
    active, .guard-state, runs/<slug>/
  designs/        ← brainstorming skill
  plans/          ← planning skill
```

```
DATA_HOME    = ${XDG_DATA_HOME:-$HOME/.local/share}   # trailing / stripped
PROJECT_ROOT = cd "$(git rev-parse --show-toplevel)" && pwd -P
ARTIFACTS    = $DATA_HOME/agent-artifacts/${PROJECT_ROOT#/}
PROJECT_DATA = $ARTIFACTS/harness
RUN_DIR      = $PROJECT_DATA/runs/<slug>
```

The slot is keyed by the checkout's real path, so each git worktree gets its
own slot, and moving or renaming a repo leaves its old slot behind (`mv` it to
the new path, or delete it). The store is local to the machine: no history,
no sync between hosts.

Slots nest when paths do: a repo inside another (a submodule, a nested
checkout, a Claude Code worktree under `.claude/worktrees/`) has its slot
inside the outer repo's slot, and a repo at `$HOME` (or brainstorming run in a
non-repo directory such as `~`) has a slot containing every other slot. Names
never collide and nothing walks the tree, so this is harmless, except when
deleting: `rm -rf` of a slot also deletes every slot nested in it. To clean up
a single repo, look first, and delete only its `harness/`, `designs/` and
`plans/` if anything else is in there. (Moving is fine: a nested repo moves
with its parent.)

Code (skills, prompts, guard) lives separately in the dotfiles repo under
`config/agents/` (`skills/`, `harness/`), shared by every CLI: pi loads it
through `config/pi/skills → ../agents/skills`, Claude Code through per-skill
links in `~/.claude/skills/` (`modules/claude.nix`).

Inside `PROJECT_DATA`:

- `active` — single line: absolute path of the active `RUN_DIR`
- `.guard-state` — loop-prevention counter (`<newest-src-mtime> <blocks>`)
- `runs/<slug>/` — all per-feature artifacts

Inside `RUN_DIR`: `spec.md`, `plan.md`, `review.md`, `approved`, `base`,
`sensor-log.md`, `progress`, `at-map.md`, `review-diff.patch`,
`review-files.txt`, `code-review.md`, `report.md`.

Every git command runs against the project root (`git -C "$PROJECT_ROOT" …`,
no `-- .` pathspec), so a session started in a subdirectory still reviews and
stages the whole change.

A fresh gauntlet run requires the human's "approved" in the current session,
plus a commit and clean working tree before arming
(`git -C "$PROJECT_ROOT" rev-parse --verify HEAD` succeeds;
`git -C "$PROJECT_ROOT" status --porcelain` is empty). Arming records the
approval in `approved` (timestamp + `git hash-object` of spec.md and
plan.md). A resumed run (`base` exists) needs no new approval as long as
`approved` exists and its hashes still match; it preserves the recorded base,
verifies `HEAD == base`, and allows in-progress edits in the tree. Agents
never run `git commit`; on GREEN the implementation is left staged for the
human to commit. A finished `report.md` blocks slug reuse.

---

## Phase 1: Spec & Plan (`harness-spec`)

Generates a reviewed spec + TDD plan. Does NOT implement anything.
Stops at the human approval gate.

```
HUMAN describes intent
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 0. GRILL (optional) — if intent is vague             │
  │    Interview user one question at a time until       │
  │    shared understanding. Facts from codebase,        │
  │    decisions from human. Output: crisp intent.       │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 1. SLUG — mkdir -p $RUN_DIR (outside project tree)   │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 2. SPEC — spec-writer.md → $RUN_DIR/spec.md          │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 3. PLAN — plan-writer.md → $RUN_DIR/plan.md          │
  │    Reads project's sensor declarations first         │
  │    (AGENTS.md or harness.yaml)                       │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 4. INDEPENDENT REVIEW — fresh-context subagent       │
  │    spec-reviewer.md → $RUN_DIR/review.md (Round N)   │
  │    Checks: feasibility grounding, intent alignment,  │
  │    scope discipline, AC quality, plan coverage,      │
  │    contradictions                                    │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼──────────────────┐         REJECT
  │ 5. LOOP                │───────► revise spec/plan ─┐
  │    PASS?               │◄──────────────────────────┘
  │    All-REPEAT escape?  │───────► stop (tie → human)
  │    Max 3 rounds        │───────► keep findings visible
  └─────┬──────────────────┘
        │ PASS (or rounds exhausted)
  ┌─────▼────────────────────────────────────────────────┐
  │ 6. HUMAN GATE (hard stop)                            │
  │    Present spec.md, plan.md, review.md paths         │
  │    "Say 'approved' to unlock the gauntlet."          │
  └──────────────────────┬───────────────────────────────┘
                         │ HUMAN: "approved"
                         ▼
```

---

## Phase 2: Gauntlet (`harness-gauntlet`)

Implements a human-approved spec+plan through a constraint gauntlet.
The human reads only the final `report.md` — GREEN means merge without reading code.

```
HUMAN: "approved"
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 1. ARM GUARD                                         │
  │    Fresh: in-session "approved" + HEAD + clean tree  │
  │      (else stop)                                     │
  │    Resume: $RUN_DIR/approved hashes match spec/plan  │
  │      (else re-approve), preserve base, allow dirty   │
  │      edits, verify HEAD == $RUN_DIR/base             │
  │    rm stale $PROJECT_DATA/.guard-state               │
  │    Write $PROJECT_DATA/active ← absolute $RUN_DIR    │
  │    Fresh only: record approval → $RUN_DIR/approved,  │
  │      then base → $RUN_DIR/base                       │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 2. IMPLEMENT (implementer.md)                        │
  │                                                      │
  │  PER TASK:                                           │
  │    RED → GREEN → REFACTOR (task scope only)          │
  │    SENSOR CHECKPOINT: typecheck → lint → test        │
  │      failure → fix, re-run (≤3 self-correct)         │
  │      append sensor-log.md entry + SRC-FT stamp       │
  │      append progress: DONE <N> <name> <ISO-8601>     │
  │                                                      │
  │  SLICE BOUNDARY (when slice tasks are done):         │
  │    coverage vs threshold                             │
  │    acceptance-test-writer.md writes ATs, runs them,  │
  │      owns at-map.md; failure → fix task → re-run AT  │
  │                                                      │
  │  Resume ($RUN_DIR/base exists): skip DONE tasks in   │
  │  $RUN_DIR/progress. If last DONE task's log entry is │
  │  missing, redo from RED. No new deps; unplanned →    │
  │  "Notes for human" in sensor-log.                    │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 3. FINAL SWEEP                                       │
  │    Coverage vs threshold                             │
  │    Mutation testing (incremental, changed files)     │
  │    vs mutation_score_min                             │
  │    Survivors → strengthen tests, re-run (≤2 rds)     │
  │    Any other declared sensors; log + final stamp     │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 4. INDEPENDENT CODE REVIEW (fresh subagent)          │
  │    EVERY round (all git via -C $PROJECT_ROOT):       │
  │      git add -A  (stage new files, never commit)     │
  │      git diff $(base) > $RUN_DIR/review-diff.patch   │
  │      git diff --name-status $(base)                  │
  │        > $RUN_DIR/review-files.txt                   │
  │    code-reviewer.md (read-only; no shell/git)        │
  │    Output → $RUN_DIR/code-review.md (## Round N)     │
  └─────┬────────────────────────────────────────────────┘
        │
  ┌─────▼──────────────────┐         REJECT
  │ 5. FIX LOOP            │───────► fix + return to step 4
  │    GREEN?              │◄──────────────────────────────┘
  │    All-REPEAT escape?  │───────► stop (tie → human)
  │    Max 3 rounds        │───────► RED with findings
  └─────┬──────────────────┘
        │
  ┌─────▼────────────────────────────────────────────────┐
  │ 6. REPORT + DISARM + STAGE                           │
  │    $RUN_DIR/report.md:                               │
  │      VERDICT GREEN/RED                               │
  │      AC→AT mapping table (from at-map.md)            │
  │      Sensor summary (coverage %, mutation score)     │
  │      Findings, declared-but-missing sensors,         │
  │      "Notes for human", absolute artifact paths      │
  │    GREEN:                                            │
  │      git -C $PROJECT_ROOT add -A                     │
  │      verify nothing unstaged or untracked            │
  │      DO NOT git commit (agent has no commit perms)   │
  │      leave implementation staged for human           │
  │      delete active + .guard-state                    │
  │    RED:                                              │
  │      leave active + .guard-state armed               │
  │      leave implementation uncommitted                │
  │      include absolute abandon command                │
  └──────────────────────────────────────────────────────┘
```

---

## Guard Enforcement

Runs at every settle boundary via pi extension `agent_before_settle`
(or Claude Stop hook in `--claude` mode).

```
session settle
        │
        ▼
harness-guard.py
        │
  ┌─────▼──────────────────────────┐
  │ active missing?                │──yes──► rm .guard-state; exit 0
  └─────┬──────────────────────────┘
        │ no
  ┌─────▼──────────────────────────┐
  │ Feature dir vanished?          │──yes──► rm active + state; exit 0
  └─────┬──────────────────────────┘
        │ no
  ┌─────▼──────────────────────────┐
  │ Fast-path: stamp ≥ last commit │──yes──► rm state; exit 0
  │ AND tree clean?                │
  └─────┬──────────────────────────┘
        │ no
  ┌─────▼──────────────────────────┐
  │ No source files?               │──yes──► rm state; exit 0
  └─────┬──────────────────────────┘
        │ no
  ┌─────▼──────────────────────────┐
  │ Log has SRC-FT stamps?         │
  └─────┬──────────────────────────┘
        │ yes                    no (legacy)
  ┌─────▼──────────┐    ┌─────────▼──────────────┐
  │ src_mtime >    │    │ src_mtime > log mtime? │
  │ newest stamp?  │    └─────────┬──────────────┘
  └─────┬──────────┘              │
    yes │     no             yes  │  no
    ┌───▼──┐ ┌──▼──┐       ┌─────▼───┐ ┌──▼──┐
    │STALE │ │FRESH│       │ STALE   │ │FRESH│
    └──┬───┘ └──┬──┘       └────┬────┘ └──┬──┘
       │        │               │         │
       │   ┌────▼────┐          │    ┌────▼────┐
       │   │rm state │          │    │rm state │
       │   │exit 0   │          │    │exit 0   │
       │   └─────────┘          │    └─────────┘
       │                        │
  ┌────▼────────────────────────▼────┐
  │ Loop prevention:                 │
  │   same src_mtime → increment     │
  │   blocks in .guard-state;        │
  │   3rd stale check → allow, exit 0│
  │                                  │
  │ Otherwise: remediation message   │
  │   pi mode:  stdout, exit 1       │
  │   claude:   stderr, exit 2       │
  └──────────────────────────────────┘
```

### Remediation message

When the guard blocks, it tells the agent to do ONE of:

1. Run declared sensors (per project AGENTS.md or harness.yaml) → append
   results + `SRC-FT` stamp to `$RUN_DIR/sensor-log.md`
2. Complete the gauntlet sweep → write `$RUN_DIR/report.md`
   - GREEN: delete active marker + `.guard-state`
   - RED: leave armed (or run `guard --abandon`)
3. Abandon the run → `guard --abandon` (deletes active marker + `.guard-state`)

### Guard modes

| Mode        | Trigger                            | Behavior                                                                                                                            |
| ----------- | ---------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------- |
| (default)   | pi extension `agent_before_settle` | Remediation returned as visible `custom_message` continuation; script stdout exit 1                                                 |
| `--claude`  | Claude Stop hook                   | Drains hook JSON stdin once at start; ignores `stop_hook_active` (own budget: blocks twice, allows 3rd stale check); stderr, exit 2 |
| `--stamp`   | Implementer at checkpoints         | Prints `SRC-FT <newest-src-mtime>` on stdout                                                                                        |
| `--abandon` | Human drops a run                  | Deletes active marker + `.guard-state`                                                                                              |

---

## Artifacts

| File                         | Writer                   | Reader(s)                          | When                                                                                                          |
| ---------------------------- | ------------------------ | ---------------------------------- | ------------------------------------------------------------------------------------------------------------- |
| `$PROJECT_DATA/active`       | gauntlet step 1          | guard, human                       | Armed at start; deleted on GREEN or `--abandon`                                                               |
| `$PROJECT_DATA/.guard-state` | guard (auto)             | guard (auto)                       | Loop counter; cleared on arm/no-active/vanished/no-sources/fresh/GREEN/abandon; removed when budget exhausted |
| `$RUN_DIR/spec.md`           | spec-writer              | plan-writer, reviewers, human gate | Phase 1, frozen at gate                                                                                       |
| `$RUN_DIR/plan.md`           | plan-writer              | implementer, reviewers, human gate | Phase 1, frozen at gate                                                                                       |
| `$RUN_DIR/review.md`         | spec-reviewer (subagent) | loop rounds, human gate            | Appended per review round                                                                                     |
| `$RUN_DIR/approved`          | gauntlet step 1          | gauntlet preconditions (resume)    | Fresh arm: timestamp + spec/plan `git hash-object`; rewritten only on re-approval                             |
| `$RUN_DIR/base`              | gauntlet step 1          | gauntlet step 4                    | Recorded at fresh arm, preserved on resume                                                                    |
| `$RUN_DIR/sensor-log.md`     | implementer, AT stage    | guard, code-reviewer               | Appended per checkpoint / AT re-run with SRC-FT stamps                                                        |
| `$RUN_DIR/progress`          | implementer              | gauntlet (resume)                  | Appended per task: `DONE N name ISO-8601`                                                                     |
| `$RUN_DIR/at-map.md`         | acceptance-test-writer   | code-reviewer, report              | Created/updated per slice boundary + after AT fix tasks                                                       |
| `$RUN_DIR/review-diff.patch` | gauntlet step 4          | code-reviewer                      | Regenerated every review round                                                                                |
| `$RUN_DIR/review-files.txt`  | gauntlet step 4          | code-reviewer                      | Regenerated every review round                                                                                |
| `$RUN_DIR/code-review.md`    | code-reviewer (subagent) | fix loop, report                   | Appended per review round                                                                                     |
| `$RUN_DIR/report.md`         | gauntlet step 6          | **human**                          | Written once at end; GREEN/RED verdict                                                                        |

---

## Path Resolution Rule

Both skills resolve the static absolute paths once before executing any step
(and `RUN_DIR` after deriving the slug): canonicalize `PROJECT_ROOT` with
`cd "$(git rev-parse --show-toplevel)" && pwd -P`, strip any trailing `/`
from `DATA_HOME`, and resolve `HARNESS_DIR` physically with
`cd -P "$SKILL_DIR/../.." && pwd -P` (skill dirs are reached through
symlinks, and a logical `..` would land next to the link, e.g.
`~/.claude/harness`). The resolved names are `PROJECT_ROOT`, `SKILL_DIR`,
`HARNESS_DIR`, `DATA_HOME`, `ARTIFACTS`, `PROJECT_DATA`, `RUN_DIR`,
`ACTIVE_FILE`, `STATE_FILE`. Prompt references use `<HARNESS_DIR>/...` and artifact
references use `<RUN_DIR>/...`; every `<...>` path placeholder must be
substituted with its absolute path before spawning a subagent or writing
human-facing output. Fresh subagents have no knowledge of the skill directory
or session cwd; the human cannot resolve relative paths.

---

## Sensor Declarations

A project declares sensors in one of two places (AGENTS.md wins if both exist):

**AGENTS.md:**

```markdown
## Sensors

- typecheck: npx tsc --noEmit
- lint: npx eslint .
- test: npm test
- coverage: npm run coverage # optional
- coverage_threshold: 80 # optional
- mutation: npx stryker run # optional
- mutation_score_min: 65 # optional
```

**harness.yaml:**

```yaml
sensors:
  typecheck: npx tsc --noEmit
  lint: npx eslint .
  test: npm test
```

Missing keys are legal — the implementer runs what exists and lists gaps in `report.md`.
Commands must already exist in the project; the harness never adds tooling.

---

## Key Design Decisions

| Decision                                         | Rationale                                                                                                                                                                                                                                                 |
| ------------------------------------------------ | --------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| Fresh-context independent review                 | Reviewer sees artifacts cold; no parent-context contamination                                                                                                                                                                                             |
| Diff supplied as a file                          | Bundled reviewer is read-only without shell/git access; patch regenerated each round                                                                                                                                                                      |
| SRC-FT content stamps in sensor-log.md           | `touch` of the log doesn't bypass the guard; stamps prove content was appended                                                                                                                                                                            |
| Bounded loop prevention budget                   | Blocks twice, allows the 3rd consecutive stale check so a stuck agent isn't trapped forever                                                                                                                                                               |
| Only declared sensors required                   | No auto-REJECT for missing coverage/mutation; gaps → report, not finding                                                                                                                                                                                  |
| All-REPEAT convergence escape                    | Same findings surviving a fix attempt → human breaks the tie; don't burn rounds                                                                                                                                                                           |
| Agent stages, human commits                      | Agents lack commit setup/permission; GREEN leaves reviewed implementation staged                                                                                                                                                                          |
| Clean tree + HEAD precondition (fresh runs)      | Fresh diff and staged GREEN result contain only gauntlet work; resume keeps base + dirty tree                                                                                                                                                             |
| Restage before every review round                | New files appear in diff; final staging matches reviewed work                                                                                                                                                                                             |
| Artifacts in one XDG store (`agent-artifacts`)   | No project-tree pollution, no `.gitignore`/staging exclusions; harness runs, designs and plans share one per-project slot; `bin/bpi` mounts `~/.local/share` writable, Claude Code needs a `sandbox.filesystem.allowWrite` entry (see `adapters/claude.md`) |
| Skills + harness in CLI-neutral `config/agents/` | One copy for every CLI; `HARNESS_DIR` resolves with `cd -P` so symlinked skill dirs still find `config/agents/harness`                                                                                                                                    |
| Approval recorded with spec/plan hashes          | A resumed run in a new session can prove approval; any post-approval edit forces re-approval                                                                                                                                                              |
| Git anchored at `PROJECT_ROOT`                   | `-- .` pathspecs are cwd-relative; a subdirectory session would review/stage a partial change                                                                                                                                                             |
| Single active marker per project                 | Only one gauntlet run per repo at a time; different repos have independent keys                                                                                                                                                                           |
| Acceptance tests after slice tasks               | Per-task `test` checkpoints stay green; AT writer owns at-map.md and is re-run after AT fixes                                                                                                                                                             |
| Path resolution before subagent spawn            | Fresh-context subagents cannot resolve skill-relative paths or assume session cwd                                                                                                                                                                         |
| Guard utility modes (`--stamp`, `--abandon`)     | Implementer stamps checkpoints; human disarms dropped runs                                                                                                                                                                                                |
