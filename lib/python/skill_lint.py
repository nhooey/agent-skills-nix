"""Unified skill linter for skill structure, preference schemas, and anti-bloat guards.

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
- ``cross-layer-duplication``: detects duplicated prose sentences or high
  token n-gram overlap repeated across distinct layers of the same skill
  (``SKILL.md``, ``references/*.md``, and ``harness/*.md``), ignoring code
  blocks, frontmatter, headings, table delimiters, and short boilerplate
  links/routing lines.
- ``harness-specificity``: inspects every ``harness/<vendor>.md`` file
  (``antigravity.md``, ``claude-code.md``, ``codex.md``, ``opencode.md``)
  and fails sections/paragraphs that duplicate general prose from
  ``SKILL.md``/``references/*.md`` or lack any vendor-specific identifier
  for that vendor.
"""

from __future__ import annotations

import argparse
import functools
import json
import os
import re
import sys
from collections.abc import Callable, Mapping, Sequence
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
HR_RE = re.compile(r"^\s*(?:---+|\*\*\*+|___+)\s*$")
TABLE_SEP_RE = re.compile(r"^\s*\|?(?:\s*:?-+:?\s*\|)+\s*:?-+:?\s*\|?\s*$")
ROUTING_TABLE_ROW_RE = re.compile(r"^\s*\|.*\]\([^)]*\.md(?:#[^)]*)?\).*\|?\s*$")
ROUTING_BULLET_RE = re.compile(
    r"^\s*[-*+]\s+(?:\*\*)?\[[^\]]+\]\([^)]+\.md(?:#[^)]*)?\)"
)
BARE_LINK_LINE_RE = re.compile(r"^\s*(?:[-*+]\s+)?\[[^\]]+\]\([^)]+\)\s*\.?\s*$")
LIST_PREFIX_RE = re.compile(r"^\s*(?:[-*+]|\d+\.)\s+")
BOLD_LEADIN_RE = re.compile(r"^\*\*[^*]+:\*\*\s*")
MD_LINK_RE = re.compile(r"\[([^\]]+)\]\(([^)]+)\)")
INLINE_CODE_RE = re.compile(r"`[^`\n]+`")
INLINE_CODE_UNWRAP_RE = re.compile(r"`([^`\n]+)`")
EMPHASIS_RE = re.compile(r"[*_~]+")
WORD_RE = re.compile(r"[a-z0-9]+(?:[-_'][a-z0-9]+)*")
SENTENCE_SPLIT_RE = re.compile(r"(?<=[.!?])\s+(?=[A-Z`\"'\[\(])")

PREFERENCES_HEADINGS = frozenset(("your preferences", "preferences"))
RELATED_SKILLS_HEADINGS = frozenset(("related skills",))
PREFERENCES_SECTION_RE = re.compile(
    r"^(?:your\s+preferences|preferences|dynamic\s+preferences\s+injection|"
    r"preferences\s+injection|automatic\s+preference\s+loading)$",
    re.IGNORECASE,
)
PREF_BOILERPLATE_RE = re.compile(
    r"\.preferences\.md\b|"
    r"\boverrides?\s+(?:the\s+)?user(?:'s|\s+preferences|\s+file)?\b.*"
    r"\boverrides?\s+(?:this\s+skill's\s+|the\s+)?defaults?\b",
    re.IGNORECASE,
)
RELATED_BOILERPLATE_RE = re.compile(
    r"\bload\s+(?:it|an\s+installed\s+peer)\s+without\s+asking\b|"
    r"\bask\s+(?:before\s+installing|whether\s+to\s+install)\b",
    re.IGNORECASE,
)

LAYER_KIND_RULES: Tuple[Tuple[str, str], ...] = (
    ("references/", "references"),
    ("harness/", "harness"),
)

