{
  description = "my-skills: Agent skills packaged with agent-skills-nix";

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
      owner = "your-username";
      name = "agent-skills-your-username-my-skills-all";
    };
}
