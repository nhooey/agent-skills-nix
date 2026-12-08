# Flake lock deduplication check (`skill-lock-check`) and its Nix check builder
# (`mkSkillLockCheck`). Verifies that a `flake.lock` contains no duplicate
# skill repository nodes (numeric-suffix node names like
# `coding-agent-skills_2`, or multiple nodes resolving to the same skill
# repository `owner/repo`).
let
  mkProgram =
    { pkgs }:
    pkgs.writeShellApplication {
      name = "skill-lock-check";
      runtimeInputs = [
        pkgs.jq
      ];
      meta = {
        description = "Check a flake.lock for duplicate skill repository nodes.";
        mainProgram = "skill-lock-check";
      };
      text = builtins.readFile ./bash/skill-lock-check.sh;
    };

  # Pure Nix check builder over a `flake.lock` path. Fails the build when the
  # lock file contains duplicate skill repository nodes.
  mkSkillLockCheck =
    {
      pkgs,
      name ? "skill-lock",
      lockFile,
    }:
    let
      inherit (pkgs) lib;
      program = mkProgram { inherit pkgs; };
    in
    pkgs.runCommand "${name}-check" { } ''
      ${lib.getExe program} ${lib.escapeShellArg "${lockFile}"} >"$out"
    '';
in
{
  inherit mkProgram mkSkillLockCheck;
}