_HARNESS_VENDOR_VOCAB_SPECS: Tuple[
    Tuple[str, Tuple[Tuple[str, int], ...]], ...
] = (
    (
        "antigravity",
        tuple(
            (pat, re.IGNORECASE)
            for pat in (
                r"\bantigravity\b",
                r"\bagy\b",
                r"\bantigravity-cli\b",
                r"\.gemini/antigravity",
                r"\brun_command\b",
                r"\bask_question\b",
                r"\bread_file\b",
                r"\bwrite_file\b",
                r"\bedit_file\b",
                r"\binvoke_subagent\b",
                r"\bsend_message\b",
                r"\bmanage_task\b",
                r"\bmanage_subagents\b",
                r"\bbypasssandbox\b",
                r"\bwaitmsbeforeasync\b",
                r"\bisdaemon\b",
                r"\btoolsummary\b",
                r"\bconversationid\b",
                r"\bantigravity_ls_address\b",
                r"\bantigravity_csrf_token\b",
                r"\b--remote-agent\b",
                r"\bremote-agent\b",
                r"\b--print-timeout\b",
                r"\b--dangerously-skip-permissions\b",
                r"\b--disable-slash-commands\b",
                r"\bcommand\([^)]+\)",
            )
        ),
    ),
    (
        "claude-code",
        tuple(
            (pat, re.IGNORECASE)
            for pat in (
                r"\bclaude\b",
                r"\bclaude-code\b",
                r"\bclaude\.md\b",
                r"\.claude/",
                r"\bclaude_skill_dir\b",
                r"\bclaude_project_dir\b",
                r"\bclaude_env_file\b",
                r"\bclaude_plugin_data\b",
                r"\bclaude_code_\w+\b",
                r"\banthropic_api_key\b",
                r"\baskuserquestion\b",
                r"\bpretooluse\b",
                r"\bposttooluse\b",
                r"\bsessionstart\b",
                r"\bsubagentstart\b",
                r"\bsubagentstop\b",
                r"\badditionalcontext\b",
                r"\bsystemmessage\b",
                r"\bhooks-plugin\b",
                r"\bpost-edit\s+hook\b",
                r"\bedit\s+hook\b",
                r"\bsafety\s+hook\b",
                r"\bcc\s+safety\s+net\b",
                r"(?<!\w)/reload-plugins\b",
                r"\ballowed-tools\b",
                r"\bpermissions\.allow\b",
                r"\bmcp__claude-in-chrome__\w*",
                r"\btabs_context_mcp\b",
                r"\btabs_create_mcp\b",
                r"\bjavascript_tool\b",
                r"\bform_input\b",
                r"\bselect_browser\b",
                r"\bswitch_browser\b",
                r"\blist_connected_browsers\b",
                r"\b--permission-mode\b",
                r"\b--claude-arg\b",
                r"\b--bare\b",
                r"\b--plugin-dir\b",
                r"\b--max-budget-usd\b",
            )
        )
        + (
            (r"`Monitor`", 0),
            (r"\bMonitor\s+(?:tool|loop)\b", 0),
            (r"\bBash\([^)]*\)", 0),
            (r"^!`", re.MULTILINE),
        ),
    ),
    (
        "codex",
        tuple(
            (pat, re.IGNORECASE)
            for pat in (
                r"\bcodex\b",
                r"\.codex/",
                r"\b--approve-for-me\b",
                r"\bworkspace-write\b",
                r"\bdanger-full-access\b",
                r"\b--dangerously-bypass-approvals-and-sandbox\b",
                r"\b--output-last-message\b",
                r"\b--output-schema\b",
                r"\b--ephemeral\b",
            )
        ),
    ),
    (
        "opencode",
        tuple(
            (pat, re.IGNORECASE)
            for pat in (
                r"\bopencode\b",
                r"\.opencode/",
                r"\bopencode\.json\b",
            )
        ),
    ),
)

HARNESS_VENDOR_VOCABULARIES: Mapping[str, Tuple[re.Pattern[str], ...]] = (
    MappingProxyType(
        {
            vendor: tuple(re.compile(pattern, flags) for pattern, flags in specs)
            for vendor, specs in _HARNESS_VENDOR_VOCAB_SPECS
        }
    )
)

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
    cross_layer_duplication: bool = True
    duplicate_sentence_min_words: int = 10
    min_duplicate_sentences: int = 2
    max_cross_layer_overlap_percent: int = 25
    overlap_ngram_size: int = 5
    min_shared_ngrams: int = 8
    harness_specificity: bool = True
    harness_min_section_words: int = 20
    harness_max_base_overlap_percent: int = 40


