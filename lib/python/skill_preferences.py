"""Unified preferences resolver and schema validator for agent skills.

Pure functional core over immutable values with a thin CLI/file-reading shell.
Uses Python 3.9+ standard library only and is ``python3 -I -S`` compatible.

Resolution precedence (highest to lowest):
1. Managed hook modes (``AGENT_HOOK_MODES`` JSON or explicit ``managed`` mapping)
2. Project ``.agents/skills/<skill>.preferences.md``
3. User ``<skills dir>/<skill>.preferences.md`` (default ``~/.agents/skills``)
4. Skill ``preferences.defaults.md``

Preference lines use case-insensitive ``- Key: value`` syntax; the last
occurrence within a file wins. Mode words normalize ``deny`` (legacy alias)
to ``block``, yielding ``off`` | ``remind`` | ``block``.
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

MODE_WORDS = frozenset(("off", "remind", "block"))
LEGACY_MODE_ALIASES: Mapping[str, str] = MappingProxyType({"deny": "block"})
BOOL_WORDS = frozenset(("true", "false", "yes", "no", "on", "off", "1", "0"))
KNOWN_TYPES = frozenset(("mode", "bool", "int", "string", "list"))

# Matches `- Key: value`, `* Key: value`, or plain `Key: value`.
PREF_LINE_RE = re.compile(r"^\s*(?:[-*]\s+)?([^:\n#][^:\n]*?)\s*:\s*(.*?)\s*$")
# Inline schema annotation comment on a defaults line, e.g.
# `- Key: value <!-- required; type: mode; allowed: off, remind, block; previous: old1, old2 -->`
INLINE_META_RE = re.compile(r"<!--\s*(.*?)\s*-->\s*$")
SECTION_HEADING_RE = re.compile(r"^\s*#{1,6}\s+(.*?)\s*$")
REMOVED_BULLET_RE = re.compile(r"^\s*[-*]\s+`?([^:`\n]+?)`?(?:\s*[:(].*)?$")
REQUIRED_PLACEHOLDERS = frozenset(("<required>", "(required)", "required"))


@dataclass(frozen=True)
class PreferenceField:
    """Schema declaration for one skill preference key."""

    key: str
    default: Optional[str] = None
    required: bool = False
    allowed_values: Tuple[str, ...] = ()
    value_type: Optional[str] = None
    previous_defaults: Tuple[str, ...] = ()


@dataclass(frozen=True)
class PreferenceSchema:
    """Declared preference schema parsed from ``preferences.defaults.md``."""

    fields: Tuple[PreferenceField, ...] = ()
    removed_keys: frozenset = frozenset()
    duplicate_keys: Tuple[str, ...] = ()
    schema_errors: Tuple[str, ...] = ()

    def field_map(self) -> Mapping[str, PreferenceField]:
        """Case-folded key -> ``PreferenceField`` mapping."""
        return MappingProxyType({norm_key(field.key): field for field in self.fields})


@dataclass(frozen=True)
class PreferenceIssue:
    """One validation finding produced by ``validate_preferences``."""

    code: str  # "missing_required" | "stale_key" | "changed_default" | "invalid_value"
    key: str
    message: str
    source: str = ""
    skill: str = ""
    current_value: Optional[str] = None
    expected_default: Optional[str] = None

    def to_dict(self) -> dict:
        return {
            "code": self.code,
            "skill": self.skill,
            "key": self.key,
            "source": self.source,
            "message": self.message,
            "current_value": self.current_value,
            "expected_default": self.expected_default,
        }


# ---- pure core


def norm_key(key: str) -> str:
    """Normalize a preference key for case-insensitive comparison."""
    return " ".join(key.strip().strip("`").split()).lower()


def clean_value(raw: str) -> str:
    """Strip surrounding whitespace and matching inline backticks."""
    stripped = raw.strip()
    if len(stripped) >= 2 and stripped[0] == "`" and stripped[-1] == "`":
        return stripped[1:-1].strip()
    return stripped


def normalize_mode(value: Optional[str]) -> Optional[str]:
    """Normalize a hook mode word to ``off``, ``remind``, or ``block``.

    Accepts ``deny`` as a legacy alias for ``block``. Returns ``None`` for
    unrecognized values.
    """
    if value is None:
        return None
    lowered = clean_value(value).lower()
    mapped = LEGACY_MODE_ALIASES.get(lowered, lowered)
    return mapped if mapped in MODE_WORDS else None


def _pref_line_pairs(text: str) -> Tuple[Tuple[str, str, str], ...]:
    """Extract ``(norm_key, display_key, value)`` tuples from preference text."""
    pairs = []
    for line in text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("#") or stripped.startswith("```"):
            continue
        cleaned_line = INLINE_META_RE.sub("", line).rstrip()
        match = PREF_LINE_RE.match(cleaned_line)
        if match is None:
            continue
        display_key = match.group(1).strip().strip("`")
        key = norm_key(display_key)
        if key:
            pairs.append((key, display_key, clean_value(match.group(2))))
    return tuple(pairs)


def parse_preferences(text: str) -> Mapping[str, str]:
    """Parse ``- Key: value`` lines into a case-folded immutable mapping (last wins)."""
    return MappingProxyType({key: value for key, _, value in _pref_line_pairs(text)})


def parse_preferences_with_raw_keys(text: str) -> Mapping[str, Tuple[str, str]]:
    """Parse ``- Key: value`` lines into ``{norm_key: (display_key, value)}`` (last wins)."""
    return MappingProxyType({key: (display, value) for key, display, value in _pref_line_pairs(text)})


def _parse_inline_meta(
    meta_text: str,
) -> Tuple[bool, Tuple[str, ...], Optional[str], Tuple[str, ...], Tuple[str, ...]]:
    """Parse ``required; type: mode; allowed: a, b; previous: x, y`` annotations."""
    tokens = tuple(part.strip() for part in meta_text.split(";") if part.strip())
    required = False
    allowed: Tuple[str, ...] = ()
    value_type: Optional[str] = None
    previous: Tuple[str, ...] = ()
    errors: Tuple[str, ...] = ()

    for token in tokens:
        lower = token.lower()
        if lower == "required":
            required = True
        elif ":" in token:
            head, rest = token.split(":", 1)
            head_norm = head.strip().lower()
            items = tuple(clean_value(item) for item in rest.split(",") if clean_value(item))
            if head_norm in ("previous", "previous-default", "previous_default", "was"):
                previous = previous + items
            elif head_norm in ("allowed", "values", "choices"):
                allowed = allowed + items
            elif head_norm == "type":
                parsed_type = clean_value(rest).lower()
                if parsed_type in KNOWN_TYPES:
                    value_type = parsed_type
                else:
                    errors = errors + (f"unknown type `{parsed_type}`",)
            elif head_norm == "required":
                required = rest.strip().lower() in ("true", "yes", "1")
            else:
                errors = errors + (f"unknown metadata key `{head.strip()}`",)
        else:
            errors = errors + (f"unrecognized metadata token `{token}`",)

    return (required, allowed, value_type, previous, errors)


def _value_matches_type(value: str, value_type: str) -> bool:
    """Return True when ``value`` conforms to ``value_type``."""
    if value_type == "mode":
        return normalize_mode(value) is not None
    if value_type == "bool":
        return clean_value(value).lower() in BOOL_WORDS
    if value_type == "int":
        try:
            int(clean_value(value))
            return True
        except ValueError:
            return False
    if value_type == "list":
        return bool(clean_value(value))
    return True  # string


def _value_matches_allowed(
    value: str, allowed_values: Tuple[str, ...], value_type: Optional[str]
) -> bool:
    """Return True when ``value`` is permitted by ``allowed_values``."""
    if not allowed_values:
        return True
    if value_type == "mode":
        norm_val = normalize_mode(value)
        norm_allowed = frozenset(
            m for m in (normalize_mode(a) for a in allowed_values) if m is not None
        )
        return norm_val is not None and norm_val in norm_allowed
    lowered_allowed = frozenset(clean_value(a).lower() for a in allowed_values)
    return clean_value(value).lower() in lowered_allowed


def parse_schema(defaults_text: str) -> PreferenceSchema:
    """Parse a skill's ``preferences.defaults.md`` into a ``PreferenceSchema``.

    Supports:
    - ``- Key: default_value``
    - ``- Key: <required>`` or ``- Key:`` with ``<!-- required -->``
    - ``<!-- required; type: mode|bool|int|string|list; allowed: a, b; previous: old -->``
    - A ``## Removed`` / ``## Retired`` / ``## Deprecated`` section listing retired
      keys as ``- Old key`` bullets.
    """
    fields_by_key: dict[str, PreferenceField] = {}
    removed: set[str] = set()
    duplicates: list[str] = []
    schema_errors: list[str] = []
    section = "defaults"

    for line in defaults_text.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith("```"):
            continue
        heading = SECTION_HEADING_RE.match(stripped)
        if heading is not None:
            title = heading.group(1).strip().lower()
            section = (
                "removed"
                if any(word in title for word in ("removed", "retired", "deprecated"))
                else "defaults"
            )
            continue

        if section == "removed":
            rm = REMOVED_BULLET_RE.match(line)
            if rm is not None:
                norm = norm_key(rm.group(1))
                if norm:
                    removed.add(norm)
            continue

        meta_match = INLINE_META_RE.search(line)
        meta_text = meta_match.group(1) if meta_match else ""
        cleaned_line = INLINE_META_RE.sub("", line).rstrip()
        match = PREF_LINE_RE.match(cleaned_line)
        if match is None:
            continue
        display_key = match.group(1).strip().strip("`")
        norm = norm_key(display_key)
        if not norm:
            continue

        if norm in fields_by_key:
            duplicates.append(display_key)

        raw_val = clean_value(match.group(2))
        meta_req, allowed, value_type, previous, meta_errors = _parse_inline_meta(meta_text)
        for err in meta_errors:
            schema_errors.append(f"key `{display_key}`: {err}")

        is_required = meta_req or raw_val.lower() in REQUIRED_PLACEHOLDERS
        default_val: Optional[str] = (
            None
            if (is_required and (not raw_val or raw_val.lower() in REQUIRED_PLACEHOLDERS))
            else (raw_val or None)
        )

        if not is_required and default_val is None:
            schema_errors.append(
                f"key `{display_key}` has no default value and is not marked required"
            )
        if default_val is not None and value_type is not None:
            if not _value_matches_type(default_val, value_type):
                schema_errors.append(
                    f"key `{display_key}` default `{default_val}` does not match type `{value_type}`"
                )
        if default_val is not None and allowed:
            if not _value_matches_allowed(default_val, allowed, value_type):
                schema_errors.append(
                    f"key `{display_key}` default `{default_val}` is not in allowed values ({', '.join(allowed)})"
                )

        fields_by_key[norm] = PreferenceField(
            key=display_key,
            default=default_val,
            required=is_required,
            allowed_values=allowed,
            value_type=value_type,
            previous_defaults=previous,
        )

    return PreferenceSchema(
        fields=tuple(fields_by_key.values()),
        removed_keys=frozenset(removed),
        duplicate_keys=tuple(duplicates),
        schema_errors=tuple(schema_errors),
    )


def _parse_managed(managed: Mapping[str, object] | str | None) -> Mapping[str, object]:
    """Normalize ``managed`` from a mapping or JSON string."""
    if managed is None:
        return MappingProxyType({})
    if isinstance(managed, str):
        if not managed.strip():
            return MappingProxyType({})
        try:
            parsed = json.loads(managed)
        except ValueError:
            return MappingProxyType({})
        return MappingProxyType(parsed) if isinstance(parsed, Mapping) else MappingProxyType({})
    return MappingProxyType(dict(managed))


def _lookup_managed(managed: Mapping[str, object], skill: str, key: str) -> Optional[str]:
    """Look up ``(skill, key)`` in a managed hook-modes mapping.

    Accepts:
    - ``{skill: {key: mode}}``
    - ``{skill: mode}``
    - ``{"<skill>/<key>": mode}``
    - ``{key: mode}``
    """
    if not managed:
        return None
    norm_skill = skill.strip().lower()
    target_key = norm_key(key)
    ci_managed = {str(k).strip().lower(): v for k, v in managed.items()}

    skill_entry = ci_managed.get(norm_skill)
    if isinstance(skill_entry, str):
        return clean_value(skill_entry)
    if isinstance(skill_entry, Mapping):
        ci_sub = {norm_key(str(k)): v for k, v in skill_entry.items()}
        val = ci_sub.get(target_key)
        if isinstance(val, str):
            return clean_value(val)

    compound = ci_managed.get(f"{norm_skill}/{target_key}")
    if isinstance(compound, str):
        return clean_value(compound)

    flat = {norm_key(str(k)): v for k, v in managed.items()}.get(target_key)
    if isinstance(flat, str):
        return clean_value(flat)

    return None


def resolve_value(
    skill: str,
    key: str,
    *,
    managed: Mapping[str, object] | str | None = None,
    project_text: str = "",
    user_text: str = "",
    defaults_text: str = "",
    default: Optional[str] = None,
) -> Optional[str]:
    """Pure precedence resolver over already-loaded preference texts."""
    managed_val = _lookup_managed(_parse_managed(managed), skill, key)
    if managed_val is not None:
        return managed_val

    target_key = norm_key(key)
    for text in (project_text, user_text, defaults_text):
        if not text:
            continue
        parsed = parse_preferences(text)
        if target_key in parsed:
            return parsed[target_key]

    return default


def resolve_mode(
    skill: str,
    key: str,
    *,
    managed: Mapping[str, object] | str | None = None,
    project_text: str = "",
    user_text: str = "",
    defaults_text: str = "",
    default: str = "remind",
) -> str:
    """Resolve a hook mode word (``off`` | ``remind`` | ``block``), aliasing ``deny`` -> ``block``."""
    raw = resolve_value(
        skill,
        key,
        managed=managed,
        project_text=project_text,
        user_text=user_text,
        defaults_text=defaults_text,
        default=default,
    )
    normalized = normalize_mode(raw)
    fallback = normalize_mode(default) or "remind"
    return normalized if normalized is not None else fallback


def schema_from_baseline_entry(entry: Mapping[str, Optional[str]]) -> PreferenceSchema:
    """Reconstruct a ``PreferenceSchema`` from a baseline ``{key: default}`` mapping."""
    fields = tuple(
        PreferenceField(key=key, default=default)
        for key, default in sorted(entry.items())
    )
    return PreferenceSchema(fields=fields)


def build_baseline(
    schemas_by_skill: Mapping[str, PreferenceSchema],
) -> Mapping[str, Mapping[str, Optional[str]]]:
    """Build a JSON-serializable baseline snapshot of skill default values."""
    return MappingProxyType(
        {
            skill: MappingProxyType(
                {field.key: field.default for field in schema.fields}
            )
            for skill, schema in sorted(schemas_by_skill.items())
        }
    )


def validate_preferences(
    schema: PreferenceSchema | str,
    *,
    user_text: str = "",
    project_text: str = "",
    managed: Mapping[str, object] | str | None = None,
    skill: str = "",
    previous_schema: PreferenceSchema | str | None = None,
) -> Tuple[PreferenceIssue, ...]:
    """Compare user and project preferences against a skill's declared schema.

    Flags:
    - ``missing_required``: required key absent from user, project, and managed layers
    - ``stale_key``: key present in user or project file that is not in the active
      skill's schema (distinguishing explicitly removed keys from unknown keys)
    - ``changed_default``: key whose value in user/project matches a retired default
      from ``field.previous_defaults`` or ``previous_schema``, or whose default
      changed between ``previous_schema`` and ``schema`` while unset
    - ``invalid_value``: value in user or project preferences that violates declared
      ``value_type`` or ``allowed_values``
    """
    parsed_schema = parse_schema(schema) if isinstance(schema, str) else schema
    prev_parsed = (
        parse_schema(previous_schema)
        if isinstance(previous_schema, str)
        else previous_schema
    )
    field_map = parsed_schema.field_map()
    prev_map = prev_parsed.field_map() if prev_parsed is not None else MappingProxyType({})
    managed_map = _parse_managed(managed)

    user_entries = (
        parse_preferences_with_raw_keys(user_text) if user_text else MappingProxyType({})
    )
    project_entries = (
        parse_preferences_with_raw_keys(project_text) if project_text else MappingProxyType({})
    )
    combined_keys = frozenset(user_entries.keys()) | frozenset(project_entries.keys())

    # 1. Missing required keys
    missing_issues = tuple(
        PreferenceIssue(
            code="missing_required",
            key=field.key,
            message=(
                f"Required preference `{field.key}` is not set in user or project preferences."
            ),
            source="schema",
            skill=skill,
            current_value=None,
            expected_default=field.default,
        )
        for field in parsed_schema.fields
        if field.required
        and norm_key(field.key) not in combined_keys
        and _lookup_managed(managed_map, skill, field.key) is None
    )

    # 2. Stale / removed keys and invalid values
    layer_sources = (("user", user_entries), ("project", project_entries))
    stale_issues = tuple(
        PreferenceIssue(
            code="stale_key",
            key=display_key,
            message=(
                f"Preference `{display_key}` was removed from the skill schema."
                if norm in parsed_schema.removed_keys
                else f"Preference `{display_key}` is not declared in the skill schema."
            ),
            source=source_name,
            skill=skill,
            current_value=value,
            expected_default=None,
        )
        for source_name, entries in layer_sources
        for norm, (display_key, value) in entries.items()
        if norm not in field_map
    )

    invalid_issues = tuple(
        PreferenceIssue(
            code="invalid_value",
            key=display_key,
            message=_invalid_value_message(display_key, value, field_map[norm]),
            source=source_name,
            skill=skill,
            current_value=value,
            expected_default=field_map[norm].default,
        )
        for source_name, entries in layer_sources
        for norm, (display_key, value) in entries.items()
        if norm in field_map
        and _invalid_value_message(display_key, value, field_map[norm]) is not None
    )

    # 3. Changed defaults
    changed_issues = tuple(
        issue
        for field in parsed_schema.fields
        for issue in _changed_default_issues_for_field(
            field,
            prev_map.get(norm_key(field.key)),
            layer_sources,
            combined_keys,
            skill,
        )
    )

    return missing_issues + stale_issues + invalid_issues + changed_issues


def _invalid_value_message(
    display_key: str, value: str, field: PreferenceField
) -> Optional[str]:
    if field.value_type is not None and not _value_matches_type(value, field.value_type):
        return (
            f"Preference `{display_key}` value `{value}` does not match "
            f"declared type `{field.value_type}`."
        )
    if field.allowed_values and not _value_matches_allowed(
        value, field.allowed_values, field.value_type
    ):
        allowed = ", ".join(field.allowed_values)
        return (
            f"Preference `{display_key}` value `{value}` is not in allowed values ({allowed})."
        )
    return None


def _changed_default_issues_for_field(
    field: PreferenceField,
    prev_field: Optional[PreferenceField],
    layer_sources: Tuple[Tuple[str, Mapping[str, Tuple[str, str]]], ...],
    combined_keys: frozenset,
    skill: str,
) -> Tuple[PreferenceIssue, ...]:
    norm = norm_key(field.key)
    prev_differs = (
        prev_field is not None
        and prev_field.default is not None
        and field.default is not None
        and prev_field.default.lower() != field.default.lower()
    )
    prior_defaults = frozenset(d.lower() for d in field.previous_defaults) | (
        frozenset((prev_field.default.lower(),)) if prev_differs and prev_field is not None and prev_field.default is not None else frozenset()
    )
    if not prior_defaults:
        return ()

    explicit_issues = tuple(
        PreferenceIssue(
            code="changed_default",
            key=entries[norm][0],
            message=(
                f"Preference `{entries[norm][0]}` is set to previous default "
                f"`{entries[norm][1]}`; current default is `{field.default}`."
            ),
            source=source_name,
            skill=skill,
            current_value=entries[norm][1],
            expected_default=field.default,
        )
        for source_name, entries in layer_sources
        if norm in entries
        and entries[norm][1].lower() in prior_defaults
        and (field.default is None or entries[norm][1].lower() != field.default.lower())
    )
    if explicit_issues:
        return explicit_issues

    if prev_differs and norm not in combined_keys and prev_field is not None:
        return (
            PreferenceIssue(
                code="changed_default",
                key=field.key,
                message=(
                    f"Default for `{field.key}` changed from `{prev_field.default}` "
                    f"to `{field.default}`."
                ),
                source="defaults",
                skill=skill,
                current_value=prev_field.default,
                expected_default=field.default,
            ),
        )
    return ()


# ---- thin I/O shell


def _read_text(path: str) -> str:
    try:
        with open(path, encoding="utf-8") as handle:
            return handle.read()
    except (OSError, UnicodeDecodeError):
        return ""


def _first_existing_text(paths: Sequence[str]) -> str:
    for path in paths:
        if path and os.path.isfile(path):
            return _read_text(path)
    return ""


def get(
    skill: str,
    key: str,
    *,
    project_dir: str = "",
    home: str = "",
    managed: Mapping[str, object] | str | None = None,
    skills_dir: str = "",
    skill_dir: str = "",
    default: Optional[str] = None,
) -> Optional[str]:
    """Resolve ``(skill, key)`` with precedence: managed > project > user > defaults."""
    eff_managed = managed if managed is not None else os.environ.get("AGENT_HOOK_MODES")
    eff_home = home or os.environ.get("HOME") or ""
    eff_skills_dir = skills_dir or (
        os.path.join(eff_home, ".agents", "skills") if eff_home else ""
    )

    project_text = (
        _read_text(os.path.join(project_dir, ".agents", "skills", f"{skill}.preferences.md"))
        if project_dir
        else ""
    )

    user_candidates = tuple(
        p
        for p in (
            os.path.join(eff_skills_dir, f"{skill}.preferences.md") if eff_skills_dir else "",
            os.path.join(eff_home, ".claude", "skills", f"{skill}.preferences.md")
            if eff_home
            else "",
        )
        if p
    )
    user_text = _first_existing_text(user_candidates)

    defaults_candidates = tuple(
        p
        for p in (
            os.path.join(skill_dir, "preferences.defaults.md") if skill_dir else "",
            os.path.join(project_dir, ".agents", "skills", skill, "preferences.defaults.md")
            if project_dir
            else "",
            os.path.join(project_dir, "skills", skill, "preferences.defaults.md")
            if project_dir
            else "",
            os.path.join(eff_skills_dir, skill, "preferences.defaults.md")
            if eff_skills_dir
            else "",
        )
        if p
    )
    defaults_text = _first_existing_text(defaults_candidates)

    return resolve_value(
        skill,
        key,
        managed=eff_managed,
        project_text=project_text,
        user_text=user_text,
        defaults_text=defaults_text,
        default=default,
    )


def get_mode(
    skill: str,
    key: str,
    *,
    project_dir: str = "",
    home: str = "",
    managed: Mapping[str, object] | str | None = None,
    skills_dir: str = "",
    skill_dir: str = "",
    default: str = "remind",
) -> str:
    """Resolve a hook mode word (``off`` | ``remind`` | ``block``), normalizing ``deny`` -> ``block``."""
    raw = get(
        skill,
        key,
        project_dir=project_dir,
        home=home,
        managed=managed,
        skills_dir=skills_dir,
        skill_dir=skill_dir,
        default=default,
    )
    normalized = normalize_mode(raw)
    fallback = normalize_mode(default) or "remind"
    return normalized if normalized is not None else fallback


def discover_active_schemas(skills_dir: str) -> Mapping[str, PreferenceSchema]:
    """Load ``preferences.defaults.md`` for every active skill under ``skills_dir``."""
    if not skills_dir or not os.path.isdir(skills_dir):
        return MappingProxyType({})
    found: dict[str, PreferenceSchema] = {}
    for entry in sorted(os.listdir(skills_dir)):
        if entry.startswith(".") or entry == "__pycache__":
            continue
        skill_path = os.path.join(skills_dir, entry)
        defaults_path = os.path.join(skill_path, "preferences.defaults.md")
        if os.path.isdir(skill_path) and os.path.isfile(defaults_path):
            found[entry] = parse_schema(_read_text(defaults_path))
    return MappingProxyType(found)


def load_baseline(path: str) -> Mapping[str, PreferenceSchema]:
    """Read a JSON baseline snapshot of ``{skill: {key: default}}`` into schemas."""
    if not path or not os.path.isfile(path):
        return MappingProxyType({})
    try:
        raw = json.loads(_read_text(path))
    except ValueError:
        return MappingProxyType({})
    if not isinstance(raw, Mapping):
        return MappingProxyType({})
    return MappingProxyType(
        {
            str(skill): schema_from_baseline_entry(
                {str(k): (str(v) if v is not None else None) for k, v in fields.items()}
            )
            for skill, fields in raw.items()
            if isinstance(fields, Mapping)
        }
    )


def validate_active_skills(
    skills_dir: str,
    *,
    project_skills_dir: str = "",
    user_skills_dir: str = "",
    managed: Mapping[str, object] | str | None = None,
    baseline: Mapping[str, PreferenceSchema] | None = None,
) -> Tuple[PreferenceIssue, ...]:
    """Validate user and project ``<skill>.preferences.md`` files against active reconciled skills."""
    schemas = discover_active_schemas(skills_dir)
    baseline_map = baseline or MappingProxyType({})
    same_dir = bool(
        project_skills_dir
        and user_skills_dir
        and os.path.realpath(project_skills_dir) == os.path.realpath(user_skills_dir)
    )
    eff_project_dir = "" if same_dir else project_skills_dir
    issues: list[PreferenceIssue] = []

    for skill, schema in schemas.items():
        user_text = (
            _read_text(os.path.join(user_skills_dir, f"{skill}.preferences.md"))
            if user_skills_dir
            else ""
        )
        project_text = (
            _read_text(os.path.join(eff_project_dir, f"{skill}.preferences.md"))
            if eff_project_dir
            else ""
        )
        issues.extend(
            validate_preferences(
                schema,
                user_text=user_text,
                project_text=project_text,
                managed=managed,
                skill=skill,
                previous_schema=baseline_map.get(skill),
            )
        )

    return tuple(issues)


def _format_issue(issue: PreferenceIssue) -> str:
    prefix = f"{issue.skill}: " if issue.skill else ""
    source_tag = f"[{issue.source}] " if issue.source else ""
    return f"{prefix}{source_tag}{issue.message} ({issue.code})"


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="skill-preferences-check",
        description="Resolve and validate skill preferences against active reconciled skill schemas.",
    )
    sub = parser.add_subparsers(dest="command", required=True)

    val = sub.add_parser(
        "validate",
        help="Validate user/project preferences against active reconciled skills.",
    )
    val.add_argument(
        "--skills-dir",
        required=True,
        help="Directory holding active reconciled skills (with preferences.defaults.md).",
    )
    val.add_argument(
        "--project-dir",
        default="",
        help="Project root containing .agents/skills/<skill>.preferences.md.",
    )
    val.add_argument(
        "--project-skills-dir",
        default="",
        help="Explicit project skills dir (overrides --project-dir/.agents/skills).",
    )
    val.add_argument(
        "--user-skills-dir",
        default="",
        help="User skills dir containing <skill>.preferences.md.",
    )
    val.add_argument(
        "--baseline",
        default="",
        help="Path to JSON baseline of previous skill defaults for drift detection.",
    )
    val.add_argument(
        "--write-baseline",
        default="",
        help="Write the current active skill defaults snapshot to this JSON path.",
    )
    val.add_argument(
        "--json",
        action="store_true",
        dest="as_json",
        help="Emit validation results as JSON.",
    )
    val.add_argument(
        "--quiet-ok",
        action="store_true",
        help="Print nothing when validation passes (useful for reconcile hooks).",
    )

    res = sub.add_parser(
        "resolve",
        help="Resolve one preference value across managed > project > user > defaults.",
    )
    res.add_argument("--skill", required=True, help="Skill name.")
    res.add_argument("--key", required=True, help="Preference key.")
    res.add_argument("--project-dir", default="", help="Project root directory.")
    res.add_argument("--user-skills-dir", default="", help="User skills directory.")
    res.add_argument("--skill-dir", default="", help="Skill directory holding preferences.defaults.md.")
    res.add_argument("--default", default=None, help="Fallback default value.")
    res.add_argument("--mode", action="store_true", help="Normalize output as mode (off|remind|block).")

    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    if args.command == "resolve":
        if args.mode:
            value = get_mode(
                args.skill,
                args.key,
                project_dir=args.project_dir,
                skills_dir=args.user_skills_dir,
                skill_dir=args.skill_dir,
                default=args.default or "remind",
            )
            print(value)
            return 0
        value = get(
            args.skill,
            args.key,
            project_dir=args.project_dir,
            skills_dir=args.user_skills_dir,
            skill_dir=args.skill_dir,
            default=args.default,
        )
        if value is not None:
            print(value)
        return 0

    project_skills_dir = args.project_skills_dir or (
        os.path.join(args.project_dir, ".agents", "skills") if args.project_dir else ""
    )
    baseline = load_baseline(args.baseline) if args.baseline else MappingProxyType({})
    issues = validate_active_skills(
        args.skills_dir,
        project_skills_dir=project_skills_dir,
        user_skills_dir=args.user_skills_dir,
        managed=os.environ.get("AGENT_HOOK_MODES"),
        baseline=baseline,
    )

    if args.write_baseline:
        schemas = discover_active_schemas(args.skills_dir)
        if schemas:
            snapshot = {
                skill: dict(fields) for skill, fields in build_baseline(schemas).items()
            }
            parent = os.path.dirname(os.path.abspath(args.write_baseline))
            if parent:
                os.makedirs(parent, exist_ok=True)
            with open(args.write_baseline, "w", encoding="utf-8") as handle:
                json.dump(snapshot, handle, indent=2, sort_keys=True)
                handle.write("\n")

    if args.as_json:
        payload = {
            "ok": len(issues) == 0,
            "issues": [issue.to_dict() for issue in issues],
        }
        print(json.dumps(payload, indent=2, sort_keys=True))
    elif issues:
        for issue in issues:
            print(_format_issue(issue))
    elif not args.quiet_ok:
        print(f"skill-preferences: every active skill under {args.skills_dir} passes")

    return 1 if issues else 0


if __name__ == "__main__":
    sys.exit(main())
