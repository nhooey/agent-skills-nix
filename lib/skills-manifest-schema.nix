# Offline JSON Schema 2020-12 validation helper for `.agents/skills.yaml`.
#
# Uses `pkgs.check-jsonschema --schemafile` against a local schema without a
# remote `$id`, so validation runs cleanly inside macOS `sandbox-exec` and Linux
# Nix build sandboxes with zero network access.
{
  schemaFile = ../schemas/skills.v1.schema.json;

  mkSkillsManifestCheck =
    {
      pkgs,
      name ? "skills-manifest-schema",
      manifestFile,
      schemaFile ? ../schemas/skills.v1.schema.json,
    }:
    pkgs.runCommand "${name}-check"
      {
        nativeBuildInputs = [ pkgs.check-jsonschema ];
      }
      ''
        set -euo pipefail
        check-jsonschema --schemafile ${schemaFile} ${manifestFile}
        touch "$out"
      '';
}