@dataclass(frozen=True)
class SkillDocument:
    """Immutable in-memory representation of one skill folder for linting."""

    name: str
    skill_md: Optional[str] = None
    claude_harness_md: Optional[str] = None
    defaults_md: Optional[str] = None
    sibling_prefs_md: Optional[str] = None
    reference_files: Tuple[Tuple[str, str], ...] = ()
    harness_files: Tuple[Tuple[str, str], ...] = ()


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


@dataclass(frozen=True)
class ProseUnit:
    """Normalized paragraph or bullet prose block extracted from Markdown."""

    tokens: Tuple[str, ...]
    prose_tokens: Tuple[str, ...]
    raw: str


@dataclass(frozen=True)
class HarnessSection:
    """Top-level section (H2 + nested H3s, or preamble) of a harness file."""

    title: str
    is_preferences: bool
    full_text: str
    non_code_text: str
    paragraphs: Tuple[ProseUnit, ...]


@dataclass(frozen=True)
class _FenceState:
    in_fence: bool = False
    char: str = ""
    length: int = 0


@dataclass(frozen=True)
class _ProseFoldState:
    fence: _FenceState = _FenceState()
    pref_level: Optional[int] = None
    current: Tuple[str, ...] = ()
    blocks: Tuple[str, ...] = ()


@dataclass(frozen=True)
class _HarnessFoldState:
    fence: _FenceState = _FenceState()
    h1_title: str = ""
    preamble_all: Tuple[str, ...] = ()
    preamble_nc: Tuple[str, ...] = ()
    sections: Tuple[Tuple[str, Tuple[str, ...], Tuple[str, ...]], ...] = ()


# ---- pure core


def _int_setting(table: Mapping[str, object], key: str, default: int) -> int:
    value = table.get(key, default)
    return value if isinstance(value, int) and not isinstance(value, bool) else default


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
        cross_layer_duplication=bool(lint_tbl.get("cross-layer-duplication", True)),
        duplicate_sentence_min_words=_int_setting(
            lint_tbl, "duplicate-sentence-min-words", 10
        ),
        min_duplicate_sentences=_int_setting(lint_tbl, "min-duplicate-sentences", 2),
        max_cross_layer_overlap_percent=_int_setting(
            lint_tbl, "max-cross-layer-overlap-percent", 25
        ),
        overlap_ngram_size=_int_setting(lint_tbl, "overlap-ngram-size", 5),
        min_shared_ngrams=_int_setting(lint_tbl, "min-shared-ngrams", 8),
        harness_specificity=bool(lint_tbl.get("harness-specificity", True)),
        harness_min_section_words=_int_setting(
            lint_tbl, "harness-min-section-words", 20
        ),
        harness_max_base_overlap_percent=_int_setting(
            lint_tbl, "harness-max-base-overlap-percent", 40
        ),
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


def _step_fence(state: _FenceState, line: str) -> Tuple[_FenceState, bool]:
    """Update fence state for ``line``, returning ``(next_state, is_delimiter)``."""
    match = FENCE_RE.match(line)
    if match is None:
        return (state, False)
    marker = match.group(1)
    if not state.in_fence:
        return (_FenceState(in_fence=True, char=marker[0], length=len(marker)), True)
    if marker[0] == state.char and len(marker) >= state.length:
        return (_FenceState(), True)
    return (state, False)


def _normalize_tokens(text: str, *, strip_inline_code: bool) -> Tuple[str, ...]:
    unlinked = MD_LINK_RE.sub(r"\1", text)
    de_coded = (
        INLINE_CODE_RE.sub(" ", unlinked)
        if strip_inline_code
        else INLINE_CODE_UNWRAP_RE.sub(r"\1", unlinked)
    )
    plain = EMPHASIS_RE.sub("", de_coded)
    return tuple(WORD_RE.findall(plain.lower()))


