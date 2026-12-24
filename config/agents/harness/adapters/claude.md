# Adapter: Claude Code

## Install (user-level)

1. **Link the skills.** Every skill lives once, in
   `$HOME/dotfiles/config/agents/skills/`. Claude Code loads personal skills
   from `~/.claude/skills/<name>/` and follows a symlinked `<name>` entry to
   its target, so link each skill folder there (one link per skill, not the
   whole directory: Claude Code downloads claude.ai-synced skills into
   `~/.claude/skills/synced/`, which must not land in the repo).
   - **First, clear the way.** Delete or move any real folder in
     `~/.claude/skills/` that has the same name as a dotfiles skill (e.g. an
     old copy of `grilling`). Home Manager refuses to replace it ("file is in
     the way"), and `ln -sfn` would create the link *inside* it, leaving
     Claude Code loading the old copy. When moving a host from hand-made
     links to the Nix module, delete those links too: Home Manager also
     refuses to replace links it did not create.
   - **Nix hosts:** set `modules.claude.enable = true` (`modules/claude.nix`).
     It creates one link per skill directory on every switch
     (`nixos-rebuild switch` / `darwin-rebuild switch` where Home Manager is a
     system module, else `home-manager switch`). It also installs `python3`
     for the Stop hook unless `modules.python` is on. The skill list comes
     from the flake's copy of the repo, which only contains git-tracked
     files, so `git add` a new skill before switching. Set
     `modules.claude.installPackage = false` where Claude Code itself is
     installed another way (e.g. a vendor-managed CLI); the skill links are
     still created.
   - **Hosts without Nix:** link by hand, once per new skill. The loop skips
     (and names) any real folder still in the way:

     ```bash
     DOT="$HOME/dotfiles"   # wherever this repo is checked out
     mkdir -p ~/.claude/skills
     for d in "$DOT"/config/agents/skills/*/; do
       dest=~/.claude/skills/"$(basename "$d")"
       if [ -e "$dest" ] && [ ! -L "$dest" ]; then
         echo "skipped: $dest is a real folder; move it away and re-run" >&2
         continue
       fi
       ln -sfn "${d%/}" "$dest"
     done
     ```

     Make sure `python3` is on `PATH` (the Stop hook runs it).
   - The harness skills find their prompts through these links:
     `HARNESS_DIR` is resolved with `cd -P`/`pwd -P`, so
     `~/.claude/skills/harness-gauntlet/../..` lands on `config/agents/`, not
     `~/.claude/`.
2. **Merge `claude-settings.snippet.json` into `~/.claude/settings.json`**
   (adjust the command path if the repo is not at `~/dotfiles`; keep the
   `python3 -I` invocation). Use the user file rather than a project one:
   the `sandbox.filesystem.allowWrite` entry is about your home directory,
   and when an admin requires the sandbox, Claude Code can ignore sandbox
   entries from project/local settings. This is a manual, one-time merge on
   purpose: Claude Code writes to `~/.claude/settings.json` itself (e.g.
   `/model` saving a default), so `modules/claude.nix` does not manage it.
3. **Sandbox write access.** All agent artifacts (harness runs, designs,
   plans) live outside the project under `~/.local/share/agent-artifacts/`
   (see `HARNESS-FLOW.md` → Storage and paths). Claude Code's Bash sandbox
   only allows writes to the working directory and temp dirs by default, so
   without the snippet's
   `"sandbox": { "filesystem": { "allowWrite": ["~/.local/share/agent-artifacts"] } }`
   entry, the skills fail to create `RUN_DIR`, write the active marker,
   append to `sensor-log.md`, or save designs/plans. (`bin/bpi` needs nothing
   extra: it already mounts `~/.local/share` writable.)
   - If you set `XDG_DATA_HOME`, use `<XDG_DATA_HOME>/agent-artifacts` instead.
   - Create the directory once, outside Claude, before the first run
     (`mkdir -p ~/.local/share/agent-artifacts`), so the sandboxed
     `mkdir -p` never has to create anything above the allowed path
     (`~/.local/share` itself may not exist yet).
   - Lists merge across settings files, so this adds to any existing
     `allowWrite` entries rather than replacing them.
   - The Stop hook itself runs outside the sandbox and needs no entry.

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

The Stop hook runs `python3 -I harness-guard.py --claude`. It drains hook JSON from
stdin once at startup on every exit path. It deliberately ignores
`stop_hook_active` and instead relies on its own `.guard-state` loop budget:
it blocks the first two consecutive stale settles, then allows stop on the
third (keyed to unchanged source mtime). When stale, the script exits 2 and
its stderr is fed back to Claude as the reason it cannot stop.

The implementer appends `python3 -I harness-guard.py --stamp` output to
sensor-log.md at each checkpoint; the human can disarm a dropped run with
`python3 -I harness-guard.py --abandon` (removes active marker + guard state).
