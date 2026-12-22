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

## Start pi from the project root

Under `bin/bpi`, only `$PWD` (plus caches, `~/.pi`, `~/.local/share` and
`~/dotfiles/config/agents`, so skills can be created from pi) is writable.
Start pi from the repository root: if you start it in a subdirectory, the repo's `.git/` stays read-only, so the gauntlet's
`git -C "$PROJECT_ROOT" add -A` cannot stage (so new, untracked files are
also missing from the review diff), and edits outside that subdirectory
fail. If staging fails with a read-only `.git/index` error, stop and tell
the human to restart pi from the repo root rather than working around it.

## End-of-session guard

Skills reach pi through a committed symlink: `~/.pi/agent/skills` →
`config/pi/skills` → `../agents/skills` (the CLI-neutral `config/agents/`).

Already active: `config/pi/extensions/harness-guard.ts` hooks
`agent_before_settle` (the final actionable boundary) and returns a visible
`custom_message` continuation with the remediation when `harness-guard.py`
exits 1 (the extension runs it as `python3 -I`). It runs only at the final settle boundary, so
retries/compaction/queued follow-ups are not treated as a finished run. No
setup needed when this repo's `config/pi` is symlinked to `~/.pi/agent`.

**Prerequisite:** verify that `~/.pi/agent/extensions/harness-guard.ts`
exists via the `config/pi` symlink; pi auto-discovers `extensions/*.ts` files
(no manifest entry needed). If missing, the guard will not fire at
end-of-session and stale sensor logs will go undetected. The extension
resolves its own real path and runs
`config/agents/harness/guard/harness-guard.py`; if that file is missing it
shows an error notice instead of failing silently.

Guard utility modes (used by the implementer and the human):
- `python3 -I harness-guard.py --stamp` — prints the `SRC-FT <mtime>` line
  the implementer appends to sensor-log.md at each checkpoint.
- `python3 -I harness-guard.py --abandon` — disarms an active run (removes
  the active marker and guard state). The human's escape hatch for a dropped
  run.
