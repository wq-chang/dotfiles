---
name: harness-spec
description: "Generate a reviewed feature spec + TDD plan with an independent AI review loop, stopping at the human approval gate. Use when starting a new feature: after the user describes intent, before any implementation."
---

# Harness: Spec & Plan

Automates: spec → plan → independent review loop → **human gate**. Does NOT
implement anything.

## Scope check

Bug fixes, single functions, small well-understood changes → this skill is
overkill. Use `tdd-workflow` (user reviews tests) or work directly. This
skill is for full features where the human will NOT review code or tests.

## Paths

Resolve the static absolute paths once at the start, before reading prompts or
writing artifacts; set `RUN_DIR` after deriving the slug in step 1. Never
pass literal `<...>` placeholders or relative prompt paths to subagents or
into human-facing output.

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
- `RUN_DIR` — `$PROJECT_DATA/runs/<slug>` (set in step 1; absolute; outside the project tree)

Subagent spawning: follow the adapter for the CLI you are running in —
pi: `<HARNESS_DIR>/adapters/pi.md`; Claude Code:
`<HARNESS_DIR>/adapters/claude.md`. All prompt references below use
`<HARNESS_DIR>/prompts/<file>.md` and all run artifacts live under
`<RUN_DIR>/`.

## Flow

0. **Grill (optional)** — if the user's intent is vague or underspecified,
   run a grilling session first (use the `grilling` skill when installed; the
   protocol is summarized here so this skill stays portable across adapters).
   Interview the user one question at a time, walking down each branch of the
   decision tree until you reach shared understanding. Look up facts in the
   codebase rather than asking. Put every decision to the user and wait for
   their answer before continuing. Do not act until they confirm. The output
   of this step is a crisp, unambiguous intent statement — feed that as input
   to step 2. Skip this step if the intent is already precise.
1. **Slug** — derive a kebab-case feature slug from the user's intent. If
   `$RUN_DIR` already exists and is non-empty, stop and ask the human whether
   to choose a new slug or explicitly archive/clear the old run directory; do
   not silently reuse artifacts from a previous run. Then
   `mkdir -p "$RUN_DIR"` (outside the project tree — never write run
   artifacts into the project).
2. **Write spec** — read `<HARNESS_DIR>/prompts/spec-writer.md` and follow it
   to produce `<RUN_DIR>/spec.md`.
3. **Write plan** — read `<HARNESS_DIR>/prompts/plan-writer.md` and follow it
   to produce `<RUN_DIR>/plan.md`. Read the project's sensor block first
   (`AGENTS.md` or `harness.yaml`, format `<HARNESS_DIR>/sensors.md`); if
   neither declares sensors, note the gap in plan.md.
4. **Independent review** — spawn a fresh-context subagent (per adapter; use
   the bundled read-only `reviewer` agent when available) with this task:
   "Read <HARNESS_DIR>/prompts/spec-reviewer.md and follow it. Use the output
   format required by `<HARNESS_DIR>/prompts/spec-reviewer.md` (`VERDICT:
   PASS` or `VERDICT: REJECT`), overriding your default template. User
   intent: <verbatim intent>. Spec: <RUN_DIR>/spec.md. Plan:
   <RUN_DIR>/plan.md."
   Substitute every `<...>` path placeholder with its resolved absolute path
   and `<verbatim intent>` with the user's intent before spawning. For rounds
   ≥2, append: "Prior review rounds: <RUN_DIR>/review.md — mark each finding
   NEW or REPEAT." Append its full output to `<RUN_DIR>/review.md` under a
   `## Round N` heading.
5. **Loop** — VERDICT: REJECT → revise spec/plan against findings, review
   again. Convergence escape: if a round's blocker findings are all REPEATs
   (the same issues surviving a revision attempt), stop looping immediately
   and continue to step 6 — the human breaks the tie. Hard cap: 3 rounds;
   if still rejecting, keep the findings visible and continue to step 6.
6. **HUMAN GATE (hard stop)** — present the absolute `spec.md`, `plan.md`,
   `review.md` paths + a 5-line summary. Say exactly: "Spec and plan ready
   for your review. Say 'approved' to unlock the gauntlet." Do NOT proceed to
   implementation, do NOT write the guard's active marker, and do NOT write
   `<RUN_DIR>/approved` — the gauntlet records the approval (with spec/plan
   hashes) when it arms, so a resumed run in a later session can verify it.
