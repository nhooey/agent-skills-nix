# agent-skills-nix

A Nix flake library for packaging [agent-skill][skills] directories into Nix derivations, composing skill bundles, checking skill repositories, and reconciling project-local skills from `.agents/skills.yaml`:

- **`lib.mkSkillFlake`** — turn a single skill directory into a flake package.
- **`lib.mkAllSkillsFlake`** — turn a directory of skills into a multi-skill package set (`packages` + `bySkillName`).
- **`lib.mkSkillsEnv` / `lib.mkAggregateSkillsFlake` / `lib.mkCombination`** — compose curated bundles and marketplace package sets.
- **`flakeModules.skillChecks`** — shared `skill-layout`, `skill-description`, and `skill-lint` flake checks.
- **`homeManagerModules.skills-catalog`** — pre-built skill catalog + zero-Nix-eval direnv hook powered by `agent-skills-catalog-reconcile`.
- **`homeManagerModules.default` / `darwinModules.default`** — Home Manager and nix-darwin activation modules for personal-scope skills.

The canonical multi-skill consumer is [`nhooey/nix-skills`][nix-skills].

[skills]: https://www.anthropic.com/engineering/agent-skills
[nix-skills]: https://github.com/nhooey/nix-skills
[nix-systems]: https://github.com/nix-systems/default

## Single-skill: `mkSkillFlake`

A per-skill `flake.nix` is ten lines:

```nix
# skills/my-skill/flake.nix
{
  description = "my-skill: Claude Code skill for X";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    agent-skills-nix = {
      url = "github:nhooey/agent-skills-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
  outputs = { nixpkgs, agent-skills-nix, ... }:
    agent-skills-nix.lib.mkSkillFlake {
      inherit nixpkgs;
      skillName = "my-skill";
      src = ./.;
    };
}
```

That gives you, for each system in `defaultSystems` (the [`nix-systems/default`][nix-systems] set minus `x86_64-darwin`, dropped by Nixpkgs 26.11):

```sh
nix run .#preview   -- --scope=personal              # preview at $HOME/.claude/skills/
nix run .#install   -- --scope=personal              # install at $HOME/.claude/skills/
nix run .#install   -- --scope=project               # install at <repo-root>/.agents/skills/
nix run .#install   -- --scope=custom --root=/tmp/x  # install at the named path
nix run .#install   -- --scope=personal --profile    # via `nix profile install`
nix run .#uninstall -- --scope=personal              # remove the skill
nix run .#reap      -- --scope=personal              # remove broken managed entries
nix run .#check     -- --scope=personal              # report links without this target's GC root
nix run .#purge     -- --scope=personal              # remove ALL this lineage's skills (teardown)
nix build .#my-skill                                 # produce $out/share/agent-skills/my-skill/
```

