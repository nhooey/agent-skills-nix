#!/usr/bin/env python3
"""Minimal clean Python helper for mechanical script linting."""

import sys


def greet(name: str) -> str:
    return f"hello {name}"


if __name__ == "__main__":
    target = sys.argv[1] if len(sys.argv) > 1 else "world"
    print(greet(target))
