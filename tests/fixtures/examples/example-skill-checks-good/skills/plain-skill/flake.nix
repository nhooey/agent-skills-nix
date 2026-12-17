# A fixture skill's own flake, read by the skill-flake rule of the shared
# skill checks; never built.
{
  description = "plain-skill: a fixture of the shared skill checks";

  inputs.agent-skills-nix.url = "github:nhooey/agent-skills-nix";

  outputs =
    { nixpkgs, agent-skills-nix, ... }:
    agent-skills-nix.lib.mkSkillFlake {
      inherit nixpkgs;
      source = import ../../source.nix;
      skillName = "plain-skill";
      src = ./.;
    };
}
