# Agent context: global instructions and skills for coding agents
# (Claude Code, Codex, OpenCode, Pi), from ~/.dotfiles/agents.
#
# Files are linked out of the store to the live checkout, so edits apply
# without a rebuild and agents can propose changes with plain git diffs.
# A new skill directory needs one rebuild to be linked.
#
# Each skill is linked on its own: ~/.claude/skills and ~/.agents/skills
# also hold skills installed by other tools (`npx skills`, Claude sync).
# Codex, OpenCode and Pi read ~/.agents/skills; Claude reads ~/.claude/skills.
# Template B2: HM-only
{ self, ... }:
{
  flake.nixosModules.agentContext =
    { ... }:
    {
      home-manager.sharedModules = [ self.homeModules.agentContext ];
    };

  flake.homeModules.agentContext =
    { config, lib, ... }:
    let
      live = path: config.lib.file.mkOutOfStoreSymlink "${config.home.homeDirectory}/.dotfiles/agents/${path}";
      instructions = live "AGENTS.md";
      skills = builtins.attrNames (
        lib.filterAttrs (_: type: type == "directory") (builtins.readDir ../../../agents/skills)
      );
      linkSkills = dir: lib.genAttrs (map (name: "${dir}/${name}") skills) (
        target: { source = live "skills/${baseNameOf target}"; }
      );
    in
    {
      home.file =
        {
          ".claude/CLAUDE.md".source = instructions;
          ".codex/AGENTS.md".source = instructions;
          ".config/opencode/AGENTS.md".source = instructions;
          ".pi/agent/AGENTS.md".source = instructions;
        }
        // linkSkills ".claude/skills"
        // linkSkills ".agents/skills";
    };
}
