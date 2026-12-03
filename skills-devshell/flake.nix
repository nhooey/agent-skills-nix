{
  description = "agent-skills-nix dev-shell skill set — an isolated sub-flake invoked at RUNTIME by the root devShell, never a root input. The skill source (agent-skills-nixpkgs' skill-packaging combination) lives only in THIS flake's lock, so the root agent-skills-nix stays a leaf with zero skill inputs and transitive consumers never drag the skill mesh in.";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    systems.url = "github:nix-systems/default";

    # The builder lib = the PARENT working tree (`path:..`), so the combiner
    # dogfoods this repo's in-progress lib while you hack on it. A *consumer's*
    # own skills-devshell/ would instead point this at
    # `github:nhooey/agent-skills-nix`.
    agent-skills-nix.url = "path:..";

    # agent-skills-nixpkgs' per-family combinations, surfaced through their own subdir
    # flake so each stays re-composable as a source.
    agent-skills-nixpkgs-combinations = {
      url = "github:nhooey/agent-skills-nixpkgs?dir=sources/combinations";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  # One `mkDevshellSkillsFlake` call: the dev shell's whole skill set,
  # surfaced as runnable apps (reconcile / purge / …). This repository is in
  # the skill-packaging family, and its combination is the whole set: the
  # family shares every language and tool used here (Nix, shell, bats).
  outputs =
    {
      nixpkgs,
      agent-skills-nix,
      agent-skills-nixpkgs-combinations,
      ...
    }@inputs:
    agent-skills-nix.lib.mkDevshellSkillsFlake {
      inherit nixpkgs;
      systems = import inputs.systems;
      # envName is omitted: the default `agent-skills-${name}` already yields
      # `agent-skills-agent-skills-nix-devshell`, dogfooding the lib default.
      name = "agent-skills-nix-devshell";
      packagePrefix = "agent-skill-";
      sources = [
        { source = agent-skills-nixpkgs-combinations.combinations.skill-packaging; }
      ];
    };
}
