"""Assert required and forbidden substrings in a file."""

from __future__ import annotations

import argparse
from dataclasses import dataclass
from pathlib import Path
import sys


@dataclass(frozen=True, slots=True)
class SubstringSpec:
    path: Path
    required: tuple[str, ...]
    forbidden: tuple[str, ...]
    exact: str | None = None


def evaluate_spec(content: str, spec: SubstringSpec) -> tuple[str, ...]:
    exact_mismatch = (
        (f"{spec.path}: expected exact content {spec.exact!r}, got {content!r}",)
        if spec.exact is not None and content != spec.exact
        else ()
    )
    missing = tuple(
        f"{spec.path}: missing required substring {needle!r}"
        for needle in spec.required
        if needle not in content
    )
    unexpected = tuple(
        f"{spec.path}: found forbidden substring {needle!r}"
        for needle in spec.forbidden
        if needle in content
    )
    return exact_mismatch + missing + unexpected


def parse_args(argv: tuple[str, ...]) -> SubstringSpec:
    parser = argparse.ArgumentParser(
        description="Assert required and forbidden substrings in a file."
    )
    parser.add_argument("--file", required=True, type=Path, help="File to inspect.")
    parser.add_argument(
        "--require",
        action="append",
        default=[],
        help="Substring that must be present (repeatable).",
    )
    parser.add_argument(
        "--forbid",
        action="append",
        default=[],
        help="Substring that must be absent (repeatable).",
    )
    parser.add_argument(
        "--exact",
        default=None,
        help="Exact file content expected.",
    )
    parsed = parser.parse_args(argv)
    return SubstringSpec(
        path=parsed.file,
        required=tuple(parsed.require),
        forbidden=tuple(parsed.forbid),
        exact=parsed.exact,
    )


def main(argv: tuple[str, ...]) -> int:
    spec = parse_args(argv)
    content = spec.path.read_text(encoding="utf-8")
    failures = evaluate_spec(content, spec)
    if failures:
        sys.stderr.write("\n".join(failures) + "\n")
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main(tuple(sys.argv[1:])))
