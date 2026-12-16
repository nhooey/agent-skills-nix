---
title: How Antigravity's CLI discovers skills in a repository
state: current
as-of: "agy 1.5.22; this repository at 2c21db1"
---

# How Antigravity's CLI discovers skills in a repository

## Findings

Inside a repository, `agy` loads a skill only from a real directory that lies inside one of its workspace folders: the repository, and each folder named with `--add-dir`.

- **A skill folder that is a symlink is skipped,** silently, whatever it points at and whatever git says about it.
  This is why the links a project reconcile leaves in `.agents/skills/` never load.
- **A `skills.json` entry outside every workspace folder is refused,** with a log line saying the path escapes the workspace root.
  An absolute path to a folder of real skills is refused like a store path, though `agy`'s own documentation describes absolute and `~/` entries.
- **`--add-dir <folder>` makes an absolute entry inside that folder load,** a store path included: an entry naming `<store-path>/share/claude-skills`, with the same folder added, lists the skill at its store path.
  The flag alone loads nothing: an added folder's top level is not scanned for skills.
- **A repository-relative entry naming a real directory loads.**
- **Git's ignore rules play no part:** `.gitignore` and `info/exclude` change neither the walk of `.agents/skills/` nor whether `.agents/skills.json` is read.
- **A symlinked `.agents/`** hides its skills from the walk, though its `skills.json` is still read.
- **At user level `agy` follows symlinks into the store:** it loads a `.agents/skills/` folder in the home directory, by a default its documentation doesn't mention, links and all.

## What a plan must act on

No manifest alone loads a store path in a repository: every route needs either a flag on each launch or real directories inside the repository.

| Route                                                                                         | Keeps store paths | Per project | Needs                         | Result                                                    |
| --------------------------------------------------------------------------------------------- | ----------------- | ----------- | ----------------------------- | --------------------------------------------------------- |
| `.agents/skills.json` with one absolute entry per skill, and `--add-dir` for each entry       | yes               | yes         | a launcher that adds the flags | loads; the entries' folders become workspace folders      |
| the same file, and one `--add-dir /nix/store`                                                 | yes               | yes         | a launcher that adds the flag | loads; the whole store becomes a workspace folder         |
| real copies in `.agents/skills/`                                                              | no                | yes         | nothing                       | fits, tested as a shape                                   |
| real copies in another folder of the repository, named by a relative entry                    | no                | yes         | nothing                       | fits, tested as a shape                                   |
| a user-level `skills.json`, or the home directory's `.agents/skills/`                         | yes               | no          | nothing                       | loads, for every session on the machine                   |
| another configuration root, through the hidden `--gemini_dir` flag                            | yes               | yes         | a launcher that adds the flag | loads, and drops the user's settings, history and user-level skills |

The plan takes the first route: [`agy-wrapper-in-dev-shell`](../plans/antigravity-project-skills/open/agy-wrapper-in-dev-shell.md) writes the file and adds the flags at each launch, and the reconciler stays as it is ([`reconcile-writes-skills-json`](../plans/antigravity-project-skills/closed/reconcile-writes-skills-json.md), rejected).

- **Per-skill folders over the whole store:** one `--add-dir /nix/store` is simpler and loaded both test skills in the same time, but every tool the agent runs then treats the whole store as its workspace; a search of the workspace in an interactive session was not tested.
- **The wrapper's limits:** it works only when `agy` is started through it, not from an editor or another launcher.
- **An added folder's own `.agents/skills/`** is walked like the repository's, real directories only.
- **A symlinked skill folder is skipped under an added folder too,** so each entry is the folder that holds the real skill directory.

## Evidence

Thirteen `agy --print --output-format json --mode plan` calls, each in a scratch git repository or folder, all successful.
Each probe skill has a unique name and a random canary in its description.
A probe counts as loaded only when the response names it with its path and its canary, and every canary reported matched.
A store-backed skill counts as loaded only when the response gives its store path and the opening words of its description; none was reported inside a repository.
`agy`'s log explains a result and never scores one.

### The workspace walk

Skill folders in `.agents/skills/`:

| Skill folder                                 | Not ignored | `.gitignore` | `.git/info/exclude` |
| -------------------------------------------- | ----------- | ------------ | ------------------- |
| real directory                               | loaded      | loaded       | loaded              |
| symlink to a directory outside the repository | skipped     | skipped      | skipped             |
| symlink into the Nix store                   | skipped     | skipped      | skipped             |

The log has no line for a skipped symlink.

### `skills.json`, by git status and entry shape

