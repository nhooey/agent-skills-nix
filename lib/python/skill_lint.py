"""Unified skill linter for Related skills completeness and preference schemas.

Pure functional core over immutable values with a thin CLI/file-reading shell.
Uses Python 3.9+ standard library only (imports sibling ``skill_preferences``).

Checks every skill folder under ``<skills-dir>``:
- ``skills-exist``: ``<skills-dir>`` holds at least one skill folder.
- ``related-skills``: when a ``SKILL.md`` mentions an umbrella skill name
  (from ``lint.umbrella-skills`` or sibling skills in ``<skills-dir>``)
  outside fenced code blocks and frontmatter, that skill name must appear
  in a ``## Related skills`` section.
- ``preferences-section``: when a skill has preferences (a
  ``## Your preferences`` / ``## Preferences`` section or a
  ``preferences.defaults.md`` file), its preferences section must match the
  standard format (referencing ``<skill>.preferences.md`` and
  ``.agents/skills/<skill>.preferences.md``, no copy-pasted other-skill
  preference filenames, and canonical ``!`cat ...` `` command if present),
  and ``preferences.defaults.md`` must accompany the section.
- ``preferences-schema``: ``preferences.defaults.md`` must declare at least
  one preference key with valid schema metadata (default or required, valid
  type/allowed values, no duplicate keys), every inline ``- Key: value`` key
  shown in ``SKILL.md``'s preferences section must be declared in
  ``preferences.defaults.md``, and any sibling ``<skill>.preferences.md``
  file must contain only declared keys with valid values.
- ``router-core-invariants``: any router ``SKILL.md`` linking to
  ``references/`` outside fenced code blocks must include an inline
  core-invariants section (such as ``## Core invariants``) with at least
  one bullet rule so Hop 1 delivers actionable invariants without requiring
  a second tool turn.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from types import MappingProxyType
from typing import Optional, Tuple

_SCRIPT_DIR = os.path.dirname(os.path.abspath(__file__))
if _SCRIPT_DIR not in sys.path:
    sys.path.insert(0, _SCRIPT_DIR)

from skill_preferences import (  # noqa: E402
    INLINE_META_RE,
    PREF_LINE_RE,
    PreferenceSchema,
    norm_key,
    parse_preferences_with_raw_keys,
    parse_schema,
    validate_preferences,
)

HEADING_RE = re.compile(r"^(#{1,6})\s+(.*?)\s*$")
FENCE_RE = re.compile(r"^\s*(`{3,}|~{3,})")
PREFS_FILE_REF_RE = re.compile(r"([a-z0-9]+(?:-[a-z0-9]+)*)\.preferences\.md\b")
BANG_COMMAND_RE = re.compile(r"^!`([^`]+)`$")
REFERENCES_LINK_RE = re.compile(r"\]\((?:\./)?references/[^)\s]+\)")
CORE_INVARIANTS_HEADING_RE = re.compile(
    r"\b(?:core\s+(?:local\s+)?(?:invariants|rules|non-obvious\s+\w+)|non-obvious\b)",
    re.IGNORECASE,
)
BULLET_LINE_RE = re.compile(r"^\s*[-*]\s+\S")

PREFERENCES_HEADINGS = frozenset(("your preferences", "preferences"))
RELATED_SKILLS_HEADINGS = frozenset(("related skills",))

CANONICAL_BANG_TEMPLATE = (
    'cat "$(dirname "${CLAUDE_SKILL_DIR}")/<skill>.preferences.md" '
    '"${CLAUDE_PROJECT_DIR}/.agents/skills/<skill>.preferences.md" 2>/dev/null || true'
)


@dataclass(frozen=True)
class LintSettings:
    """Merged settings for ``skill-lint``."""

    skills_dir: str = "skills"
    related_skills: bool = True
    umbrella_skills: Tuple[str, ...] = ()
    preferences_section: bool = True
    preferences_schema: bool = True
    router_core_invariants: bool = True


@dataclass(frozen=True)
class SkillDocument:
    """Immutable in-memory representation of one skill folder for linting."""

    name: str
    skill_md: Optional[str] = None
    claude_harness_md: Optional[str] = None
    defaults_md: Optional[str] = None
    sibling_prefs_md: Optional[str] = None


@dataclass(frozen=True)
class LintProblem:
    """One lint finding in ``<skill>: <message> (<rule>)`` format."""

    skill: str
    message: str
    rule: str

    def format_line(self) -> str:
        return f"{self.skill}: {self.message} ({self.rule})"


@dataclass(frozen=True)
class MarkdownSection:
    """A heading-delimited section of a Markdown document."""

    title: str
    level: int
    lines: Tuple[str, ...]
    non_code_lines: Tuple[str, ...]


# ---- pure core


def settings_from_dict(raw: Mapping[str, object]) -> LintSettings:
    """Build ``LintSettings`` from a parsed ``settings.json`` mapping."""
    lint_raw = raw.get("lint")
    lint_tbl = lint_raw if isinstance(lint_raw, Mapping) else MappingProxyType({})
    umbrella_raw = lint_tbl.get("umbrella-skills", ())
    umbrella = (
        tuple(str(item) for item in umbrella_raw)
        if isinstance(umbrella_raw, Sequence) and not isinstance(umbrella_raw, str)
        else ()
    )
    return LintSettings(
        skills_dir=str(raw.get("skills-dir", "skills")),
        related_skills=bool(lint_tbl.get("related-skills", True)),
        umbrella_skills=umbrella,
        preferences_section=bool(lint_tbl.get("preferences-section", True)),
        preferences_schema=bool(lint_tbl.get("preferences-schema", True)),
        router_core_invariants=bool(lint_tbl.get("router-core-invariants", True)),
    )


def strip_frontmatter(text: str) -> str:
    """Remove leading YAML frontmatter delimited by ``---`` lines, if present."""
    lines = text.splitlines()
    if not lines or lines[0].rstrip("\r") != "---":
        return text
    end_idx = next(
        (idx for idx, line in enumerate(lines[1:], 1) if line.rstrip("\r") == "---"),
        None,
    )
    if end_idx is None:
        return text
    return "\n".join(lines[end_idx + 1 :])


def parse_sections(body: str) -> Tuple[Tuple[str, ...], Tuple[MarkdownSection, ...]]:
    """Split Markdown ``body`` into preamble non-code lines and heading sections.

    Tracks fenced code blocks (````` or ``~~~``) so headings inside fences are
    never treated as section boundaries.
    """
    lines = body.splitlines()
    in_fence = False
    fence_char = ""
    fence_len = 0

    preamble_non_code: list[str] = []
    sections: list[tuple[str, int, list[str], list[str]]] = []

    for raw_line in lines:
        line = raw_line.rstrip("\r")
        fence_match = FENCE_RE.match(line)
        if fence_match is not None:
            marker = fence_match.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker[0]
                fence_len = len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len:
                in_fence = False
                fence_char = ""
                fence_len = 0
            if sections:
                sections[-1][2].append(line)
            continue

        if not in_fence:
            heading_match = HEADING_RE.match(line)
            if heading_match is not None:
                level = len(heading_match.group(1))
                title = heading_match.group(2).strip()
                sections.append((title, level, [], []))
                continue

        if sections:
            sections[-1][2].append(line)
            if not in_fence:
                sections[-1][3].append(line)
        elif not in_fence:
            preamble_non_code.append(line)

    frozen_sections = tuple(
        MarkdownSection(
            title=title,
            level=level,
            lines=tuple(all_lines),
            non_code_lines=tuple(nc_lines),
        )
        for title, level, all_lines, nc_lines in sections
    )
    return (tuple(preamble_non_code), frozen_sections)


def _find_section(
    sections: Tuple[MarkdownSection, ...], target_titles: frozenset
) -> Optional[Tuple[int, MarkdownSection]]:
    return next(
        (
            (idx, sec)
            for idx, sec in enumerate(sections)
            if sec.title.strip().lower() in target_titles
        ),
        None,
    )


def _section_span_indices(sections: Tuple[MarkdownSection, ...], start_idx: int) -> frozenset:
    """Indices belonging to ``sections[start_idx]`` and any nested subsections."""
    base_level = sections[start_idx].level
    indices = [start_idx]
    for idx in range(start_idx + 1, len(sections)):
        if sections[idx].level <= base_level:
            break
        indices.append(idx)
    return frozenset(indices)


def _mentions_skill(text: str, candidate: str) -> bool:
    """Return True when ``candidate`` appears as a skill name token in ``text``.

    Ignores occurrences inside paths or URLs (preceded by ``/``) or filename
    stems (followed by ``.`` such as ``<skill>.preferences.md``).
    """
    pattern = re.compile(
        r"(?<![a-z0-9_./-])" + re.escape(candidate) + r"(?![a-z0-9_.-])"
    )
    return pattern.search(text) is not None


def check_related_skills(
    doc: SkillDocument, candidate_umbrellas: frozenset
) -> Tuple[LintProblem, ...]:
    """Check that every umbrella skill mentioned in ``SKILL.md`` is in ``## Related skills``."""
    if doc.skill_md is None:
        return ()

    targets = tuple(sorted(name for name in candidate_umbrellas if name != doc.name))
    if not targets:
        return ()

    body = strip_frontmatter(doc.skill_md)
    preamble_nc, sections = parse_sections(body)
    related_hit = _find_section(sections, RELATED_SKILLS_HEADINGS)

    related_indices = (
        _section_span_indices(sections, related_hit[0])
        if related_hit is not None
        else frozenset()
    )

    outside_lines = preamble_nc + tuple(
        line
        for idx, sec in enumerate(sections)
        if idx not in related_indices
        for line in sec.non_code_lines
    )
    outside_text = "\n".join(outside_lines)

    related_text = (
        "\n".join(
            line
            for idx in sorted(related_indices)
            for line in sections[idx].non_code_lines
        )
        if related_hit is not None
        else ""
    )

    mentioned = tuple(target for target in targets if _mentions_skill(outside_text, target))
    if not mentioned:
        return ()

    if related_hit is None:
        return tuple(
            LintProblem(
                skill=doc.name,
                message=(
                    f"SKILL.md mentions umbrella skill `{target}` without a "
                    "`## Related skills` section"
                ),
                rule="related-skills",
            )
            for target in mentioned
        )

    return tuple(
        LintProblem(
            skill=doc.name,
            message=(
                f"SKILL.md mentions umbrella skill `{target}` without listing it "
                "in `## Related skills`"
            ),
            rule="related-skills",
        )
        for target in mentioned
        if not _mentions_skill(related_text, target)
    )


