# Plan Writer

You are writing `plan.md` from an approved-in-draft `spec.md`. Paths like
`<HARNESS_DIR>` and `<RUN_DIR>` resolve to absolute paths per the invoking
skill's Paths section.

## Required structure

## Architecture

2-5 sentences: approach and key decisions, referencing the project's existing
patterns (read the codebase first — follow its conventions).

## Tasks

Ordered, bite-sized tasks (TDD: failing test → implementation → green).
Group tasks into slices; at the end of each slice, the acceptance-test stage
converts that slice's ACs into acceptance tests.

Format per task:

### Task N: <name>

- Covers: AC<n> (list every AC this task advances)
- Slice: <slice name>
- Steps: red → green → refactor, in the project's existing test runner

## AC coverage table

| AC | Task(s) | Slice |

Every AC1..ACn from spec.md must appear. An AC with no task = plan is invalid.

## Sensor checkpoints

Restate the timing contract (from the sensor block in the project's AGENTS.md
or harness.yaml; format: `<HARNESS_DIR>/sensors.md`):

- After EVERY task: typecheck → lint → test (in that order); log each run to
  `<RUN_DIR>/sensor-log.md`
- After each slice's implementation tasks: coverage vs threshold; the
  acceptance-test stage writes and runs acceptance tests for the slice's ACs
- At the end: full sweep incl. mutation (incremental, changed files)

## Rules

- Tasks are sequential — one at a time, no parallelism.
- Follow the project's existing test conventions; do not introduce new test
  frameworks or new dependencies to satisfy this plan.
