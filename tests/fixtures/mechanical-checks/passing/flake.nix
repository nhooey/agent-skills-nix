{
  description = "passing-skill-repo: Fixture skill repository for mkSkillRepoFlake";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    agent-skills-nix = {
      url = "github:nhooey/agent-skills-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    {
      self,
      nixpkgs,
      agent-skills-nix,
    }:
    agent-skills-nix.lib.mkSkillRepoFlake {
      inherit self nixpkgs;
      owner = "acme";
      name = "agent-skills-acme-passing-all";
      extraFiles = [ "companion.md" ];
    };
}