def _extract_bang_commands(lines: Tuple[str, ...]) -> Tuple[str, ...]:
    return tuple(
        match.group(1)
        for line in lines
        for match in (BANG_COMMAND_RE.match(line.strip()),)
        if match is not None
    )


def _check_bang_lines(
    skill: str, source_label: str, lines: Tuple[str, ...]
) -> Tuple[LintProblem, ...]:
    expected = CANONICAL_BANG_TEMPLATE.replace("<skill>", skill)
    commands = _extract_bang_commands(lines)
    return tuple(
        LintProblem(
            skill=skill,
            message=(
                f"{source_label} preferences `!` command does not match the "
                "standard preferences-section template"
            ),
            rule="preferences-section",
        )
        for cmd in commands
        if cmd != expected
    )


def check_preferences_section(doc: SkillDocument) -> Tuple[LintProblem, ...]:
    """Validate that a skill's preferences section matches the standard format."""
    if doc.skill_md is None:
        return ()

    body = strip_frontmatter(doc.skill_md)
    _, sections = parse_sections(body)
    pref_hit = _find_section(sections, PREFERENCES_HEADINGS)

    harness_pref_lines: Tuple[str, ...] = ()
    if doc.claude_harness_md is not None:
        _, h_sections = parse_sections(strip_frontmatter(doc.claude_harness_md))
        h_hit = _find_section(h_sections, PREFERENCES_HEADINGS)
        if h_hit is not None:
            h_indices = _section_span_indices(h_sections, h_hit[0])
            harness_pref_lines = tuple(
                line for idx in sorted(h_indices) for line in h_sections[idx].non_code_lines
            )

    has_defaults = doc.defaults_md is not None
    has_section = pref_hit is not None

    if not has_defaults and not has_section and not harness_pref_lines:
        return ()

    problems: list[LintProblem] = []

    if has_defaults and not has_section:
        problems.append(
            LintProblem(
                skill=doc.name,
                message=(
                    "ships preferences.defaults.md without a `## Your preferences` "
                    "(or `## Preferences`) section in SKILL.md"
                ),
                rule="preferences-section",
            )
        )

    if has_section and not has_defaults:
        problems.append(
            LintProblem(
                skill=doc.name,
                message=(
                    "SKILL.md has a preferences section without a declared "
                    "preferences.defaults.md schema"
                ),
                rule="preferences-section",
            )
        )

    if pref_hit is not None:
        span_indices = _section_span_indices(sections, pref_hit[0])
        sec_non_code = tuple(
            line for idx in sorted(span_indices) for line in sections[idx].non_code_lines
        )
        sec_text = "\n".join(sec_non_code)

        expected_user_file = f"{doc.name}.preferences.md"
        expected_project_file = f".agents/skills/{doc.name}.preferences.md"

        referenced_files = tuple(sorted(set(PREFS_FILE_REF_RE.findall(sec_text))))
        for ref_skill in referenced_files:
            if ref_skill != doc.name:
                problems.append(
                    LintProblem(
                        skill=doc.name,
                        message=(
                            f"preferences section references `{ref_skill}.preferences.md` "
                            f"instead of `{expected_user_file}`"
                        ),
                        rule="preferences-section",
                    )
                )

        if expected_user_file not in sec_text:
            problems.append(
                LintProblem(
                    skill=doc.name,
                    message=(
                        f"preferences section does not reference `{expected_user_file}`"
                    ),
                    rule="preferences-section",
                )
            )
        if expected_project_file not in sec_text:
            problems.append(
                LintProblem(
                    skill=doc.name,
                    message=(
                        f"preferences section does not reference `{expected_project_file}`"
                    ),
                    rule="preferences-section",
                )
            )

        problems.extend(_check_bang_lines(doc.name, "SKILL.md", sec_non_code))

    if harness_pref_lines:
        problems.extend(
            _check_bang_lines(doc.name, "harness/claude-code.md", harness_pref_lines)
        )

    return tuple(problems)