def _is_ignored_prose_line(line: str, stripped: str) -> bool:
    return (
        not stripped
        or HR_RE.match(stripped) is not None
        or TABLE_SEP_RE.match(stripped) is not None
        or stripped.startswith("!`")
        or (stripped.startswith("|") and stripped.endswith("|"))
        or ROUTING_TABLE_ROW_RE.match(stripped) is not None
        or ROUTING_BULLET_RE.match(line) is not None
        or BARE_LINK_LINE_RE.match(line) is not None
        or PREF_BOILERPLATE_RE.search(stripped) is not None
        or RELATED_BOILERPLATE_RE.search(stripped) is not None
    )


def _flush_prose_blocks(state: _ProseFoldState) -> Tuple[str, ...]:
    return (
        state.blocks + (" ".join(state.current),) if state.current else state.blocks
    )


def _fold_prose_line(
    skip_preferences_sections: bool,
) -> Callable[[_ProseFoldState, str], _ProseFoldState]:
    def step(state: _ProseFoldState, raw_line: str) -> _ProseFoldState:
        line = raw_line.rstrip("\r")
        next_fence, is_fence = _step_fence(state.fence, line)
        if is_fence:
            return _ProseFoldState(
                fence=next_fence,
                pref_level=state.pref_level,
                current=(),
                blocks=_flush_prose_blocks(state),
            )
        if state.fence.in_fence:
            return state

        heading = HEADING_RE.match(line)
        if heading is not None:
            level = len(heading.group(1))
            title = heading.group(2).strip()
            next_pref = (
                level
                if skip_preferences_sections
                and PREFERENCES_SECTION_RE.match(title) is not None
                else (
                    None
                    if state.pref_level is not None and level <= state.pref_level
                    else state.pref_level
                )
            )
            return _ProseFoldState(
                fence=state.fence,
                pref_level=next_pref,
                current=(),
                blocks=_flush_prose_blocks(state),
            )

        if state.pref_level is not None:
            return state

        stripped = line.strip()
        if _is_ignored_prose_line(line, stripped):
            return _ProseFoldState(
                fence=state.fence,
                pref_level=state.pref_level,
                current=(),
                blocks=_flush_prose_blocks(state),
            )

        if LIST_PREFIX_RE.match(line) is not None:
            return _ProseFoldState(
                fence=state.fence,
                pref_level=state.pref_level,
                current=(LIST_PREFIX_RE.sub("", stripped),),
                blocks=_flush_prose_blocks(state),
            )

        return _ProseFoldState(
            fence=state.fence,
            pref_level=state.pref_level,
            current=state.current + (stripped,),
            blocks=state.blocks,
        )

    return step


def _extract_prose_units_from_lines(
    lines: Tuple[str, ...], *, skip_preferences_sections: bool
) -> Tuple[ProseUnit, ...]:
    final = functools.reduce(
        _fold_prose_line(skip_preferences_sections), lines, _ProseFoldState()
    )
    raw_blocks = _flush_prose_blocks(final)
    return tuple(
        ProseUnit(tokens=tokens, prose_tokens=prose_tokens, raw=cleaned)
        for block in raw_blocks
        for cleaned in (BOLD_LEADIN_RE.sub("", block),)
        for tokens in (_normalize_tokens(cleaned, strip_inline_code=False),)
        for prose_tokens in (_normalize_tokens(cleaned, strip_inline_code=True),)
        if tokens
    )


def extract_prose_units(
    text: str, *, skip_preferences_sections: bool = True
) -> Tuple[ProseUnit, ...]:
    """Extract normalized non-boilerplate prose paragraphs/bullets from Markdown."""
    body = strip_frontmatter(text)
    return _extract_prose_units_from_lines(
        tuple(body.splitlines()),
        skip_preferences_sections=skip_preferences_sections,
    )


