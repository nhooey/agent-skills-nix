# Startup token budget check (`skill-budget-check`) and its Nix check builder
# (`mkBudgetCheck`). Measures startup customization tokens for installed
# skills (`name` + `description` frontmatter), optional workspace rule files
# (`AGENTS.md`, `CLAUDE.md`, `.agents/rules/`), and a configurable reserve for
# eager MCP tool schemas.
let
  mkProgram =
    { pkgs }:
    pkgs.writeShellApplication {
      name = "skill-budget-check";
      runtimeInputs = [
        pkgs.coreutils
        pkgs.findutils
        pkgs.jq
        pkgs.yq-go
      ];
      meta = {
        description = "Estimate startup customization token budget for skills, workspace rules, and MCP reserve.";
        mainProgram = "skill-budget-check";
      };
      text = builtins.readFile ./bash/skill-budget-check.sh;
    };

  # Pure Nix check builder over a skill set (single skill drv, skills env drv,
  # list of skill drvs, or path to a skills folder) plus optional workspace
  # rule files. Fails the build when skills + rules exceed the effective
  # ceiling (`ceiling`, or `budget - mcpReserve`).
  mkBudgetCheck =
    {
      pkgs,
      name ? "skill-budget",
      skills,
      workspaceDir ? null,
      rulesFiles ? [ ],
      budget ? 20000,
      mcpReserve ? 8000,
      ceiling ? null,
      maxSkillLines ? 0,
      maxSkillTokens ? 0,
      bytesPerToken ? 4,
    }:
    let
      inherit (pkgs) lib;
      program = mkProgram { inherit pkgs; };
      skillsList = if builtins.isList skills then skills else [ skills ];
      skillsArgs = lib.concatMapStringsSep " " (
        s: "--skills-dir ${lib.escapeShellArg "${s}"}"
      ) skillsList;
      workspaceArg = lib.optionalString (
        workspaceDir != null
      ) "--workspace-dir ${lib.escapeShellArg "${workspaceDir}"}";
      rulesArgs = lib.concatMapStringsSep " " (f: "--rules-file ${lib.escapeShellArg "${f}"}") rulesFiles;
      ceilingArg = lib.optionalString (ceiling != null) "--ceiling ${toString ceiling}";
      maxLinesArg = lib.optionalString (maxSkillLines > 0) "--max-skill-lines ${toString maxSkillLines}";
      maxTokensArg = lib.optionalString (
        maxSkillTokens > 0
      ) "--max-skill-tokens ${toString maxSkillTokens}";
    in
    pkgs.runCommand "${name}-check" { } ''
      ${lib.getExe program} \
        ${skillsArgs} \
        ${workspaceArg} \
        ${rulesArgs} \
        --budget ${toString budget} \
        --mcp-reserve ${toString mcpReserve} \
        ${ceilingArg} \
        ${maxLinesArg} \
        ${maxTokensArg} \
        --bytes-per-token ${toString bytesPerToken} \
        >"$out"
    '';
in
{
  inherit mkProgram mkBudgetCheck;
}