def _extract_inline_pref_keys(section_lines: Tuple[str, ...]) -> Tuple[Tuple[str, str], ...]:
    """Extract ``(norm_key, display_key)`` pairs from ``- Key: value`` lines in a preferences section.

    Reads both fenced code blocks (where skills display default preferences)
    and bare bullet lines, skipping prose sentences and comments.
    """
    in_fence = False
    fence_char = ""
    fence_len = 0
    found: list[tuple[str, str]] = []

    for line in section_lines:
        stripped = line.strip()
        fence_match = FENCE_RE.match(line)
        if fence_match is not None:
            marker = fence_match.group(1)
            if not in_fence:
                in_fence = True
                fence_char = marker[0]
                fence_len = len(marker)
            elif marker[0] == fence_char and len(marker) >= fence_len:
                in_fence = False
                fence_char = ""
                fence_len = 0
            continue

        if not stripped or stripped.startswith("#") or stripped.startswith("!"):
            continue

        # Only parse bullet lines (`- Key: value` or `* Key: value`) inside the
        # preferences section so prose sentences containing colons are ignored.
        if not (stripped.startswith("- ") or stripped.startswith("* ")):
            continue
        cleaned = INLINE_META_RE.sub("", line).rstrip()
        match = PREF_LINE_RE.match(cleaned)
        if match is None:
            continue
        display_key = match.group(1).strip().strip("`")
        key = norm_key(display_key)
        if key:
            found.append((key, display_key))

    return tuple(found)


