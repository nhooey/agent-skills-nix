#!/usr/bin/env bash
set -euo pipefail

# Intentional shellcheck violations (SC2034 unused variable, SC2086 unquoted expansion).
unused_var="never-read"
echo $1
