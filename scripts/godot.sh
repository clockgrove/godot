#!/usr/bin/env bash
# Runs the pinned Godot, installing it first when it is missing. CI and local runs both use this
# script, so they run the same binary.
#
# Usage: bash scripts/godot.sh [godot arguments...]   run Godot (installs it on first use)
#        bash scripts/godot.sh --install-only         install and verify it, print its path
#
# The binary is the official Linux x86_64 build from github.com/godotengine/godot/releases; its zip
# is checked against the SHA-512 the release publishes in SHA512-SUMS.txt, pinned below. To move to
# another release, change GODOT_VERSION and GODOT_SHA512 together (the line for
# Godot_v<version>_linux.x86_64.zip in that release's SHA512-SUMS.txt).
#
# GODOT_HOME names the install directory (default: .godot-bin in this repository, which Git
# ignores). Each version installs into its own subdirectory.
set -euo pipefail

GODOT_VERSION='4.7.2-stable'
GODOT_SHA512='9aa00f7a605200940bce3027a567b782f49bd8e940dd06ae9e987bd65aee1b1467edd56ed84fcdcbdd44354bf613bdbb4e5d2913e925850368e150c59ed54c65'

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
home="${GODOT_HOME:-$root/.godot-bin}"
dir="$home/$GODOT_VERSION"
name="Godot_v${GODOT_VERSION}_linux.x86_64"
binary="$dir/$name"
work="" # the download directory, removed on exit

install() {
  [[ -x "$binary" ]] && return
  if [[ "$(uname -s)-$(uname -m)" != "Linux-x86_64" ]]; then
    echo "godot: this script installs the Linux x86_64 build; run Godot $GODOT_VERSION yourself" >&2
    exit 2
  fi
  work="$(mktemp -d)"
  trap 'rm -rf -- "$work"' EXIT
  echo "godot: downloading $name.zip" >&2
  curl --fail --silent --show-error --location --retry 3 --retry-all-errors --retry-delay 2 \
    "https://github.com/godotengine/godot/releases/download/$GODOT_VERSION/$name.zip" \
    --output "$work/$name.zip"
  echo "$GODOT_SHA512  $work/$name.zip" | sha512sum --check --quiet --strict
  mkdir -p "$work/unpacked"
  unzip -q "$work/$name.zip" -d "$work/unpacked"
  mkdir -p "$dir"
  mv "$work/unpacked/$name" "$binary"
  chmod +x "$binary"
  rm -rf -- "$work"
  trap - EXIT
}

install
if [[ "${1:-}" == "--install-only" ]]; then
  echo "$binary"
  exit 0
fi
exec "$binary" "$@"