def extract_prose_sentences(
    units: Tuple[ProseUnit, ...], min_words: int
) -> frozenset[Tuple[str, ...]]:
    """Extract normalized prose sentences of at least ``min_words`` tokens."""
    if min_words <= 0:
        return frozenset()
    return frozenset(
        tokens
        for unit in units
        for part in SENTENCE_SPLIT_RE.split(unit.raw)
        if PREF_BOILERPLATE_RE.search(part) is None
        and RELATED_BOILERPLATE_RE.search(part) is None
        for tokens in (_normalize_tokens(part, strip_inline_code=False),)
        if len(tokens) >= min_words
    )


def _token_ngrams(
    tokens: Tuple[str, ...], n: int
) -> frozenset[Tuple[str, ...]]:
    if n <= 0 or len(tokens) < n:
        return frozenset()
    return frozenset(tokens[idx : idx + n] for idx in range(len(tokens) - n + 1))


def _units_ngrams(
    units: Tuple[ProseUnit, ...], n: int, *, use_prose_tokens: bool
) -> frozenset[Tuple[str, ...]]:
    if n <= 0:
        return frozenset()
    return frozenset(
        gram
        for unit in units
        for gram in _token_ngrams(
            unit.prose_tokens if use_prose_tokens else unit.tokens, n
        )
    )


def _layer_kind(rel_path: str) -> str:
    if rel_path == "SKILL.md":
        return "skill"
    return next(
        (kind for prefix, kind in LAYER_KIND_RULES if rel_path.startswith(prefix)),
        "other",
    )


def _all_harness_files(doc: SkillDocument) -> Tuple[Tuple[str, str], ...]:
    existing = frozenset(rel for rel, _ in doc.harness_files)
    extra = (
        (("harness/claude-code.md", doc.claude_harness_md),)
        if doc.claude_harness_md is not None
        and "harness/claude-code.md" not in existing
        else ()
    )
    return tuple(sorted(doc.harness_files + extra, key=lambda item: item[0]))


def _all_layer_files(doc: SkillDocument) -> Tuple[Tuple[str, str], ...]:
    skill_entry = (("SKILL.md", doc.skill_md),) if doc.skill_md is not None else ()
    return tuple(
        sorted(
            skill_entry + doc.reference_files + _all_harness_files(doc),
            key=lambda item: item[0],
        )
    )


def check_cross_layer_duplication(
    doc: SkillDocument, settings: LintSettings
) -> Tuple[LintProblem, ...]:
    """Flag duplicated sentences or high n-gram overlap across distinct skill layers."""
    layer_files = _all_layer_files(doc)
    if len(layer_files) < 2:
        return ()

    prepared = tuple(
        (
            rel_path,
            _layer_kind(rel_path),
            extract_prose_sentences(units, settings.duplicate_sentence_min_words),
            _units_ngrams(
                units, settings.overlap_ngram_size, use_prose_tokens=False
            ),
        )
        for rel_path, content in layer_files
        for units in (extract_prose_units(content, skip_preferences_sections=True),)
    )

    def pair_problems(
        left: Tuple[str, str, frozenset[Tuple[str, ...]], frozenset[Tuple[str, ...]]],
        right: Tuple[str, str, frozenset[Tuple[str, ...]], frozenset[Tuple[str, ...]]],
    ) -> Tuple[LintProblem, ...]:
        rel_a, _, sents_a, ngrams_a = left
        rel_b, _, sents_b, ngrams_b = right
        dup_count = len(sents_a & sents_b)
        sent_finding = (
            (
                LintProblem(
                    skill=doc.name,
                    message=(
                        f"{rel_a} and {rel_b} duplicate {dup_count} prose "
                        "sentence(s) across layers"
                    ),
                    rule="cross-layer-duplication",
                ),
            )
            if settings.min_duplicate_sentences > 0
            and dup_count >= settings.min_duplicate_sentences
            else ()
        )

        denom = min(len(ngrams_a), len(ngrams_b))
        shared = len(ngrams_a & ngrams_b)
        overlap_finding = (
            (
                LintProblem(
                    skill=doc.name,
                    message=(
                        f"{rel_a} and {rel_b} share "
                        f"{round(100 * shared / denom)}% prose "
                        f"{settings.overlap_ngram_size}-gram overlap across layers "
                        f"(limit {settings.max_cross_layer_overlap_percent}%)"
                    ),
                    rule="cross-layer-duplication",
                ),
            )
            if settings.max_cross_layer_overlap_percent > 0
            and denom > 0
            and shared >= settings.min_shared_ngrams
            and shared * 100 >= settings.max_cross_layer_overlap_percent * denom
            else ()
        )
        return sent_finding + overlap_finding

    return tuple(
        problem
        for idx, left in enumerate(prepared)
        for right in prepared[idx + 1 :]
        if left[1] != right[1]
        for problem in pair_problems(left, right)
    )


