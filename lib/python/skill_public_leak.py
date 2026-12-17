"""Public-leak guard for shipped skill repositories.

Pure functional core over immutable values with a thin CLI/filesystem shell.
Uses Python 3.9+ standard library only.

Detects:
- ``home-path``: host-specific absolute home directory paths such as
  ``/Users/<name>/``, ``/home/<name>/``, or ``C:\\Users\\<name>\\``, while
  allowing portable paths (``~/``, ``$HOME/``), placeholder tokens
  (``/Users/<name>/``, ``/home/$USER/``), and configured non-personal names
  (default: ``Shared``).
- ``forbidden-term``: configured private repository identifiers or terms
  supplied by the caller (never hardcoded in this tool).
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from collections.abc import Sequence
from dataclasses import dataclass
from typing import Optional, Tuple

MACOS_HOME_RE = re.compile(
    r"(?<![A-Za-z0-9_./~$-])/Users/([A-Za-z0-9._-]+)(?=/|\b)"
)
LINUX_HOME_RE = re.compile(
    r"(?<![A-Za-z0-9_./~$-])/home/([A-Za-z0-9._-]+)(?=/|\b)"
)
WINDOWS_HOME_RE = re.compile(
    r"(?<![A-Za-z0-9_])[A-Za-z]:[\\/]Users[\\/]([A-Za-z0-9._-]+)(?=[\\/]|\b)"
)

HOME_PATH_PATTERNS: Tuple[Tuple[str, re.Pattern[str]], ...] = (
    ("macOS home path", MACOS_HOME_RE),
    ("Linux home path", LINUX_HOME_RE),
    ("Windows home path", WINDOWS_HOME_RE),
)

SKIP_DIR_NAMES: frozenset[str] = frozenset((".git", "__pycache__"))
SKIP_FILE_NAMES: frozenset[str] = frozenset(
    (".agent-skills-nix-managed.json", ".agent-skill-flake-managed.json")
)


@dataclass(frozen=True, slots=True)
class LeakConfig:
    """Immutable configuration for public-leak scanning."""

    check_home_paths: bool = True
    allowed_home_names: Tuple[str, ...] = ("Shared",)
    forbidden_terms: Tuple[str, ...] = ()
    allow_patterns: Tuple[str, ...] = ()


@dataclass(frozen=True, slots=True)
class LeakFinding:
    """One public-leak finding in ``<path>:<line>: <message> (<rule>)`` format."""

    path: str
    line: int
    rule: str
    match: str
    message: str

    def format_line(self) -> str:
        return f"{self.path}:{self.line}: {self.message} ({self.rule})"

    def to_dict(self) -> dict[str, object]:
        return {
            "path": self.path,
            "line": self.line,
            "rule": self.rule,
            "match": self.match,
            "message": self.message,
        }


# ---- pure core


def _compile_patterns(patterns: Tuple[str, ...]) -> Tuple[re.Pattern[str], ...]:
    return tuple(re.compile(pat) for pat in patterns if pat)


def _compile_forbidden_terms(
    terms: Tuple[str, ...],
) -> Tuple[Tuple[str, re.Pattern[str]], ...]:
    return tuple(
        (
            term,
            re.compile(
                r"(?<![A-Za-z0-9_-])" + re.escape(term) + r"(?![A-Za-z0-9_-])",
                re.IGNORECASE,
            ),
        )
        for term in terms
        if term
    )


def _is_allowed_line(
    line_text: str,
    matched_text: str,
    allow_regexes: Tuple[re.Pattern[str], ...],
) -> bool:
    return any(
        regex.search(line_text) is not None or regex.search(matched_text) is not None
        for regex in allow_regexes
    )


def _scan_line_home_paths(
    path: str,
    line_no: int,
    line_text: str,
    allowed_lower: frozenset[str],
    allow_regexes: Tuple[re.Pattern[str], ...],
) -> Tuple[LeakFinding, ...]:
    return tuple(
        LeakFinding(
            path=path,
            line=line_no,
            rule="home-path",
            match=hit.group(0),
            message=f"contains host-specific {label} `{hit.group(0)}`",
        )
        for label, pattern in HOME_PATH_PATTERNS
        for hit in pattern.finditer(line_text)
        if hit.group(1).lower() not in allowed_lower
        and not _is_allowed_line(line_text, hit.group(0), allow_regexes)
    )


def _scan_line_forbidden_terms(
    path: str,
    line_no: int,
    line_text: str,
    compiled_terms: Tuple[Tuple[str, re.Pattern[str]], ...],
    allow_regexes: Tuple[re.Pattern[str], ...],
) -> Tuple[LeakFinding, ...]:
    return tuple(
        LeakFinding(
            path=path,
            line=line_no,
            rule="forbidden-term",
            match=hit.group(0),
            message=f"contains forbidden private identifier `{term}`",
        )
        for term, pattern in compiled_terms
        for hit in pattern.finditer(line_text)
        if not _is_allowed_line(line_text, hit.group(0), allow_regexes)
    )


def scan_text(
    path: str,
    text: str,
    config: LeakConfig,
) -> Tuple[LeakFinding, ...]:
    """Scan a single text document and return all public-leak findings."""
    allowed_lower = frozenset(name.lower() for name in config.allowed_home_names)
    allow_regexes = _compile_patterns(config.allow_patterns)
    compiled_terms = _compile_forbidden_terms(config.forbidden_terms)

    return tuple(
        finding
        for line_no, raw_line in enumerate(text.splitlines(), 1)
        for finding in (
            (
                _scan_line_home_paths(
                    path, line_no, raw_line, allowed_lower, allow_regexes
                )
                if config.check_home_paths
                else ()
            )
            + (
                _scan_line_forbidden_terms(
                    path, line_no, raw_line, compiled_terms, allow_regexes
                )
                if compiled_terms
                else ()
            )
        )
    )


def scan_documents(
    documents: Sequence[Tuple[str, str]],
    config: LeakConfig,
) -> Tuple[LeakFinding, ...]:
    """Scan a sequence of ``(display_path, text)`` pairs deterministically."""
    return tuple(
        finding
        for path, text in sorted(documents, key=lambda item: item[0])
        for finding in scan_text(path, text, config)
    )


# ---- thin I/O shell


def _is_binary_bytes(sample: bytes) -> bool:
    return b"\x00" in sample


def _read_text_file(file_path: str) -> Optional[str]:
    with open(file_path, "rb") as handle:
        head = handle.read(8192)
        if _is_binary_bytes(head):
            return None
        rest = handle.read()
    return (head + rest).decode("utf-8", errors="replace")


def _collect_target_documents(target: str) -> Tuple[Tuple[str, str], ...]:
    norm = os.path.normpath(target)
    if os.path.isfile(norm):
        text = _read_text_file(norm)
        return ((os.path.basename(norm), text),) if text is not None else ()

    scan_root = (
        os.path.join(norm, "share", "agent-skills")
        if os.path.isdir(os.path.join(norm, "share", "agent-skills"))
        else norm
    )

    pairs: list[Tuple[str, str]] = []
    for dirpath, dirnames, filenames in os.walk(scan_root, followlinks=True):
        dirnames[:] = sorted(d for d in dirnames if d not in SKIP_DIR_NAMES)
        for filename in sorted(filenames):
            if filename in SKIP_FILE_NAMES:
                continue
            full_path = os.path.join(dirpath, filename)
            rel_path = os.path.relpath(full_path, scan_root)
            text = _read_text_file(full_path)
            if text is not None:
                pairs.append((rel_path, text))
    return tuple(pairs)


def _build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="skill-public-leak-check",
        description=(
            "Fail when public skill files contain host-specific absolute home "
            "paths or configured private identifiers."
        ),
    )
    parser.add_argument(
        "--no-home-paths",
        action="store_true",
        help="Disable built-in host home directory path checks.",
    )
    parser.add_argument(
        "--forbid",
        action="append",
        default=[],
        metavar="TERM",
        help="Private repository name or identifier to forbid (repeatable).",
    )
    parser.add_argument(
        "--strict-home-names",
        action="store_true",
        help="Do not allow built-in non-personal home names (such as Shared) by default.",
    )
    parser.add_argument(
        "--allow-home-name",
        action="append",
        default=[],
        metavar="NAME",
        help="Additional home directory username segment to allow (repeatable).",
    )
    parser.add_argument(
        "--allow-pattern",
        action="append",
        default=[],
        metavar="REGEX",
        help="Regex matching lines or tokens exempt from leak checks (repeatable).",
    )
    parser.add_argument(
        "--json",
        action="store_true",
        dest="json_output",
        help="Emit machine-readable JSON report.",
    )
    parser.add_argument(
        "paths",
        nargs="+",
        metavar="PATH",
        help="Skill directories, packaged outputs, or files to scan.",
    )
    return parser


def main(argv: Optional[Sequence[str]] = None) -> int:
    parser = _build_parser()
    args = parser.parse_args(argv)

    for target in args.paths:
        if not os.path.exists(target):
            print(
                f"skill-public-leak-check: path not found: {target}",
                file=sys.stderr,
            )
            return 2

    try:
        base_home_names = () if args.strict_home_names else ("Shared",)
        config = LeakConfig(
            check_home_paths=not args.no_home_paths,
            allowed_home_names=base_home_names + tuple(args.allow_home_name),
            forbidden_terms=tuple(args.forbid),
            allow_patterns=tuple(args.allow_pattern),
        )
        _compile_patterns(config.allow_patterns)
    except re.error as err:
        print(
            f"skill-public-leak-check: invalid --allow-pattern regex: {err}",
            file=sys.stderr,
        )
        return 2

    documents = tuple(
        doc
        for target in args.paths
        for doc in _collect_target_documents(target)
    )
    findings = scan_documents(documents, config)

    if args.json_output:
        report = {
            "status": "FAIL" if findings else "PASS",
            "scanned_files": len(documents),
            "findings": [finding.to_dict() for finding in findings],
        }
        print(json.dumps(report, indent=2))
    elif findings:
        for finding in findings:
            print(finding.format_line())
    else:
        print(
            f"skill-public-leak: scanned {len(documents)} file(s); no leaks found"
        )

    return 1 if findings else 0


if __name__ == "__main__":
    sys.exit(main())
