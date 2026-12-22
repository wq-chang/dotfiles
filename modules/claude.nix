{
  config,
  isHm,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.modules.claude;

  # Shared, CLI-neutral skills (also loaded by pi via config/pi/skills).
  # readDir runs on the flake's copy of the repo, so the set of links is
  # re-derived on every switch. That copy holds only git-tracked files: a new
  # skill directory gets linked on the first switch after it is `git add`ed.
  skillsSrc = ../config/agents/skills;
  skillsLive = "${config.home.homeDirectory}/dotfiles/config/agents/skills";
  # Only real skills: directories with a SKILL.md, skipping dot-dirs (tool
  # state such as .claude/ that a CLI may drop into a working directory).
  skillNames = builtins.attrNames (
    lib.filterAttrs (
      name: type:
      type == "directory"
      && !lib.hasPrefix "." name
      && builtins.pathExists (skillsSrc + "/${name}/SKILL.md")
    ) (builtins.readDir skillsSrc)
  );

  homeConfig = {
    home.packages =
      lib.optional cfg.installPackage pkgs.claude-code
      # The harness Stop hook (claude-settings.snippet.json) runs the guard as
      # `python3 -I`; without python3 on PATH it fails open. modules.python
      # already provides python3 (withPackages); a second one would collide.
      ++ lib.optional (!config.modules.python.enable) pkgs.python3;

    # One link per skill (~/.claude/skills/<name> → config/agents/skills/<name>),
    # not a link of the whole directory: Claude Code downloads claude.ai-synced
    # skills into ~/.claude/skills/synced/, which must not land in this repo.
    # mkOutOfStoreSymlink keeps edits live, like modules/pi.nix.
    #
    # ~/.claude/settings.json is deliberately NOT managed here: Claude Code
    # writes to it itself (e.g. /model saving a default). Merge the harness
    # Stop hook + sandbox entry by hand from
    # config/agents/harness/adapters/claude-settings.snippet.json.
    home.file = lib.listToAttrs (
      map (
        name:
        lib.nameValuePair ".claude/skills/${name}" {
          source = config.lib.file.mkOutOfStoreSymlink "${skillsLive}/${name}";
        }
      ) skillNames
    );
  };
in
{
  options = {
    modules.claude = {
      enable = lib.mkOption {
        type = lib.types.bool;
        default = false;
        description = ''
          Whether to enable the Claude Code module: link every skill in
          config/agents/skills into ~/.claude/skills, and (unless
          installPackage is false) install Claude Code.
        '';
      };
      installPackage = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = ''
          Whether to install Claude Code (pkgs.claude-code) from nixpkgs. Set
          to false on hosts where Claude Code is installed and updated by
          another tool (e.g. an organisation-managed CLI); the skill links are
          still created.
        '';
      };
    };
  };

  config = lib.mkIf cfg.enable (if isHm then homeConfig else { });
}