def _append_harness_section_line(
    sections: Tuple[Tuple[str, Tuple[str, ...], Tuple[str, ...]], ...],
    line: str,
    *,
    include_non_code: bool,
) -> Tuple[Tuple[str, Tuple[str, ...], Tuple[str, ...]], ...]:
    title, all_lines, nc_lines = sections[-1]
    updated = (
        title,
        all_lines + (line,),
        nc_lines + (line,) if include_non_code else nc_lines,
    )
    return sections[:-1] + (updated,)


def _fold_harness_line(state: _HarnessFoldState, raw_line: str) -> _HarnessFoldState:
    line = raw_line.rstrip("\r")
    next_fence, is_fence = _step_fence(state.fence, line)
    if is_fence:
        return (
            _HarnessFoldState(
                fence=next_fence,
                h1_title=state.h1_title,
                preamble_all=state.preamble_all,
                preamble_nc=state.preamble_nc,
                sections=_append_harness_section_line(
                    state.sections, line, include_non_code=False
                ),
            )
            if state.sections
            else _HarnessFoldState(
                fence=next_fence,
                h1_title=state.h1_title,
                preamble_all=state.preamble_all + (line,),
                preamble_nc=state.preamble_nc,
                sections=state.sections,
            )
        )

    if not state.fence.in_fence:
        heading = HEADING_RE.match(line)
        if heading is not None:
            level = len(heading.group(1))
            title = heading.group(2).strip()
            if level == 1 and not state.h1_title:
                return _HarnessFoldState(
                    fence=state.fence,
                    h1_title=title,
                    preamble_all=state.preamble_all,
                    preamble_nc=state.preamble_nc,
                    sections=state.sections,
                )
            if level == 2:
                return _HarnessFoldState(
                    fence=state.fence,
                    h1_title=state.h1_title,
                    preamble_all=state.preamble_all,
                    preamble_nc=state.preamble_nc,
                    sections=state.sections + ((title, (line,), ()),),
                )
            if state.sections:
                return _HarnessFoldState(
                    fence=state.fence,
                    h1_title=state.h1_title,
                    preamble_all=state.preamble_all,
                    preamble_nc=state.preamble_nc,
                    sections=_append_harness_section_line(
                        state.sections, line, include_non_code=True
                    ),
                )
            return _HarnessFoldState(
                fence=state.fence,
                h1_title=state.h1_title,
                preamble_all=state.preamble_all + (line,),
                preamble_nc=state.preamble_nc + (line,),
                sections=state.sections,
            )

    include_nc = not state.fence.in_fence
    return (
        _HarnessFoldState(
            fence=state.fence,
            h1_title=state.h1_title,
            preamble_all=state.preamble_all,
            preamble_nc=state.preamble_nc,
            sections=_append_harness_section_line(
                state.sections, line, include_non_code=include_nc
            ),
        )
        if state.sections
        else _HarnessFoldState(
            fence=state.fence,
            h1_title=state.h1_title,
            preamble_all=state.preamble_all + (line,),
            preamble_nc=(
                state.preamble_nc + (line,) if include_nc else state.preamble_nc
            ),
            sections=state.sections,
        )
    )


