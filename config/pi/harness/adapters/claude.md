# Adapter: Claude Code

## Install (per project or user-level)

1. Copy the skill bodies into commands:
   - `skills/harness-spec/SKILL.md` → `.claude/commands/harness-spec.md`
   - `skills/harness-gauntlet/SKILL.md` → `.claude/commands/harness-gauntlet.md`
     Copy the `harness/` directory next to them (for example
     `.claude/harness/`) and, in both copied skill files, replace the
     `HARNESS_DIR` bullet's formula with the absolute path to that directory
     (for example `/path/to/repo/.claude/harness`). The other path bullets
     resolve from the project root and XDG data dir.
2. Merge `claude-settings.snippet.json` into `.claude/settings.json`
   (project) or `~/.claude/settings.json` (user), adjusting the command path
   to where `harness-guard.sh` lives.

## Spawning a fresh-context reviewer

Use the **Agent tool** with a self-contained prompt that includes all
necessary context. The Agent tool spawns a subagent with NO access to the
parent conversation — that is the context isolation. Resolve every prompt,
artifact, project-root, and diff-file path to absolute before embedding it;
instruct the reviewer that it is read-only, must read the supplied
`review-diff.patch`, and must not run shell or git commands. If your Claude
setup supports tool restrictions, enforce that on the Agent. Never pass
relative paths.

## End-of-session guard

The Stop hook runs `harness-guard.sh --claude`. It drains hook JSON from
stdin once at startup on every exit path. It deliberately ignores
`stop_hook_active` and instead relies on its own `.guard-state` loop budget:
it blocks the first two consecutive stale settles, then allows stop on the
third (keyed to unchanged source mtime). When stale, the script exits 2 and
its stderr is fed back to Claude as the reason it cannot stop.

The implementer appends `harness-guard.sh --stamp` output to sensor-log.md at
each checkpoint; the human can disarm a dropped run with
`harness-guard.sh --abandon` (removes active marker + guard state).
