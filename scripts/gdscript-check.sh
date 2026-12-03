#!/usr/bin/env bash
# Lints and format-checks every GDScript file with gdtoolkit (gdlint and gdformat), at the version
# pinned below, installed into a Python virtual environment in .gdtoolkit/ (ignored by Git). CI and
# local runs both use this script. `--write` reformats the files instead of checking them.
#
# Usage: bash scripts/gdscript-check.sh [--write]
set -euo pipefail

GDTOOLKIT_VERSION='4.5.0'

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
venv="$root/.gdtoolkit/$GDTOOLKIT_VERSION"
if [[ ! -x "$venv/bin/gdlint" ]]; then
  python3 -m venv "$venv"
  "$venv/bin/pip" install --quiet --disable-pip-version-check "gdtoolkit==$GDTOOLKIT_VERSION"
fi
cd "$root"
paths=(addons conformance tests)
if [[ "${1:-}" == "--write" ]]; then
  "$venv/bin/gdformat" "${paths[@]}"
else
  "$venv/bin/gdformat" --check "${paths[@]}"
fi
"$venv/bin/gdlint" "${paths[@]}"
