# Adapter: pi

## Spawning a fresh-context reviewer

Use the `subagent` tool with the bundled read-only `reviewer` agent and a
fresh context:

subagent({
  agent: "reviewer",
  task: "<review task text with absolute paths>",
  cwd: "<ABS_PROJECT_ROOT>",
  async: false,
  options: { context: "fresh" },
})

Pass `async: false` so the subagent returns the verdict synchronously for the
review loop. Review independence comes from context isolation — never review
in the implementer's context. The bundled `reviewer` agent has no shell/git
access: the orchestrator must generate `$RUN_DIR/review-diff.patch` and
`$RUN_DIR/review-files.txt` each round and pass absolute paths for all
prompts and artifacts. Never ask the reviewer to run `git diff`.

## End-of-session guard

Already active: `config/pi/extensions/harness-guard.ts` hooks
`agent_before_settle` (the final actionable boundary) and returns a visible
`custom_message` continuation with the remediation when `harness-guard.sh`
exits 1. It runs only at the final settle boundary, so
retries/compaction/queued follow-ups are not treated as a finished run. No
setup needed when this repo's `config/pi` is symlinked to `~/.pi/agent`.

**Prerequisite:** verify that `~/.pi/agent/extensions/harness-guard.ts`
exists via the `config/pi` symlink; pi auto-discovers `extensions/*.ts` files
(no manifest entry needed). If missing, the guard will not fire at
end-of-session and stale sensor logs will go undetected.

Guard utility modes (used by the implementer and the human):
- `harness-guard.sh --stamp` — prints the `SRC-FT <mtime>` line the
  implementer appends to sensor-log.md at each checkpoint.
- `harness-guard.sh --abandon` — disarms an active run (removes the active
  marker and guard state). The human's escape hatch for a dropped run.