`--scope` is **required** on every install/uninstall/reap/purge/reconcile/preview invocation — there is no implicit default.
See [Install scope](#install-scope) for the resolver semantics.

### `mkSkillFlake` API

```nix
agent-skills-nix.lib.mkSkillFlake {
  nixpkgs        = <flake input>;
  skillName      = "my-skill";
  src            = ./.;
  # optional:
  systems        = import systems;  # default: the `nix-systems/default` input; override per "Overriding the target systems"
  description    = "Claude Code skill: my-skill";
  version        = "0.1.0";
  extraDirs      = [ ];           # ship additional top-level dirs alongside SKILL.md/references/scripts
  extraFiles     = [ ];           # ship additional top-level files (shell globs evaluated in `src`)
  scriptInputs   = pkgs: [ ];     # tools the scripts/ executables find on PATH (see "Build behavior")
  checkFragments = null;          # optional check-fragments.yaml catalog attached to passthru.checkFragments
  agent          = "claude-code"; # selects an agent profile (see "Targeting other agents")
  # rename (optional) — see "Renaming & name collisions" below:
  renameFn       = ctx: ctx.name;            # identity (no rename)
  source         = null;                     # skill's origin repo, for ctx.source.* / namespaceFn
  namespaceFn    = ctx: ctx.source.owner;    # owner segment in the package key
  packagePrefix  = null;                     # category prefix, default "agent-skill-"
  packageName    = null;                     # defaults to "<packagePrefix><namespace>-<effectiveName>"
}
```

| Param         | Required | Default                                                              | Meaning |
|---------------|----------|----------------------------------------------------------------------|---------|
| `nixpkgs`     | yes      | —                                                                    | The consumer's `nixpkgs` flake input. Passed in so the consumer controls pinning. |
| `skillName`   | yes      | —                                                                    | String. The skill's name (e.g. `"nix-flakes"`), before any `renameFn`. The installed `SKILL.md` frontmatter `name:` is **normalized** to the effective name at build time. |
| `src`         | yes      | —                                                                    | Path to the skill directory (typically `./.` from the per-skill `flake.nix`). |
| `systems`     | no       | `defaultSystems` — the [`nix-systems/default`][nix-systems] input minus `x86_64-darwin` | Systems to build for. Override the `systems` input or pass an explicit list — see [Overriding the target systems](#overriding-the-target-systems). |
| `description` | no       | `"Claude Code skill: ${skillName}"`                                  | `meta.description` on the skill derivation. |
| `version`     | no       | `"0.1.0"`                                                            | Skill package version. |
| `extraDirs`   | no       | `[ ]`                                                                | Additional top-level directories from `src` to ship into the install. Use for upstream skills with non-standard layouts. Missing dirs are silently ignored. |
| `extraFiles`  | no       | `[ ]`                                                                | Additional top-level files from `src` to ship at the install root. Each entry is a shell glob evaluated in `src` (nullglob: no-match silently dropped; directory matches are skipped). |
| `scriptInputs` | no      | `pkgs: [ ]`                                                          | Function from the system's `pkgs` to the packages the skill's scripts run, such as `pkgs: [ pkgs.babashka ]`. Each executable directly in `scripts/` finds their `bin/` on PATH; see [Build behavior](#build-behavior). |
| `checkFragments` | no    | `null`                                                               | Optional `check-fragments.yaml` catalog (path, derivation, non-empty string, path-like attrset, or `pkgs -> ...` function) attached to `passthru.checkFragments` so `norma.catalogs = [ mySkillPkg ];` resolves directly. Omitted from `passthru` when `null`. |
| `agent`       | no       | `"claude-code"`                                                      | Which agent's filesystem layout to target. See [Targeting other agents](#targeting-other-agents). Throws at eval if the name isn't a known profile. |
| `renameFn`    | no       | `ctx: ctx.name`                                                      | Formula deriving the effective name from a context attrset. See [Renaming & name collisions](#renaming--avoiding-claude-code-name-collisions). |
| `source`      | no       | `null`                                                               | The skill's origin repo, supplied from your flake `self` (+ owner/repo). The default `namespaceFn` reads `ctx.source.owner` from it; also feeds `renameFn`'s `ctx.source.*`. |
| `namespaceFn` | no       | `ctx: ctx.source.owner`                                             | Owner segment spliced into the package key. A non-empty string → `<packagePrefix><segment>-<effectiveName>`; `""` omits it; `null` (default with no derivable owner) is a hard eval error. Touches only the key, not the installed name. |
| `packagePrefix` | no     | `null` → `"agent-skill-"`                                           | Category prefix on the package key, before the namespace segment. |
| `packageName` | no       | `null` → `"<packagePrefix><namespace>-<effectiveName>"`             | Override the `packages.<system>.<key>` attribute name (wins over `packagePrefix`/`namespaceFn`). |

Returns an attrset suitable for use as a flake's `outputs`:

```nix
{
  packages = forAllSystems (system: {
    default       = <skill derivation>;
    ${skillName}  = <skill derivation>;
  });
  apps = forAllSystems (system: {
    default   = { type = "app"; program = "<preview>"; };
    install   = { type = "app"; program = "<install>"; };
    uninstall = { type = "app"; program = "<uninstall>"; };
    preview   = { type = "app"; program = "<preview>"; };
    reap      = { type = "app"; program = "<reap>"; };
    purge     = { type = "app"; program = "<purge>"; };
  });
}
```

### Overriding the target systems

By default every builder fans out over the [`nix-systems/default`][nix-systems] set minus `x86_64-darwin` (dropped by Nixpkgs 26.11) — the library never hardcodes a platform list.
Retarget it without forking by pointing agent-skills-nix's `systems` input at your own:

```nix
inputs = {
  systems.url = "github:nix-systems/x86_64-linux";   # or any nix-systems fork / subset
  agent-skills-nix = {
    url = "github:nhooey/agent-skills-nix";
    inputs.nixpkgs.follows = "nixpkgs";
    inputs.systems.follows = "systems";              # agent-skills-nix tracks your set
  };
};
```

Or pass `systems` directly at the call site — `import systems` from your own input, or an explicit list:

```nix
agent-skills-nix.lib.mkSkillFlake {
  inherit nixpkgs;
  systems   = import systems;   # your own nix-systems input (a list literal also works)
  skillName = "my-skill";
  src       = ./.;
}
```

## Multi-skill: `mkAllSkillsFlake`

If you have a directory of skills (one subdirectory per skill, each with a `SKILL.md`), `mkAllSkillsFlake` builds a single flake that exposes them all.
The top-level repo flake stays ~10 lines:

```nix
# repo-root/flake.nix
{
  description = "nix-skills: Claude Code skills marketplace";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    agent-skills-nix = {
      url = "github:nhooey/agent-skills-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };
  outputs = { nixpkgs, agent-skills-nix, ... }:
    agent-skills-nix.lib.mkAllSkillsFlake {
      inherit nixpkgs;
      skillsDir = ./skills;
    };
}
```

It auto-discovers every subdirectory of `skillsDir` that contains a `SKILL.md`, builds each as its own skill derivation, and exposes:

```sh
nix run .#install -- --scope=personal                   # all skills, personal scope
nix run .#install -- --scope=project nix-flakes git-ssh # subset by name, project scope
nix run .#install -- --scope=personal --profile         # via nix profile
nix run .#uninstall -- --scope=personal <name>...       # remove one or more
nix run .#reap      -- --scope=personal                 # remove broken managed entries
nix run .#check     -- --scope=personal                 # report links without this target's GC root
nix run .#reconcile -- --scope=personal                 # install declared set, sweep strays
nix build .#all                                         # symlinkJoin'd derivation for all skills
nix build .#<skill-name>                                # single skill derivation
```

The aggregate installer creates one symlink and one GC root per skill, using exactly the same machinery as the single-skill installer.

### `mkAllSkillsFlake` API

```nix
agent-skills-nix.lib.mkAllSkillsFlake {
  nixpkgs        = <flake input>;
  skillsDir      = ./skills;
  # optional:
  systems        = import systems;  # default: the `nix-systems/default` input; override per "Overriding the target systems"
  name           = null;                     # default: "agent-skills-<owner>-all"
  agent          = "claude-code"; # selects an agent profile (see "Targeting other agents")
  extraDirs      = [ ];           # additional top-level dirs (applied to every discovered skill)
  extraFiles     = [ ];           # additional top-level files (shell globs; applied to every discovered skill)
  scriptInputs   = { };           # per skill: { my-skill = pkgs: [ pkgs.babashka ]; }
  checkFragments = { };           # aggregate path/drv or { default = ...; <skill> = ...; } (or lib.discoverCheckFragments ./linters)
  # rename (optional) — see "Renaming & name collisions" below:
  renameFn       = ctx: ctx.name;            # identity (no rename)
  source         = null;                     # skills' origin repo, for ctx.source.* / namespaceFn
  namespaceFn    = ctx: ctx.source.owner;    # owner segment in each package key
  packagePrefix  = null;                     # category prefix, default "agent-skill-"
}
```

| Param        | Required | Default                                                              | Meaning |
|--------------|----------|----------------------------------------------------------------------|---------|
| `nixpkgs`    | yes      | —                                                                    | The consumer's `nixpkgs` flake input. |
| `skillsDir`  | yes      | —                                                                    | Path to a directory whose subdirectories are individual skills. A subdir is a "skill" iff it contains a `SKILL.md`. |
| `systems`    | no       | `defaultSystems` — the [`nix-systems/default`][nix-systems] input minus `x86_64-darwin` | Systems to build for. Override the `systems` input or pass an explicit list — see [Overriding the target systems](#overriding-the-target-systems). |
| `name`       | no       | `null` → `"agent-skills-<owner>-all"`                               | Aggregate package key + reconcile-ownership appName (`agent-skills-all` when the namespace is `""`). |
| `agent`      | no       | `"claude-code"`                                                      | Which agent's filesystem layout to target. See [Targeting other agents](#targeting-other-agents). |
| `extraDirs`  | no       | `[ ]`                                                                | Additional top-level directories to ship into each discovered skill's install. Applied uniformly to every skill; missing dirs are silently ignored. |
| `extraFiles` | no       | `[ ]`                                                                | Additional top-level files to ship at each discovered skill's install root. Each entry is a shell glob evaluated per-skill (nullglob: no-match silently dropped; directory matches are skipped). |
| `scriptInputs` | no     | `{ }`                                                                | Attrset from a discovered skill's name (before `renameFn`) to a `pkgs: [ … ]` function, as mkSkillFlake's `scriptInputs`. A name that matches no discovered skill is an eval error. |
| `checkFragments` | no   | `{ }`                                                                | Check-fragments catalog configuration attached as `passthru.checkFragments` on packaged skill and aggregate derivations (directly consumable by `norma.catalogs`). Accepts `null`, `{ }`, a single catalog source/function (attached to `default` / `${name}`), or an attrset mapping discovered (pre-rename) skill names (plus optional `default`) to catalog sources. Use `lib.discoverCheckFragments ./linters` to populate `<dir>/check-fragments.yaml` as `default` and `<dir>/<skill>/check-fragments.yaml` per skill. Any unknown per-skill key fails evaluation. |
| `renameFn`   | no       | `ctx: ctx.name`                                                      | Per-skill name formula. See [Renaming & name collisions](#renaming--avoiding-claude-code-name-collisions). |
| `source`     | no       | `null`                                                               | The skills' origin repo, supplied from your flake `self` (+ owner/repo). The default `namespaceFn` reads `ctx.source.owner`; also feeds `renameFn`'s `ctx.source.*`. |
| `namespaceFn`| no       | `ctx: ctx.source.owner`                                             | Owner segment spliced into every per-skill package key (and `agent-skills-<segment>-all`). Non-empty string → used; `""` omits it; `null` (default with no derivable owner) is a hard eval error. Touches only keys, not installed names. |
| `packagePrefix` | no    | `null` → `"agent-skill-"`                                           | Category prefix on each per-skill package key, before the namespace segment. |

Returns:

```nix
{
  packages = forAllSystems (system: {
    default                             = <symlinkJoin of every discovered skill>;
    "agent-skills-<owner>-all"          = <same aggregate>;
    "agent-skill-<owner>-${skillName1}" = <skill 1 derivation>;
    "agent-skill-<owner>-${skillName2}" = <skill 2 derivation>;
    # ...one owner-namespaced entry per discovered skill
  });
  # Per-skill drvs keyed by bare installed name (namespace-independent) —
  # pick skills for a pack with `mkSkillsEnv` without rebuilding keys.
  bySkillName = forAllSystems (system: {
    ${skillName1} = <skill 1 derivation>;
    ${skillName2} = <skill 2 derivation>;
  });
  # Normalized check-fragments map (`default` + per-skill entries; `{ }` when unset).
  checkFragments = { ... };
  apps = forAllSystems (system: {
    default   = { type = "app"; program = "<aggregate preview>"; };
    install   = { type = "app"; program = "<aggregate installer>"; };
    uninstall = { type = "app"; program = "<uninstaller>"; };
    preview   = { type = "app"; program = "<aggregate preview>"; };
    reap      = { type = "app"; program = "<reap>"; };
    purge     = { type = "app"; program = "<purge>"; };
    reconcile = { type = "app"; program = "<reconcile>"; };
  });
}
```

Discovery rules:

- Subdirectory of `skillsDir` is a skill iff it contains a `SKILL.md`.
- Subdir name becomes the skill name (after `renameFn`).
  You do **not** have to keep the `SKILL.md` frontmatter `name:` in sync by hand — the build normalizes it to the effective name (see [Renaming & name collisions](#renaming--avoiding-claude-code-name-collisions)).
- Files at the top of `skillsDir` (e.g. a `README.md`), or subdirs without a `SKILL.md`, are silently ignored.
- Per-skill source filtering is identical to the single-skill case: only `SKILL.md`, `references/`, and `scripts/` are copied into the output; everything else (`flake.nix`, dotfiles, etc.) is ignored.

## Build behavior

The skill derivation produces:

```
$out/share/agent-skills/<skillName>/
├── SKILL.md          # required, mode 644
├── references/       # copied recursively if present
├── scripts/          # copied recursively if present
├── <extraDirs[*]>/   # any directories listed in `extraDirs`, copied recursively if present
└── <extraFiles[*]>   # any top-level files matching the `extraFiles` shell globs, mode 644
```

Everything else in `src` is ignored — including `flake.nix`, `flake.lock`, hidden dotfiles, and any other top-level files.
If a skill ships content in non-standard top-level directories (e.g. `agents/`, `assets/`), name them in `extraDirs`.
If `SKILL.md` cross-references loose flat companion files at the source root (e.g. `obra/superpowers`' `visual-companion.md`, `code-reviewer.md`), match them with `extraFiles` shell globs (e.g. `[ "*.md" "*.sh" "*.dot" ]`).
Anything not matched by the whitelist is still ignored.

`scripts/` is copied verbatim, so its scripts run against the user's PATH.
When they need a tool the user may not have, such as `bb` for a Babashka program, name its package in `scriptInputs`: each executable file directly in `scripts/` then finds their `bin/` first on PATH.
A shell script (a `bash`, `sh`, `dash`, `ksh` or `zsh` shebang) gets one `PATH=…${PATH:+:$PATH}; export PATH` line after its shebang, so it keeps its path and runs as `bash <script>` under any bash, macOS's 3.2 among them.
Any other executable is wrapped with `makeWrapper --prefix PATH`, keeping its name, with the original beside it as `.<name>-wrapped`.
Files that aren't executable (libraries, data, tests) stay as they are.
The PATH change exists only in the Nix-built install: a skill copied from its source tree by other means runs its scripts unwrapped, so such a script should say plainly what's missing when a tool isn't on PATH.

The expected source layout matches the [Anthropic agent-skill format][skills]:

```
my-skill/
├── SKILL.md          # required — frontmatter + instructions
├── references/       # optional — long-form docs
└── scripts/          # optional — executable helpers
```

The `SKILL.md` frontmatter `name:` is **normalized at build time** to the effective skill name (post-`renameFn`), so the source value doesn't have to match `skillName` / the directory — see the next section.

Beside the content, `.agent-skills-nix-managed.json` (the sentinel) records which agent-skills-nix built the skill, and its `contentHash`: a hash of the skill folder's paths, file kinds and bytes, without the sentinel, written `v1:sha256:<hex>`, where `v1:sha256` names how it was computed.
It is taken before `scriptInputs` and the build's shebang patching write store paths into the scripts, and counts the script inputs by name, so the same source gives the same hash under any nixpkgs.
For the same reason it doesn't see a `postInstall` or `postFixup` added with `overrideAttrs`: two builds that differ only there record the same hash.
A project `reconcile` compares it to tell two copies of a skill apart (see [A skill the personal scope already holds](#a-skill-the-personal-scope-already-holds)).

## Renaming & avoiding Claude Code name collisions

Claude Code has a **flat skill namespace**: a skill's identity is its `SKILL.md` frontmatter `name:` (falling back to the directory name), and same-named skills across scopes resolve by silent precedence (enterprise > personal > project > plugin), with built-ins shadowing custom skills.
Generic names (`git`, `review`, `loop`, …) collide.

`renameFn` is the supported escape hatch.
It is a **formula** — a function from a context attrset to the effective name — not a fixed string, so a derived name can encode where the skill came from:

```nix
agent-skills-nix.lib.mkAllSkillsFlake {
  inherit nixpkgs;
  skillsDir = ./skills;
  source = {                       # from YOUR flake's `self` + owner/repo
    owner = "nhooey";
    repo  = "nix-skills";
    rev              = self.rev or self.dirtyRev;
    lastModifiedDate = self.lastModifiedDate;   # "%Y%m%d%H%M%S"
    narHash          = self.narHash;
  };
  # e.g. git → "nhooey-git-1a2b3c4-20260519"
  renameFn = ctx:
    "${ctx.source.owner}-${ctx.name}-${ctx.source.shortRev}-${ctx.source.lastModifiedCompact}";
}
```

The context passed to `renameFn`:

```nix
{
  name = "<original skill name>";   # discovered dir name / skillName

  source = {                        # the skill's origin repo (from `source`)
    owner; repo; url;               # url: any git URL/flake ref, host-agnostic
    rev;                            # full, with any "-dirty" stripped
    shortRev;                       # rev[:7] (or source.shortRev)
    dirty;                          # bool
    narHash;
    lastModified;                   # raw epoch, passed through (or null)
    lastModifiedDate;               # "YYYY-MM-DD"  (UTC)
    lastModifiedCompact;            # "YYYYMMDD"    (UTC)
  };

  tooling = {                       # the agent-skills-nix lineage that built it
    owner; repo; url; rev; shortRev; dirty; narHash;
  };
}
```

`lastModifiedDate` / `lastModifiedCompact` are sliced from the source's `lastModifiedDate` — the `"%Y%m%d%H%M%S"` UTC string Nix already puts on `self` (nixpkgs derives dates from it the same way; no epoch math).
They are null unless you pass `source.lastModifiedDate`.
This is the source tree's git last-modified time as Nix sees it (commit date for a clean checkout) — flake-level, not per-skill, since pure eval can't get per-file git mtime without IFD.
`owner`/`repo` come from explicit `source.owner`/`repo`, or are parsed best-effort from `source.url` for any host (for >2 path segments — GitLab subgroups, Gitea — the last two segments are taken).
When `source` is `null`, all `ctx.source.*` fields are `null`; only pass `source` if your formula reads them.

Rules and guarantees:

- The result **must** match Claude Code's name constraint `^[a-z0-9-]{1,64}$` (lowercase letters, digits, hyphens; ≤64 chars).
  An invalid derived name fails `nix flake check` with a clear message — it never silently produces an unloadable skill.
- The renamed name is the skill's **real identity everywhere**: the install directory, the slash command, the `SKILL.md` frontmatter `name:` (rewritten in place), the sentinel `skillName`, the GC root, the lock entry, and (unless `packageName` is set) the package key.
- The pre-rename name is preserved in each skill's `.agent-skills-nix-managed.json` sentinel as `originalSkillName`, so a remapped install is still traceable to what it was called upstream.
- For `mkSkillFlake`, `ctx.name` is `skillName`; "specifying a new name" is just setting `skillName` (or a constant `renameFn`).
  For `mkAllSkillsFlake`, `renameFn` is the per-skill formula applied across the whole discovered set.

## Consumer-side prefixing: `withNamePrefix`

`renameFn` runs at the *producer's* eval time — once a skill flake has emitted its packages, the name is frozen in the store path.
A downstream consumer pulling someone else's skill pack as a flake input has no way to rename it without rebuilding the upstream source.

`lib.withNamePrefix` is the consumer-side escape hatch.
It takes a pre-built skill (or skills env), copies its contents under a `<prefix>-<oldName>` directory, rewrites `SKILL.md` frontmatter `name:` and the `.agent-skills-nix-managed.json` sentinel `skillName`, and refreshes passthru (preserving `passthru.checkFragments` when present) so the wrapped drv behaves like a first-class `mkSkill` output everywhere downstream (home-manager activation, installer, reconcile, `mkSkillsEnv`, `norma.catalogs`).
A `-` separator is auto-inserted between prefix and old name; chaining wrappers compounds the prefix.

```nix
# Wrap a single skill:
agent-skills-nix.lib.withNamePrefix {
  pkgs       = nixpkgs.legacyPackages.${system};
  namePrefix = "gstack";
  skill      = inputs.someones-skills.packages.${system}.agent-skill-foo;
}
# → drv with passthru.flakeSkillName = "gstack-foo"

# Wrap a skills env (every member gets the same prefix):
agent-skills-nix.lib.withNamePrefix {
  pkgs       = nixpkgs.legacyPackages.${system};
  namePrefix = "superpowers";
  skill      = agent-skills-nix.lib.mkSkillsEnv {
    inherit pkgs;
    name   = "their-pack";
    skills = [ inputs.someones-skills.packages.${system}.agent-skill-foo
               inputs.someones-skills.packages.${system}.agent-skill-bar ];
  };
}
# → env whose `flakeSkillsEnv` members are individually prefix-wrapped:
#   superpowers-foo, superpowers-bar
```

| Param        | Required | Default | Meaning |
|--------------|----------|---------|---------|
| `pkgs`       | yes      | —       | Nixpkgs instance for the target system, one that has `replaceVars`. Same shape as `mkSkillsEnv`'s `pkgs`. |
| `namePrefix` | yes      | —       | Non-empty string. Must match `^[a-z0-9][a-z0-9-]*$`. The combined `<prefix>-<oldName>` is asserted against Claude Code's `^[a-z0-9-]{1,64}$` rule per member, so an over-long prefix fails `nix flake check`. |
| `skill`      | yes      | —       | Either a single skill drv (`passthru.isFlakeSkill`) or a skills env drv (`passthru.isFlakeSkillsEnv`). Anything else throws. |

What the wrapper preserves from the upstream sentinel: `originalSkillName`, `managedBy`/`managedByRev`/`managedByDirty`/ `managedByNarHash`, `version`, `schemaVersion`.
`skillName` is rewritten, and `contentHash` becomes a hash of the upstream one and the new name, so two wraps of the same skill under the same prefix compare equal whatever nixpkgs built them.
Traceability back to the upstream lineage survives re-prefixing.

## Marketplace / aggregation

A "marketplace" flake pulls several upstream skill flakes, optionally cherry-picks and namespace-prefixes them, and exposes a merged package set.
The helpers below give the consumer that logic without importing the private `lib/internal.nix` module.

If you only need the top-level result, reach for [`mkAggregateSkillsFlake`](#mkaggregateskillsflake) or [`mkCombination`](#mkcombination).
`lib.resolveAgentProfile { nixpkgs; agent; }` and the pure-data `lib.agentProfiles` are exposed too, for callers that need the profile directly.

> Every helper here takes `{ nixpkgs, system, … }` (single-system) or `{ nixpkgs, systems, … }` (whole-flake) and derives `pkgs = nixpkgs.legacyPackages.${system}` internally — matching every builder in this library.
> The older `withNamePrefix` stays `pkgs`-based.

### `withNamePrefixSource` — prefix-wrap every skill in a source flake

The plural of [`withNamePrefix`](#consumer-side-prefixing-withnameprefix).
Prefix-wraps every skill package a source exposes, returning `[ { name; drv; } ]` records keyed by the prefixed name.

```nix
agent-skills-nix.lib.withNamePrefixSource {
  inherit nixpkgs system;
  namePrefix    = "superpowers";
  source        = inputs.superpowers;  # has .packages.<system>
  packagePrefix = "agent-skill-";      # which keys count as skills (default)
}
# → [ { name = "superpowers-<old>"; drv = wrappedDrv; } … ]
```

Filtering by `packagePrefix` also drops the source's `default` / `<name>-all` aggregate keys, so only real skills are wrapped.

### `mkAggregateSkillsFlake`

The whole marketplace in one call.
`mkAllSkillsFlake` handles one local `skillsDir`; this folds that optional base together with a list of upstream source flakes (each optionally prefixed) into one merged package set.

```nix
let
  agg = agent-skills-nix.lib.mkAggregateSkillsFlake {
    inherit nixpkgs;
    skillsDir     = ./skills;            # optional local skills (base)
    source        = { owner = "you"; };  # base owner → namespaces the base keys
    packagePrefix = "agent-skill-";
    sources = [
      { source = git-skills; }                              # all skills
      { source = nix-skills; skills = [ "nix-flakes" ]; }   # subset
      { source = skill-creator; prefix = "anthropic"; }     # namespaced
      { source = superpowers;   prefix = "superpowers"; exclude = [ "brainstorming" ]; }
    ];
    exclude = [ ];                                          # optional union-wide exclusions
  };
in {
  packages.${system} = agg.packages.${system};
}
```

It returns:

| Field      | Shape                  | Meaning |
|------------|------------------------|---------|
| `packages` | `forAllSystems` attrset | base per-skill keys + base `default`/`<name>` aggregates + every source's `packagePrefix`-keys, merged. Sources contribute **only** skill keys — their own `default`/aggregate keys are filtered out, so they can't clobber the base aggregate. Two sources contributing the same key (different skills) is a hard error; disambiguate with a per-source `prefix`. |

`sources` entries are `{ source; skills ? null; pack ? null; prefix ? null; exclude ? [ ]; }`: `skills = null` includes everything (a list cherry-picks by upstream name); `pack` names a skills env (a `mkSkillsEnv` bundle) in the source's `packages.<system>` and cherry-picks exactly its members — so a named bundle's own membership is the source of truth, instead of restating its skill list (mutually exclusive with `skills`).
`exclude` omits specific skills at evaluation time without falling back to manual allowlist expansion.
On a source entry, `exclude` matches by upstream skill name (or exact package key to disambiguate) and runs after any `skills`/`pack` selection, so overlapping allowlist and `exclude` entries omit the skill.
Top-level `exclude` on `mkAggregateSkillsFlake` and `mkCombination` matches by installed post-prefix skill name (or exact package key) across the whole union.
Any unknown skill name in `exclude` (including one not present in a source's `skills`/`pack` selection) fails evaluation so typos and renamed skills do not silently linger.
`prefix = null` merges the source's packages verbatim, otherwise every skill is re-prefixed via `withNamePrefixSource`.
`packagePrefix` is flake-wide (one value for filtering every source's keys and for re-keying the merged output).
`source` / `namespaceFn` apply to the optional local `skillsDir` base, exactly as in `mkAllSkillsFlake`.

Two skills that resolve to the same install name (after any per-source `prefix`) are a hard error — they would clobber each other under `~/.claude/skills/<name>`.
Give one a distinct `prefix`.

### `mkCombination`

A **combination** is a curated, cross-cutting union of skills that is, by construction, *both* directly consumable *and* re-composable as a source.
It is a thin wrapper over [`mkAggregateSkillsFlake`](#mkaggregateskillsflake): the aggregate's `packages` pass through verbatim, plus one home-manager `mkSkillsEnv` `env` per system over the aggregate's skills.

```nix
let
  authoring = agent-skills-nix.lib.mkCombination {
    inherit nixpkgs;
    name    = "agent-skills-nixpkgs-authoring";
    envName = "agent-skills-authoring"; # home-manager env package name
    sources = [
      { source = git-skills; }
      { source = skill-creator; prefix = "anthropic"; }
    ];
  };
in {
  packages.${system}.authoring-env = authoring.env.${system};
}
```

Because `packages` is preserved, `{ source = authoring; }` splices the *whole* combination into another `mkAggregateSkillsFlake` — prefixes intact — instead of forcing a consumer to re-derive its source list by hand.
It returns `{ packages; env; }`, all system-parametric (`env.<sys>` is the bundled home-manager env).
`envName` defaults to `name`; `exclude`, `packagePrefix`, `agent`, and `systems` match `mkAggregateSkillsFlake`'s defaults.
Pass optional `checkFragments` (a catalog source or `pkgs -> ...` function) to attach `passthru.checkFragments` to `env.<sys>`, or omit it to propagate a single unique member catalog automatically via `mkSkillsEnv`.

## Check fragments (`passthru.checkFragments`)

Skill and aggregate derivations expose their check-fragments catalog on `passthru.checkFragments` when provided, matching `norma`'s `flakeModules.default` resolution (`norma.catalogs = [ mySkillPkg ];`).

- **`lib.mkSkillFlake`:** accepts `checkFragments` (`null`, a path/derivation/string/path-like attrset, or `pkgs -> ...`) and attaches `passthru.checkFragments` to the packaged skill derivation.
- **`lib.mkAllSkillsFlake` and `lib.mkSkillRepoFlake`:** accept `checkFragments` as a single source (for `default` / `${name}`) or an attrset mapping discovered skill names plus optional `default`, and expose the normalized map as top-level `checkFragments` (`{ }` when omitted).
- **`lib.discoverCheckFragments`:** scans a directory such as `./linters` for `<dir>/check-fragments.yaml` (`default`) and `<dir>/<skill>/check-fragments.yaml` (`<skill>`), returning an attrset ready for `checkFragments`.
- **`lib.mkSkillsEnv` and `lib.mkCombination`:** accept optional `checkFragments` for the bundle; when omitted, propagate `passthru.checkFragments` automatically whenever all members carrying catalogs agree on one unique catalog.
- **`lib.withNamePrefix`, `lib.withNamePrefixSource`, and `lib.mkAggregateSkillsFlake`:** preserve `passthru.checkFragments` across wrapping and aggregation (and `mkAggregateSkillsFlake` forwards `checkFragments` to its optional local `skillsDir` base).

## Project-local skills: `.agents/skills.yaml` and `homeManagerModules.skills-catalog`

Repositories declare their project-local skills in `.agents/skills.yaml` rather than maintaining a per-repo `skills-devshell/` sub-flake.
The manifest format is defined by the versioned JSON Schema 2020-12 file [`schemas/skills.v1.schema.json`](schemas/skills.v1.schema.json) (exported as `lib.schemas.skillsManifest`), and downstream flakes can validate their manifest offline in `nix flake check` with `lib.mkSkillsManifestCheck`.
At shell entry, `homeManagerModules.skills-catalog` wires a zero-Nix-eval direnv hook (`agent-skills-catalog-reconcile`) that reconciles `.agents/skills/` directly from the pre-built skill catalog in `${XDG_DATA_HOME:-$HOME/.local/share}/agent-skills-catalog`.
Contributors without the Home Manager catalog installed can run `nix run github:nhooey/agent-skills-nix#reconcile` to fetch the catalog and reconcile `.agents/skills/`.

## Skill checks

Every flake that imports `flakeModules.skillChecks` gets three checks on its own skills folder, so `nix flake check` runs them with nothing to name:

- `checks.<system>.skill-layout`: an installed skill holds only what it runs, and its Python scripts import only the standard library and the `.py` modules beside them.
- `checks.<system>.skill-description`: every SKILL.md opens with frontmatter that names the skill and describes it.
- `checks.<system>.skill-lint`: `Related skills` completeness, preference schemas, router core invariants, cross-layer duplication, and harness specificity.

Each prints one line per problem, `<skill>: <problem> (<rule>)`, and fails when there is any.
A flake without a skills folder gets none of these checks; one whose skills folder holds no skill folder (only a `.gitkeep`, say) fails `skills-exist`.

Every tool a check runs starts in an empty folder and reads the skill's files by absolute path, so no folder name or settings file a skill ships, such as a `pyproject.toml`, `ruff.toml`, `lychee.toml` or `.lycheeignore`, changes what it finds. pylint reads a copy of each `scripts/` folder that holds only its folders and `.py` files, since it puts a script's folder first on Python's path and would load a compiled module there, such as a `sqlite3.so`, in place of the standard library's.
The layout check follows links in `scripts/` as Python's import does, so a module linked in from elsewhere is checked and a link that names nothing is left out.
Anything there that `find -L` can't walk, such as a link that loops back to its own folder or one above it, stops the check with status 2, the status of a tool that failed, and a `walkable-scripts` line holding find's own words for it.

### Rules

| Check | Rule | Fails when |
|---|---|---|
| both | `skills-exist` | The skills folder holds no skill folder: a folder, not a link, whose name doesn't start with a dot and isn't `__pycache__`. |
| `skill-layout` | `dot-folders` | A folder directly in the skills folder has a name starting with a dot, such as `skills/.x/`. The checks pass over it, while agent-skills-nix builds it as a skill when it holds a SKILL.md and looks for skills in it otherwise. A file, such as `.gitkeep`, and a link pass. |
| `skill-layout` | `test-folders` | A folder named in `test-folders`, or a link of that name, whatever it points at, sits anywhere under the skills folder. Tests go in `tests/<skill>/`. |
| `skill-layout` | `test-files` | A file matching a pattern in `test-files`, or a link of such a name, whatever it points at, sits anywhere under the skills folder. |
| `skill-layout` | `standard-library-imports` | A skill's Python script, `scripts/**/*.py`, imports a module that is neither in the standard library of the Python the check is built with nor a `.py` file in the script's own folder, or holds a comment with `pylint:` in it, such as `# pylint: disable=import-error` or `# pylint: skip-file`, which could hide one. A folder beside the script, a package or a namespace package, linked or not, fails, under `standard-library-names` when it has the name of a module in the checking Python's standard library; one named after a removed module is not enforced (see below). Text in a string is no comment. |
| `skill-layout` | `standard-library-names` | A `.py` module anywhere in a skill's `scripts/`, or a folder beside a script (in a folder that holds a `.py` file), linked or not, has a name in the checking Python's `sys.stdlib_module_names`, such as `scripts/json/` or `scripts/secrets.py`. Python would import it in place of the standard library's, or the standard library's in place of it, and FawltyDeps reports no import of a standard-library name. |
| `skill-layout` | `compiled-modules` | A compiled module, a file or link named `*.so`, `*.pyd` or `*.pyc`, sits anywhere in a skill's `scripts/`, where Python would import it in place of a standard-library module of its name. |
| `skill-layout` | `walkable-scripts` | `find -L` reports something in a skill's `scripts/` it can't walk, such as a link loop, `scripts/loop -> .`, or a folder it can't read. The check stops with status 2. |
| `skill-layout` | `python-syntax` | Python can't parse a skill's script. |
| `skill-layout` | `relative-imports` | A skill's script imports relative to a package (`from . import x`); a script imports a module beside it by its name. A `# noqa` comment doesn't silence it. |
| `skill-layout` | `unique-script-modules` | Two Python scripts in different folders share a module name. A package's `__init__.py` has its folder's name. |
| `skill-layout` | `tests-name-skills` | A folder directly under `tests/` is named after no skill. |
| `skill-description` | `folder-name` | A skill's folder name isn't lowercase letters and digits in words joined by hyphens, at most 64 characters. |
| `skill-description` | `skill-md` | A skill folder holds no SKILL.md. |
| `skill-description` | `frontmatter` | SKILL.md doesn't open with a block between `---` lines, or the block isn't a YAML mapping, read with `yq --front-matter=extract`. Line endings may be LF or CRLF. |
| `skill-description` | `name` | The frontmatter's `name` isn't the folder name. |
| `skill-description` | `description` | `description` is missing, not a string, blank, uses a YAML block scalar (`>`, `|`), contains an embedded newline, spans multiple lines, or is over 1,024 characters. |
| `skill-description` | `trigger-first` | A skill in `trigger-first` has a description that doesn't open on `trigger-first-prefix` or runs over 500 characters, or a name in `trigger-first` is no skill's folder. |
| `skill-description` | `skill-flake` | With `skill-flake` on, a skill has no `flake.nix`, or its `outputs` doesn't call `mkSkillFlake` with the folder name as `skillName` (see the form below). |
| `skill-description` | `relative-links` | A relative link in SKILL.md, outside code blocks and code spans, names no file inside the skill's folder. lychee checks it offline, on a copy of the skill alone, so a link out of the skill fails too. |
| `skill-lint` | `related-skills` | `SKILL.md` mentions an umbrella skill name (from `lint.umbrella-skills` or sibling skill folders) outside code blocks and frontmatter without listing it in `## Related skills`. |
| `skill-lint` | `preferences-section` | A skill with preferences ships a malformed `## Your preferences` / `## Preferences` section, copy-pasted preference filenames, non-canonical `!` command expansion, or lacks `preferences.defaults.md`. |
| `skill-lint` | `preferences-schema` | `preferences.defaults.md` declares no keys, duplicate keys, or invalid metadata, or an inline key in `SKILL.md` / sibling `<skill>.preferences.md` is undeclared or invalid. |
| `skill-lint` | `router-core-invariants` | A router `SKILL.md` linking to `references/` lacks an inline core-invariants heading with at least one bullet rule. |
| `skill-lint` | `cross-layer-duplication` | Two distinct layers of the same skill (`SKILL.md`, `references/*.md`, `harness/*.md`) duplicate at least `min-duplicate-sentences` prose sentences or exceed `max-cross-layer-overlap-percent` shared prose n-grams (ignoring code blocks, frontmatter, headings, table delimiters, and short boilerplate links/routing lines). |
| `skill-lint` | `harness-specificity` | A `harness/<vendor>.md` (`antigravity.md`, `claude-code.md`, `codex.md`, `opencode.md`) section or paragraph duplicates general prose from `SKILL.md`/`references/*.md`, or a substantive section (`>= harness-min-section-words` non-code prose words) lacks any vendor-specific identifier for that vendor. |

### The tools behind the import rules

The import rules use three linters, each for what it can see, and Python's tokenize:

| Tool | Reports | Rule |
|---|---|---|
| [FawltyDeps](https://github.com/tweag/FawltyDeps) `--check-undeclared`, with no dependency declared and an empty folder as `--base-dir`, so nothing is first-party; the folder's name holds a dash, since FawltyDeps takes that name itself as first-party | Each import that isn't a standard-library name, the libraries pylint runs on and the folders beside the script among them; jq then drops those of a `.py` file beside the script, from the list `find -L` makes | `standard-library-imports` |
| [pylint](https://pylint.readthedocs.io) `import-error`, settings in [`lib/config/skill-checks-pylintrc`](lib/config/skill-checks-pylintrc), run on one skill at a time, since it puts the folder of every script it reads on Python's path | Each import the Python running the check can't resolve with the script's folder on its path, such as a module removed from the standard library (`imp`, `distutils`, `cgi`) | `standard-library-imports` |
| `python3 -m tokenize`, which decodes a script by its coding line and tells comments from strings | Each comment token holding `pylint:`, which could switch `import-error` off for a line, a block or the whole file, in whatever coding the script declares, such as UTF-7 | `standard-library-imports` |
| `python3 -c` printing `sys.stdlib_module_names`, matched against the folders and `.py` files `find -L` lists | Each `.py` module in `scripts/`, or folder beside a script, named after a module of the checking Python's standard library | `standard-library-names` |
| pylint `syntax-error` | A script that doesn't parse | `python-syntax` |
| [ruff](https://docs.astral.sh/ruff) `TID252` with `ban-relative-imports = "all"`, settings in [`lib/config/skill-checks-ruff.toml`](lib/config/skill-checks-ruff.toml) | Every relative import | `relative-imports` |

FawltyDeps knows the standard-library names of every Python version, so pylint, which imports through the checking Python itself, catches the removed ones; pylint can import its own dependencies, so FawltyDeps catches those.
Not enforced:

- On a case-insensitive file system, such as macOS's default, a module name that differs from a standard-library one only in case, such as `ConfigParser`, passes.
- A module the checking Python has but an older Python lacks, such as `tomllib` before 3.11, passes.
- A package in a skill's `scripts/` named after a module removed from the standard library, such as `imp` or `distutils`, passes when a script imports it: FawltyDeps counts the name as the standard library's, and pylint resolves the vendored folder.

A standard-library module that the checking platform lacks, such as `winreg` on macOS or Linux, fails.

### The `skill-flake` form

The `skill-flake` rule reads a skill's `skillName` by calling its flake's `outputs` with a stand-in `mkSkillFlake` that returns its arguments, and empty sets for every other input, so the flake builds nothing.
It reads this form, where `outputs` names agent-skills-nix's input `agent-skills-nix` (or the legacy name `agent-skill-flake`) and reads no other input outside the arguments it passes on:

```nix
{
  outputs =
    { nixpkgs, agent-skills-nix, ... }:
    agent-skills-nix.lib.mkSkillFlake {
      inherit nixpkgs;
      skillName = "my-skill"; # the skill's folder name
      src = ./.;
    };
}
```

An `outputs` that reads an attribute of another input, such as `nixpkgs.lib`, or that names the input otherwise, stops the evaluation of the whole flake with Nix's own error rather than failing the rule.

### Settings: `skill-checks.toml`

A skill repository changes the checks' settings in a `skill-checks.toml` at its root.
It names only what it changes: tables merge key by key, and a list or other value replaces the default whole.
A key that isn't a setting, or a value of the wrong type, fails evaluation.
The file is data that only the checks read, so a repository can add it before its `flake.lock` reaches a version of agent-skills-nix with the checks.

```toml
# skill-checks.toml
[description]
trigger-first = ["my-skill-one", "my-skill-two"]
```

| Setting | Default | Meaning |
|---|---|---|
| `skills-dir` | `"skills"` | The folder, relative to the root, holding one folder per skill. Without it, neither check is made; with no skill folder in it, both fail on `skills-exist`. |
| `layout.enable` | `true` | Make `checks.<system>.skill-layout`. |
| `layout.test-folders` | `["test", "tests", "golden", "stubs"]` | Folder names that mark tests or their data. |
| `layout.test-files` | `["test_*", "*_test", "*_test.*", "*.bats"]` | Shell patterns of test file names. |
| `layout.unique-script-modules` | `true` | Check the `unique-script-modules` rule. |
| `layout.tests-name-skills` | `false` | Check the `tests-name-skills` rule, for a repository whose `tests/` holds only folders named after skills. |
| `description.enable` | `true` | Make `checks.<system>.skill-description`. |
| `description.trigger-first` | `[]` | Skills held to the `trigger-first` rule. |
| `description.trigger-first-prefix` | `"Load "` | What a trigger-first description opens on. |
| `description.skill-flake` | `false` | Check the `skill-flake` rule, for a repository whose skills each have their own `flake.nix`. |
| `description.relative-links` | `true` | Check the `relative-links` rule. |
| `lint.enable` | `true` | Make `checks.<system>.skill-lint`. |
| `lint.related-skills` | `true` | Check the `related-skills` rule. |
| `lint.umbrella-skills` | `[]` | Additional umbrella skill names checked alongside sibling folders in `skills-dir`. |
| `lint.preferences-section` | `true` | Check the `preferences-section` rule. |
| `lint.preferences-schema` | `true` | Check the `preferences-schema` rule. |
| `lint.router-core-invariants` | `true` | Check the `router-core-invariants` rule. |
| `lint.cross-layer-duplication` | `true` | Check the `cross-layer-duplication` rule. |
| `lint.duplicate-sentence-min-words` | `10` | Minimum normalized words in a prose sentence before exact cross-layer comparison. |
| `lint.min-duplicate-sentences` | `2` | Minimum exact duplicated prose sentences across two layers to fail `cross-layer-duplication` (`0` disables exact sentence checking; `1` forbids any single duplicated sentence). |
| `lint.max-cross-layer-overlap-percent` | `25` | Maximum percentage (`0`–`100`) of shared prose n-grams between two distinct layers (`0` disables). |
| `lint.overlap-ngram-size` | `5` | N-gram size in normalized prose words used for overlap calculations. |
| `lint.min-shared-ngrams` | `8` | Minimum shared n-gram count before overlap percentages trigger a failure. |
| `lint.harness-specificity` | `true` | Check the `harness-specificity` rule on `harness/<vendor>.md` files. |
| `lint.harness-min-section-words` | `20` | Minimum non-code prose words in a `harness/<vendor>.md` section before requiring a vendor-specific identifier (`0` disables). |
| `lint.harness-max-base-overlap-percent` | `40` | Maximum percentage (`0`–`100`) of shared prose n-grams between a `harness/<vendor>.md` section/paragraph and `SKILL.md`/`references/*.md` (`0` disables). |

[`lib/config/skill-checks.toml`](lib/config/skill-checks.toml) holds the defaults, [`lib/skill-checks.nix`](lib/skill-checks.nix) merges the file over them and builds the checks, and the scripts in [`lib/bash/`](lib/bash/skill-layout-check.sh) and [`lib/python/`](lib/python/skill_lint.py) apply the rules.

### Skill token and size budget (`skill-budget-check`)

`packages.<system>.skill-budget-check` and `lib.mkBudgetCheck` measure startup customization tokens (skill frontmatter `name` + `description`, optional workspace rule files, and `--mcp-reserve`) alongside per-`SKILL.md` size ceilings.
By default, both the CLI and `lib.mkBudgetCheck` enforce `--max-skill-lines 500` (`maxSkillLines = 500`) and `--max-skill-tokens 5000` (`maxSkillTokens = 5000`) so bloated `SKILL.md` files fail automatically.
Pass `0` (`--max-skill-lines 0`, `--max-skill-tokens 0`, or `maxSkillLines = 0` / `maxSkillTokens = 0`) to opt out explicitly.

To run the checks against a skill repository's checkout before its lock moves to a version with them, point its `agent-skills-nix` input at a checkout of this repository:

```bash
nix flake check --override-input agent-skills-nix path:/path/to/agent-skills-nix --no-write-lock-file
```

## Home Manager and nix-darwin modules

- **`homeManagerModules.skills-catalog`** — installs the pre-built skill catalog derivation into `${XDG_DATA_HOME:-$HOME/.local/share}/agent-skills-catalog`, puts `agent-skills-catalog-reconcile` on `PATH`, and wires a zero-Nix-eval direnv hook for `.agents/skills.yaml`.
- **`homeManagerModules.default`** — Home Manager activation module (`programs.agent-skills-nix`) that reconciles and reaps declarative skill packages into the chosen `scope` (`"personal"`, `"project"`, or `"custom"` with `root`).
- **`darwinModules.default`** — nix-darwin shim (`services.agent-skills-nix`) forwarding into `home-manager.users.<user>.programs.agent-skills-nix`.

## Targeting other agents

The defaults target Claude Code's `~/.claude/skills/` directory via the `claude-code` agent profile.
To support [Codex][codex], [Cursor][cursor], or any other agent that adopts the same skill format, pick a different `agent`:

```nix
agent-skills-nix.lib.mkSkillFlake {
  inherit nixpkgs;
  skillName = "my-skill";
  src       = ./.;
  agent     = "codex";   # → installs at $HOME/.codex/skills/ for --scope=personal
}
```

Built-in profiles (see [`lib/agent-profiles.nix`](lib/agent-profiles.nix)):

| `agent`        | personal-scope (`$HOME/…`) | project-scope (`<root>/…`) |
|----------------|----------------------------|----------------------------|
| `claude-code`  | `.claude/skills`           | `.agents/skills` (linked from `.claude/skills`) |
| `codex`        | `.codex/skills`            | `.codex/skills`            |
| `cursor`       | `.cursor/skills`           | `.cursor/skills`           |

A profile's optional `projectLink` names a project-root path that install and reconcile symlink to its project-scope directory.
Its `displayName` names the agent in reconcile's messages, and `personalTakesPrecedence`, set for `claude-code`, lets the warning about a skill that differs from the personal scope's copy say the agent uses the personal one.
To add a new agent, append an entry to `lib/agent-profiles.nix`.
An unknown `agent` value throws at eval with the list of known profiles.

[codex]: https://github.com/openai/codex
[cursor]: https://www.cursor.com/

## Migration from pre-scope versions

Pre-scope releases used `installRoot` and `envVarOverride` parameters on `mkSkillFlake` / `mkAllSkillsFlake`, plus an implicit `$HOME/.claude/skills/` default and a `CLAUDE_SKILLS_DIR` env-var override.
All of those are gone:

- Replace `installRoot = "$HOME/.codex/skills"` / `envVarOverride = "CODEX_SKILLS_DIR"` with `agent = "codex"`.
- Replace `installRoot = "/some/custom/path"` at install time with `nix run .#install -- --scope=custom --root=/some/custom/path`.
- Replace `CLAUDE_SKILLS_DIR=…` env overrides with the same `--scope=custom --root=…` flags.
- Replace `services.agent-skill-flake.installRoot` / `programs.agent-skill-flake.installRoot` module options with `scope = "personal" | "project" | "custom";` (and `root = "..."` when `scope = "custom"`).

The home-manager / nix-darwin module options now require `scope` to be set explicitly — there is no default.
`scope = "personal"` is the usual choice for a home-manager activation.

## Stability

The public surface is `lib.mkSkillFlake` and `lib.mkAllSkillsFlake`.
Consumers should pin via `flake.lock`.
The pre-`--scope` API (`installRoot` / `envVarOverride` / `CLAUDE_SKILLS_DIR`) is gone in this release — see [Migration from pre-scope versions](#migration-from-pre-scope-versions) for the swap.

### Deprecation policy

Before removing or renaming any public flake library output, NixOS/Home Manager/nix-darwin module option, or `.agents/skills.yaml` key, `agent-skills-nix` keeps a compatibility shim for at least one full bump cascade across downstream consumers:

- **Flake library outputs:** legacy aliases emit `lib.warn` / `builtins.warn` while forwarding to the replacement.
- **Module options:** retiring NixOS, Home Manager, and nix-darwin options forward via `lib.mkRenamedOptionModule` (or `constants.mkRenamedOptionModules`).
- **`.agents/skills.yaml` keys:** retiring keys stay accepted by the reconciler and are marked `"deprecated": true` in [`schemas/skills.v1.schema.json`](schemas/skills.v1.schema.json).

Shims and deprecated schema properties are deleted only after all downstream consumers have migrated and completed a full bump cascade.

## Canonical consumer

[`nhooey/nix-skills`][nix-skills] uses `mkAllSkillsFlake` for its top-level flake and `mkSkillFlake` for each per-skill flake.
It is the reference example of the multi-skill aggregation pattern.

## License

[Apache-2.0](LICENSE)
