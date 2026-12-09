# Per-repo dev-shell skill set, scaffolded by `nix run <upstream>#init`.
#
# WHY this sub-flake exists separately from your root flake.nix: flake
# `inputs` must be static literals the evaluator reads BEFORE `outputs`
# runs, so the skill-source inputs below cannot be factored into a library
# the way the rest of the wiring is. Keeping them in their OWN sub-flake
# (with its OWN lock) means your root flake's input graph stays a clean
# leaf — transitive consumers of your repo never drag the skill mesh in.
# The root devShell invokes the apps below at RUNTIME by path, never as an
# input (see the root `flake.nix` wiring printed by `init`).
#
# TODO, two steps to finish wiring this up:
#   1. Fill in `sources` below with the combinations or skill sets from
#      `agent-skills-nixpkgs` that you want in this dev shell. Each entry is
#      `{ source = <flake>; }` (optionally with `skills`, `pack`, or `prefix`
#      — see mkDevshellSkillsFlake docs).
#   2. Run `nix flake lock ./skills-devshell` to pin the inputs.
#
# All skill repositories flow through one root `agent-skills-nixpkgs` input
# with `agent-skills-nix` following it, and `lockFile = ./flake.lock` wires
# `checks.<system>.skill-lock` to reject duplicate skill repository nodes.
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    systems.url = "github:nix-systems/default";

    agent-skills-nixpkgs = {
      url = "github:nhooey/agent-skills-nixpkgs";
      inputs.nixpkgs.follows = "nixpkgs";
    };

    agent-skills-nix.follows = "agent-skills-nixpkgs/agent-skills-nix";
  };

  outputs =
    {
      nixpkgs,
      agent-skills-nixpkgs,
      agent-skills-nix,
      ...
    }@inputs:
    agent-skills-nix.lib.mkDevshellSkillsFlake {
      inherit nixpkgs;
      systems = import inputs.systems;
      name = "@NAME@-devshell";
      lockFile = ./flake.lock;
      sources = [
        # TODO: list your skill sources here, e.g.:
        #   { source = agent-skills-nixpkgs.combinations.skill-packaging; }
      ];
    };
}