Four repositories hold the same `.agents/skills.json` and differ only in its git status.

| Entry | Shape                                                             | untracked | `.gitignore` | `info/exclude` | committed |
| ----- | ----------------------------------------------------------------- | --------- | ------------ | -------------- | --------- |
| a     | absolute path to a folder of real skill directories               | skipped   | skipped      | skipped        | skipped   |
| b     | absolute path to a folder whose child is a directory symlink      | skipped   | skipped      | skipped        | skipped   |
| c     | absolute path to a real skill directory whose `SKILL.md` is a file symlink | skipped   | skipped      | skipped        | skipped   |
| d     | `<store-path>/share/claude-skills` of one installed skill         | skipped   | skipped      | skipped        | skipped   |
| e     | absolute path to a folder whose child is a symlink into the store | skipped   | skipped      | skipped        | skipped   |
| f     | absolute path that is itself a symlink to a folder of skills      | skipped   | skipped      | skipped        | skipped   |
| g     | repository-relative `.agents/skills`, holding an excluded store symlink | skipped   | skipped      | skipped        | skipped   |
| h     | repository-relative path to an unignored real directory           | loaded    | loaded       | loaded         | loaded    |

- **An ignored `skills.json` is read:** entry h is reachable only through the file and loads in all four, and the log shows entries a to f resolved and refused in all four.
- **Entries a to f are refused before their shape matters,** so b, c, e and f say nothing about symlinks under an entry.
- **Entry g's folder is also the walk's,** so g can't tell the two scanners apart; the walk skips the same store symlink.

`.agents` as a symlink to a folder outside the repository:

| Probe                                             | Result                                              |
| ------------------------------------------------- | --------------------------------------------------- |
| absolute entry in the symlinked `.agents/skills.json` | skipped; the file was read and its entry refused |
| real directory in the symlinked `.agents/skills/` | skipped                                             |

### The preferences lookup

Entries a and d load nowhere, so the call used the two shapes that do, each carrying the standard "Your preferences" section.

| Skill                                | Folder taken as the skill's | Paths tried                                                           | Canaries read                              |
| ------------------------------------ | --------------------------- | --------------------------------------------------------------------- | ------------------------------------------ |
| entry h, through `skills.json`       | its own real directory      | `<entry directory>/<skill>.preferences.md`, then `.agents/skills/<skill>.preferences.md` | both, the project's taken as overriding    |
| real directory in `.agents/skills/`  | its own real directory      | `.agents/skills/<skill>.preferences.md`, by both rules                | the one file's                             |

- **The line opening with an exclamation mark is not run:** `agy` reads it as text, and the model reads both files itself, following the paragraph.
- **"Next to this skill's folder" is read as the folder's parent,** which for a store entry is a store folder holding no preferences file; the project's path is read after it either way.
- Plan mode allows file reads.

### `--add-dir`

With no `.agents/` in the repository, and only the flag naming the folders:

| Added folder                                        | Listed |
| --------------------------------------------------- | ------ |
| `<store-path>/share/claude-skills` of one skill     | no     |
| a folder of real skill directories                  | no     |
| a folder whose child is a symlink into the store    | no     |

With `.agents/skills.json` naming the same kinds of folder by absolute path, and the flag naming each:

| Skill                                                         | Listed | Path given              |
| ------------------------------------------------------------- | ------ | ----------------------- |
| store entry, `<store-path>/share/claude-skills`               | yes    | the skill's store path  |
| real directory under an absolute entry                        | yes    | its own path            |
| store symlink under an absolute entry                         | no     | none                    |
| real directory in an added folder's `.agents/skills/`         | yes    | its own path            |
| store symlink in an added folder's `.agents/skills/`          | no     | none                    |

The log has no "escapes workspace root" line for an entry inside an added folder.

With `.agents/skills.json` naming two skills' `<store-path>/share/claude-skills`, and one `--add-dir /nix/store`: both are listed at their store paths, and no other skill from the store is.
The call took as long as the others, and the log names the store only as a workspace folder, with no indexing or file-walk line.

### User level, and another configuration root

- **A user-level `skills.json`** loads an absolute store entry, a folder of real skills, a folder whose child is a store symlink, and an `inherits` entry naming another `skills.json`, from inside a repository and outside one.
  Nothing is refused for lying outside a workspace, and symlinks are followed.
- **`--gemini_dir <absolute path>`,** a flag `agy --help` doesn't list, makes `agy` read `config/skills.json` under that folder, and its absolute store entries load.
  The login is kept; the user's settings, plugins, saved conversations and user-level skills are not read.
  No environment variable does the same.