def check_preferences_schema(doc: SkillDocument) -> Tuple[LintProblem, ...]:
    """Validate ``preferences.defaults.md`` schema and refuse unknown keys."""
    if doc.defaults_md is None:
        return ()

    schema: PreferenceSchema = parse_schema(doc.defaults_md)
    problems: list[LintProblem] = []

    if not schema.fields:
        problems.append(
            LintProblem(
                skill=doc.name,
                message="preferences.defaults.md declares no preference keys",
                rule="preferences-schema",
            )
        )

    for dup in schema.duplicate_keys:
        problems.append(
            LintProblem(
                skill=doc.name,
                message=f"preferences.defaults.md declares duplicate key `{dup}`",
                rule="preferences-schema",
            )
        )

    for err in schema.schema_errors:
        problems.append(
            LintProblem(
                skill=doc.name,
                message=f"preferences.defaults.md {err}",
                rule="preferences-schema",
            )
        )

    field_map = schema.field_map()

    # Verify every `- Key: value` documented in SKILL.md's preferences section
    # is declared in preferences.defaults.md (refuse unknown keys).
    if doc.skill_md is not None:
        _, sections = parse_sections(strip_frontmatter(doc.skill_md))
        pref_hit = _find_section(sections, PREFERENCES_HEADINGS)
        if pref_hit is not None:
            span_indices = _section_span_indices(sections, pref_hit[0])
            sec_all_lines = tuple(
                line for idx in sorted(span_indices) for line in sections[idx].lines
            )
            seen_unknown: set[str] = set()
            for key, display_key in _extract_inline_pref_keys(sec_all_lines):
                if key not in field_map and key not in seen_unknown:
                    seen_unknown.add(key)
                    problems.append(
                        LintProblem(
                            skill=doc.name,
                            message=(
                                f"SKILL.md preferences section uses unknown key "
                                f"`{display_key}` not declared in preferences.defaults.md"
                            ),
                            rule="preferences-schema",
                        )
                    )

    # Validate any sibling `<skill>.preferences.md` file against the schema.
    if doc.sibling_prefs_md is not None:
        issues = validate_preferences(
            schema,
            user_text=doc.sibling_prefs_md,
            skill=doc.name,
        )
        for issue in issues:
            problems.append(
                LintProblem(
                    skill=doc.name,
                    message=issue.message,
                    rule="preferences-schema",
                )
            )

    return tuple(problems)


