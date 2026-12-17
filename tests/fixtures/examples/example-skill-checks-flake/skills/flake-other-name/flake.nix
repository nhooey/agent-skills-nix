# A fixture skill's own flake, read by the skill-flake rule of the shared
# skill checks; never built. It names another skill.
{
  outputs =
    { nixpkgs, agent-skills-nix, ... }:
    agent-skills-nix.lib.mkSkillFlake {
      inherit nixpkgs;
      skillName = "another-name";
      src = ./.;
    };
}