def parse_harness_sections(text: str) -> Tuple[HarnessSection, ...]:
    """Split a ``harness/<vendor>.md`` document into H2 sections (plus preamble)."""
    body = strip_frontmatter(text)
    final = functools.reduce(
        _fold_harness_line, body.splitlines(), _HarnessFoldState()
    )
    preamble_entry = (
        (
            HarnessSection(
                title=final.h1_title or "(preamble)",
                is_preferences=False,
                full_text="\n".join(final.preamble_all),
                non_code_text="\n".join(final.preamble_nc),
                paragraphs=_extract_prose_units_from_lines(
                    final.preamble_nc, skip_preferences_sections=False
                ),
            ),
        )
        if any(line.strip() for line in final.preamble_nc)
        else ()
    )
    section_entries = tuple(
        HarnessSection(
            title=title,
            is_preferences=PREFERENCES_SECTION_RE.match(title) is not None,
            full_text="\n".join(all_lines),
            non_code_text="\n".join(nc_lines),
            paragraphs=_extract_prose_units_from_lines(
                nc_lines, skip_preferences_sections=False
            ),
        )
        for title, all_lines, nc_lines in final.sections
    )
    return preamble_entry + section_entries


def _vendor_patterns(vendor: str) -> Tuple[re.Pattern[str], ...]:
    known = HARNESS_VENDOR_VOCABULARIES.get(vendor)
    if known is not None:
        return known
    return (re.compile(r"\b" + re.escape(vendor) + r"\b", re.IGNORECASE),)


def _matches_vendor_vocab(vendor: str, text: str) -> bool:
    return any(pattern.search(text) is not None for pattern in _vendor_patterns(vendor))


def _section_worst_base_overlap(
    section: HarnessSection,
    base_ngrams: frozenset[Tuple[str, ...]],
    settings: LintSettings,
) -> Optional[int]:
    if settings.harness_max_base_overlap_percent <= 0 or not base_ngrams:
        return None
    n = settings.overlap_ngram_size
    candidate_sets = tuple(
        ng
        for ng in (
            tuple(_token_ngrams(unit.prose_tokens, n) for unit in section.paragraphs)
            + (_units_ngrams(section.paragraphs, n, use_prose_tokens=True),)
        )
        if ng
    )
    breaches = tuple(
        round(100 * shared / len(cand))
        for cand in candidate_sets
        for shared in (len(cand & base_ngrams),)
        if shared >= settings.min_shared_ngrams
        and shared * 100 >= settings.harness_max_base_overlap_percent * len(cand)
    )
    return max(breaches) if breaches else None