def check_router_core_invariants(doc: SkillDocument) -> Tuple[LintProblem, ...]:
    """Require router skills linking to ``references/`` to inline core invariants."""
    if doc.skill_md is None:
        return ()

    body = strip_frontmatter(doc.skill_md)
    preamble_nc, sections = parse_sections(body)
    all_non_code = preamble_nc + tuple(
        line for sec in sections for line in sec.non_code_lines
    )

    if not any(REFERENCES_LINK_RE.search(line) for line in all_non_code):
        return ()

    core_idx = next(
        (
            idx
            for idx, sec in enumerate(sections)
            if CORE_INVARIANTS_HEADING_RE.search(sec.title) is not None
        ),
        None,
    )
    if core_idx is None:
        return (
            LintProblem(
                skill=doc.name,
                message=(
                    "router SKILL.md links to `references/` without an inline "
                    "`## Core invariants` section"
                ),
                rule="router-core-invariants",
            ),
        )

    span_indices = _section_span_indices(sections, core_idx)
    span_lines = tuple(
        line for idx in sorted(span_indices) for line in sections[idx].non_code_lines
    )
    if not any(BULLET_LINE_RE.match(line) for line in span_lines):
        return (
            LintProblem(
                skill=doc.name,
                message=(
                    "router SKILL.md `## Core invariants` section contains no "
                    "bullet rules"
                ),
                rule="router-core-invariants",
            ),
        )

    return ()


def lint_skills(
    docs: Tuple[SkillDocument, ...], settings: LintSettings
) -> Tuple[LintProblem, ...]:
    """Run all enabled ``skill-lint`` rules over ``docs``."""
    if not docs:
        return (
            LintProblem(
                skill=settings.skills_dir,
                message="holds no skill folder",
                rule="skills-exist",
            ),
        )

    candidate_umbrellas = frozenset(settings.umbrella_skills) | frozenset(
        doc.name for doc in docs
    )

    problems: list[LintProblem] = []
    for doc in docs:
        if settings.related_skills:
            problems.extend(check_related_skills(doc, candidate_umbrellas))
        if settings.preferences_section:
            problems.extend(check_preferences_section(doc))
        if settings.preferences_schema:
            problems.extend(check_preferences_schema(doc))
        if settings.router_core_invariants:
            problems.extend(check_router_core_invariants(doc))

    return tuple(problems)


# ---- thin I/O shell


def _read_optional(path: str) -> Optional[str]:
    if not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def load_skills(skills_dir: str) -> Tuple[SkillDocument, ...]:
    """Read all non-hidden skill folders under ``skills_dir`` into ``SkillDocument`` tuples."""
    if not os.path.isdir(skills_dir):
        return ()
    docs: list[SkillDocument] = []
    for entry in sorted(os.listdir(skills_dir)):
        if entry.startswith(".") or entry == "__pycache__":
            continue
        full = os.path.join(skills_dir, entry)
        if not os.path.isdir(full) or os.path.islink(full):
            continue
        docs.append(
            SkillDocument(
                name=entry,
                skill_md=_read_optional(os.path.join(full, "SKILL.md")),
                claude_harness_md=_read_optional(
                    os.path.join(full, "harness", "claude-code.md")
                ),
                defaults_md=_read_optional(os.path.join(full, "preferences.defaults.md")),
                sibling_prefs_md=_read_optional(
                    os.path.join(skills_dir, f"{entry}.preferences.md")
                ),
            )
        )
    return tuple(docs)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="skill-lint",
        description="Lint skill Related skills completeness and preference schemas.",
    )
    parser.add_argument(
        "--settings",
        default="",
        help="Path to merged settings.json produced by lib/skill-checks.nix.",
    )
    parser.add_argument(
        "skills_dir",
        metavar="SKILLS_DIR",
        help="Directory holding one folder per skill.",
    )
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    if args.settings:
        with open(args.settings, encoding="utf-8") as handle:
            settings = settings_from_dict(json.load(handle))
    else:
        settings = LintSettings()

    docs = load_skills(args.skills_dir)
    problems = lint_skills(docs, settings)
    if problems:
        for problem in problems:
            print(problem.format_line())
        return 1

    print(f"skill-lint: every skill under {args.skills_dir} passes")
    return 0


if __name__ == "__main__":
    sys.exit(main())
