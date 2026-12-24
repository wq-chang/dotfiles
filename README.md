# Dotfiles

Flake-based NixOS, nix-darwin, and Home Manager configuration built from a shared host inventory.

## Quick start

### WSL NixOS installation

1. Enable WSL and install NixOS by following the [NixOS-WSL](https://github.com/nix-community/NixOS-WSL) setup guide.
2. Download and run the bootstrap script from your home directory.

```bash
cd
curl https://raw.githubusercontent.com/wq-chang/dotfiles/refs/heads/master/scripts/wsl_init.sh -o wsl_init.sh
source wsl_init.sh
```

3. Restart NixOS from Windows Terminal so the username change takes effect.

```bash
wsl -t NixOS
wsl -d NixOS --user root exit
wsl -t NixOS
```

4. Move `dotfiles` into the home directory and clean up the default user directory.

```bash
curl -sSL https://raw.githubusercontent.com/wq-chang/dotfiles/refs/heads/master/scripts/wsl_post_init.sh | bash
```

5. Start using the WSL environment.

```bash
wsl
```

### Updating the WSL host

```bash
cd ~/dotfiles
nixos-rebuild switch --flake .#<host> --sudo
```

## Repository layout

| Path                                    | Purpose                                                                                                                                                                                                           |
| --------------------------------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `flake.nix`                             | Main entrypoint. Builds `nixosConfigurations`, `darwinConfigurations`, and `homeConfigurations` from `hosts/default.nix`, and passes shared special args such as `customPkgs`, `isHm`, `isNixOs`, and `isDarwin`. |
| `hosts/default.nix`                     | Host inventory with each machine's kind, system, state versions, and module paths.                                                                                                                                |
| `hosts/common/home.nix`                 | Shared Home Manager defaults.                                                                                                                                                                                     |
| `hosts/<host>/configuration.nix`        | System-only overrides for a host.                                                                                                                                                                                 |
| `hosts/<host>/home.nix`                 | Host-specific Home Manager configuration.                                                                                                                                                                         |
| `hosts/<host>/module-configuration.nix` | Module toggles shared by the host's system and Home Manager graphs.                                                                                                                                               |
| `modules/`                              | Reusable modules imported into both the system and Home Manager graphs.                                                                                                                                           |
| `packages/default.nix`                  | Auto-loads `packages/*.nix` into `customPkgs`.                                                                                                                                                                    |
| `overlays/default.nix`                  | Auto-loads overlay files from `overlays/*.nix` and passes `deps`/`depsLock` into them.                                                                                                                            |
| `lib/deps.nix`                          | Reads `deps-lock.json` and resolves `git`, `github-release`, `pypi`, and `npm` dependencies.                                                                                                                      |
| `bin/mdep`                              | Updates `deps-lock.json`. Also computes `npmDepsHash` from npm lockfiles for packages whose source is managed via deps.                                                                                           |
| `bin/bpi`                               | Bubblewrap sandbox wrapper for the pi coding agent: read-only rootfs, writable project dir/caches/`~/.pi`/`~/.local/share`/`config/agents`, secrets dirs masked.                                                  |
| `config/agents/`                        | CLI-neutral agent config: `skills/` (every skill, the only copy) and `harness/`. pi loads skills via `config/pi/skills → ../agents/skills`; Claude Code via `modules/claude.nix`.                                 |
| `config/agents/harness/`                | Spec → plan → gauntlet workflow with an end-of-session sensor guard. See [Agent harness](#agent-harness).                                                                                                         |
| `config/pi/`                            | pi-only config (settings, extensions, themes), symlinked to `~/.pi/agent` by `modules/pi.nix` (live edits).                                                                                                       |
| `modules/claude.nix`                    | `modules.claude.enable` links each shared skill into `~/.claude/skills/` (git-tracked skills only) and installs `python3` for the Stop hook; `installPackage = false` skips installing Claude Code.               |

## Common workflows

### Adding a new host

1. Add the host's user settings to the external `dotfilesConfigs` input so the key in `hosts/default.nix` resolves to a real config.
2. Create `hosts/<name>/configuration.nix`, `hosts/<name>/home.nix`, and `hosts/<name>/module-configuration.nix`.
3. Register the host in `hosts/default.nix`.

### Host examples

#### Linux / NixOS

```nix
{
  wsl = {
    kind = "nixos";
    system = "x86_64-linux";
    systemStateVersion = "24.05";
    homeStateVersion = "24.05";
    enableWsl = true;
    systemModule = ./laptop/configuration.nix;
    homeModule = ./laptop/home.nix;
    moduleConfig = ./laptop/module-configuration.nix;
  };
}
```

Apply it with:

```bash
nixos-rebuild switch --flake .#wsl --sudo
```

#### macOS / nix-darwin

```nix
{
  macbook = {
    kind = "darwin";
    system = "aarch64-darwin";
    homeStateVersion = "24.05";
    systemModule = ./macbook/configuration.nix;
    homeModule = ./macbook/home.nix;
    moduleConfig = ./macbook/module-configuration.nix;
  };
}
```

Apply it with:

```bash
darwin-rebuild switch --flake .#macbook
```

`flake.nix` exposes `darwinConfigurations` through `nix-darwin`, so Linux and macOS hosts follow the same inventory pattern.

## Packages, overlays, and dependencies

### `customPkgs` and overlays

```nix
{
  home.packages = [
    customPkgs.aws-local
  ];
}
```

- `customPkgs` is generated from `packages/*.nix`.
- `customPkgs` exposes hyphenated package names that match file names, for example `customPkgs.aws-local`.
- `flake.nix` wires `customPkgs` into module arguments separately from nixpkgs overlays.
- Overlay files in `overlays/*.nix` are auto-loaded into `pkgs`.
- Repo overlays use the signature `{ deps, depsLock, lib, ... }: final: prev: { ... }`.

### `mdep`

```bash
# Add a git dependency to deps-lock.json
mdep add <name> <repo-url> -t git -b <branch> -r <commit revision> -s <sparse checkout1> <sparse checkout2>

# Add a GitHub release dependency from the source archive
mdep add <name> <repo-url> -t github-release --tag <tag>

# Add a GitHub release dependency with a universal asset
mdep add my-tool https://github.com/owner/repo -t github-release \
  --asset-pattern 'universal=^my-tool-[0-9.]+\.tgz$'

# Add a PyPI dependency (uses the latest version when --version is omitted)
mdep add <name> <package-name> -t pypi --version <version>

# Add an npm dependency (uses the latest version when --version is omitted)
mdep add <name> <package-name> -t npm --version <version>

# Add a GitHub release dependency with npm lockfile tracking
mdep add my-tool https://github.com/owner/repo -t github-release \
  --npm-deps-lock-path packages/my-tool/package-lock.json

# Update dependencies in deps-lock.json (recomputes npmDepsHash for npm-tracked deps)
mdep update

# Update without recomputing npm deps hashes
mdep update --no-npm-deps
```

Asset-based `github-release` entries keep one dependency record and may store `assets.<system>` overrides and/or a shared `assets.universal` entry. Nix first selects `assets.<host.system>` and then falls back to `assets.universal`.

## Agent harness

`config/agents/harness/` is a two-phase workflow for features the human won't review line by line, usable from pi and Claude Code. Full flow: [`config/agents/harness/HARNESS-FLOW.md`](config/agents/harness/HARNESS-FLOW.md).

1. **`harness-spec` skill**: writes a spec and TDD plan, has a fresh-context reviewer check them, and stops at a human gate ("approved").
2. **`harness-gauntlet` skill**: implements the plan task by task with sensor checkpoints (typecheck → lint → test), acceptance tests, mutation testing, and an independent code review, then writes a GREEN/RED `report.md`. On GREEN the implementation is left **staged**; agents never commit, the human does.

Things to know:

- **Sensors** are declared per project in `AGENTS.md` (`## Sensors`) or `harness.yaml`; format in `config/agents/harness/sensors.md`.
- **All agent artifacts live outside the project**, in one store with a slot per repo: `${XDG_DATA_HOME:-~/.local/share}/agent-artifacts/<repo-root-path>/` holds `harness/` (`active`, `.guard-state`, `runs/<slug>/`), `designs/` (brainstorming) and `plans/` (planning). Nothing is written into the repo; the store is local to the machine.
- **A fresh run needs a clean tree** and an existing commit. Approval is recorded with spec/plan hashes, so a crashed run can resume in a later session.
- **The guard** (`config/agents/harness/guard/harness-guard.py`, Python 3.9+ stdlib-only, run as `python3 -I`; `modules/pi.nix` and `modules/claude.nix` install `python3` unless `modules.python` provides it) blocks the agent from finishing while sources are newer than the run's sensor log. pi runs it via `config/pi/extensions/harness-guard.ts`; Claude Code via a Stop hook (see `config/agents/harness/adapters/claude.md`, which also covers linking the skills and the sandbox `allowWrite` entry Claude needs). Disarm a dropped run with `python3 -I ~/dotfiles/config/agents/harness/guard/harness-guard.py --abandon` from the project's repo root.
- **Start pi from the repo root** under `bin/bpi`, otherwise `.git/` is read-only and the gauntlet can't stage.

## Command reference

| Command                                                            | Purpose                                                                                         |
| ------------------------------------------------------------------ | ----------------------------------------------------------------------------------------------- |
| `nix flake check --no-build --quiet`                               | Validate the flake without building.                                                            |
| `nix build .#nixosConfigurations.wsl.config.system.build.toplevel` | Build the WSL NixOS system closure.                                                             |
| `nix eval .#darwinConfigurations`                                  | Inspect available nix-darwin outputs without building.                                          |
| `nix build .#darwinConfigurations.<host>.activationPackage`        | Build a darwin activation package without applying it.                                          |
| `home-manager build --flake .#wsl`                                 | Build the WSL Home Manager profile.                                                             |
| `mdep update`                                                      | Refresh and re-lock `deps-lock.json` (includes npmDepsHash recomputation for npm-tracked deps). |
| `mdep update --no-npm-deps`                                        | Refresh source hashes only; skip npmDepsHash recomputation.                                     |
| `upcmp`                                                            | Parse man pages and convert them to zsh completions.                                            |
| `python3 -I config/agents/harness/guard/test_harness_guard.py`     | Run the harness guard's fixture tests (stdlib `unittest`; isolated temp repos and XDG dir).     |
