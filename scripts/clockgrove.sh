#!/usr/bin/env bash
# Fetches Clockgrove, the engine, at the commit pinned in CLOCKGROVE_COMMIT and installs its locked
# dependencies. This client takes no code from that checkout: it runs the checkout's conformance
# runner against the add-on and starts the checkout's local world for the live journey, and talks to
# that world only through its protocol. The engine never depends on this repository. CI and local
# runs both use this script.
#
# Usage: bash scripts/clockgrove.sh fetch           clone the pinned commit and install it
#        bash scripts/clockgrove.sh toolchain ...   run the pinned engine's scripts/ci/toolchain.sh
#                                                   (PostgreSQL and pgvector for a local world)
#
# CLOCKGROVE_DIR names the checkout (default: .clockgrove in this repository, which Git ignores; inside
# the repository so that sandboxes which may write only the clone can make it). The script only
# replaces a directory it made itself: one holding its marker file, or an empty one.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
pin="$(tr -d '[:space:]' < "$root/CLOCKGROVE_COMMIT")"
[[ "$pin" =~ ^[0-9a-f]{40}$ ]] || { echo "CLOCKGROVE_COMMIT must hold one full commit sha, not '$pin'" >&2; exit 2; }
dir="${CLOCKGROVE_DIR:-$root/.clockgrove}"
[[ "$dir" == /* ]] || dir="$PWD/$dir"
marker="$dir/.clockgrove-client-pin" # "fetching" until the install finishes, then the commit it installed

ready() { [[ -f "$marker" && "$(cat "$marker")" == "$pin" ]]; }

pnpm=() # the pnpm command fetch runs (pick_pnpm)

# Clockgrove's own pnpm (its package.json packageManager) through Corepack. Where Corepack cannot fetch
# that version (Pendulum's local sandbox lets pnpm neither download nor switch versions), this machine's
# pnpm, told not to switch either, and the output says so.
pick_pnpm() {
  local want have path
  want="$(node -p 'require(process.argv[1]).packageManager || "pnpm"' "$dir/package.json")"
  if command -v corepack > /dev/null && (cd "$dir" && COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack pnpm --version) > /dev/null 2>&1; then
    pnpm=(env COREPACK_ENABLE_DOWNLOAD_PROMPT=0 corepack pnpm)
    return
  fi
  # COREPACK_ENABLE_PROJECT_SPEC=0: a Corepack shim on PATH runs its default pnpm, not the unreachable pin.
  path="$(command -v pnpm || echo 'none on PATH')"
  pnpm=(env COREPACK_ENABLE_PROJECT_SPEC=0 pnpm_config_manage_package_manager_versions=false pnpm)
  if ! have="$(cd "$dir" && "${pnpm[@]}" --version 2> /dev/null)"; then
    echo "clockgrove: Corepack could not fetch $want, and this machine's pnpm ($path) did not run either; put $want on PATH" >&2
    exit 2
  fi
  echo "clockgrove: Corepack could not fetch $want; using this machine's pnpm $have ($path) instead"
}

pnpm_in() ( cd "$dir" && "${pnpm[@]}" "$@" )

fetch() {
  if ready; then echo "clockgrove: $pin already installed in $dir"; return; fi
  if [[ -e "$dir" ]]; then
    if [[ ! -f "$marker" && -n "$(ls -A "$dir")" ]]; then
      echo "clockgrove: $dir is not a checkout this script made; set CLOCKGROVE_DIR to another directory" >&2
      exit 2
    fi
    rm -rf -- "$dir"
  fi
  mkdir -p "$dir"
  echo fetching > "$marker"
  echo "clockgrove: fetching $pin into $dir"
  git -C "$dir" init -q
  git -C "$dir" remote add origin https://github.com/clockgrove/clockgrove.git
  GIT_LFS_SKIP_SMUDGE=1 git -C "$dir" fetch -q --depth 1 origin "$pin"
  GIT_LFS_SKIP_SMUDGE=1 git -C "$dir" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
  # Clockgrove's documented install for external worlds: locked dependencies, lifecycle scripts off.
  pick_pnpm
  pnpm_in install --frozen-lockfile --ignore-scripts
  printf '%s\n' "$pin" > "$marker"
}

node_gate() {
  # The Node.js Clockgrove pins (package.json engines). CI's setup-node and mise.toml must match it.
  local want have
  want="$(node -p 'require(process.argv[1]).engines.node' "$dir/package.json")"
  have="$(node --version)"
  if [[ "v$want" != "$have" ]]; then
    echo "clockgrove: Node $have, but Clockgrove $pin pins $want; use that version (mise.toml and CI's setup-node too)" >&2
    exit 2
  fi
}

toolchain() {
  ready || fetch
  shift
  "$dir/scripts/ci/toolchain.sh" "$@"
}

case "${1:-}" in
  fetch) fetch; node_gate ;;
  toolchain) toolchain "$@" ;;
  *) echo "Usage: bash scripts/clockgrove.sh fetch|toolchain <args>" >&2; exit 2 ;;
esac