def check_harness_specificity(
    doc: SkillDocument, settings: LintSettings
) -> Tuple[LintProblem, ...]:
    """Validate every ``harness/<vendor>.md`` section for vendor specificity and base duplication."""
    harness_files = _all_harness_files(doc)
    if not harness_files:
        return ()

    base_texts = (
        ((doc.skill_md,) if doc.skill_md is not None else ())
        + tuple(content for _, content in doc.reference_files)
    )
    base_units = tuple(
        unit
        for text in base_texts
        for unit in extract_prose_units(text, skip_preferences_sections=True)
    )
    base_sentences = extract_prose_sentences(
        base_units, settings.duplicate_sentence_min_words
    )
    base_ngrams = _units_ngrams(
        base_units, settings.overlap_ngram_size, use_prose_tokens=True
    )

    def check_section(
        rel_path: str, vendor: str, section: HarnessSection
    ) -> Tuple[LintProblem, ...]:
        prose_words = sum(len(unit.prose_tokens) for unit in section.paragraphs)
        vocab_problem = (
            (
                LintProblem(
                    skill=doc.name,
                    message=(
                        f"{rel_path} section `{section.title}` lacks any "
                        f"`{vendor}`-specific identifier ({prose_words} prose words)"
                    ),
                    rule="harness-specificity",
                ),
            )
            if settings.harness_min_section_words > 0
            and prose_words >= settings.harness_min_section_words
            and not _matches_vendor_vocab(vendor, section.full_text)
            else ()
        )

        if section.is_preferences or not base_texts:
            return vocab_problem

        sec_sentences = extract_prose_sentences(
            section.paragraphs, settings.duplicate_sentence_min_words
        )
        dup_count = len(sec_sentences & base_sentences)
        dup_sent_problem = (
            (
                LintProblem(
                    skill=doc.name,
                    message=(
                        f"{rel_path} section `{section.title}` duplicates "
                        f"{dup_count} prose sentence(s) from SKILL.md/references/"
                    ),
                    rule="harness-specificity",
                ),
            )
            if dup_count > 0
            else ()
        )

        worst_overlap = _section_worst_base_overlap(section, base_ngrams, settings)
        overlap_problem = (
            (
                LintProblem(
                    skill=doc.name,
                    message=(
                        f"{rel_path} section `{section.title}` overlaps "
                        f"{worst_overlap}% of prose {settings.overlap_ngram_size}-grams "
                        f"with SKILL.md/references/ "
                        f"(limit {settings.harness_max_base_overlap_percent}%)"
                    ),
                    rule="harness-specificity",
                ),
            )
            if worst_overlap is not None
            else ()
        )
        return vocab_problem + dup_sent_problem + overlap_problem

    return tuple(
        problem
        for rel_path, content in harness_files
        for vendor in (os.path.splitext(os.path.basename(rel_path))[0],)
        for section in parse_harness_sections(content)
        for problem in check_section(rel_path, vendor, section)
    )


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

    rule_checks: Tuple[
        Tuple[bool, Callable[[SkillDocument], Tuple[LintProblem, ...]]], ...
    ] = (
        (
            settings.related_skills,
            lambda doc: check_related_skills(doc, candidate_umbrellas),
        ),
        (settings.preferences_section, check_preferences_section),
        (settings.preferences_schema, check_preferences_schema),
        (settings.router_core_invariants, check_router_core_invariants),
        (
            settings.cross_layer_duplication,
            lambda doc: check_cross_layer_duplication(doc, settings),
        ),
        (
            settings.harness_specificity,
            lambda doc: check_harness_specificity(doc, settings),
        ),
    )

    return tuple(
        problem
        for doc in docs
        for enabled, runner in rule_checks
        if enabled
        for problem in runner(doc)
    )


# ---- thin I/O shell


def _read_optional(path: str) -> Optional[str]:
    if not os.path.isfile(path):
        return None
    with open(path, encoding="utf-8") as handle:
        return handle.read()


def _read_markdown_tree(skill_root: str, subdir: str) -> Tuple[Tuple[str, str], ...]:
    base_dir = os.path.join(skill_root, subdir)
    if not os.path.isdir(base_dir):
        return ()
    entries: list[Tuple[str, str]] = []
    for dirpath, dirnames, filenames in os.walk(base_dir):
        dirnames[:] = sorted(
            d for d in dirnames if not d.startswith(".") and d != "__pycache__"
        )
        for filename in sorted(filenames):
            if not filename.endswith(".md"):
                continue
            full_path = os.path.join(dirpath, filename)
            if not os.path.isfile(full_path):
                continue
            rel_path = os.path.relpath(full_path, skill_root).replace(os.sep, "/")
            with open(full_path, encoding="utf-8") as handle:
                entries.append((rel_path, handle.read()))
    return tuple(sorted(entries, key=lambda item: item[0]))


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
        harness_files = _read_markdown_tree(full, "harness")
        claude_md = next(
            (content for rel, content in harness_files if rel == "harness/claude-code.md"),
            None,
        )
        docs.append(
            SkillDocument(
                name=entry,
                skill_md=_read_optional(os.path.join(full, "SKILL.md")),
                claude_harness_md=claude_md,
                defaults_md=_read_optional(os.path.join(full, "preferences.defaults.md")),
                sibling_prefs_md=_read_optional(
                    os.path.join(skills_dir, f"{entry}.preferences.md")
                ),
                reference_files=_read_markdown_tree(full, "references"),
                harness_files=harness_files,
            )
        )
    return tuple(docs)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="skill-lint",
        description=(
            "Lint skill Related skills completeness, preference schemas, "
            "router core invariants, cross-layer duplication, and harness specificity."
        ),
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
