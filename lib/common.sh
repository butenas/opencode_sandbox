#!/usr/bin/env bash
# Shared helpers for osand.

set -euo pipefail

OSAND_HOME="${OSAND_HOME:-$HOME/.osand}"
OSAND_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OSAND_IMAGE="${OSAND_IMAGE:-osand-opencode:latest}"
OSAND_PROXY_IMAGE="${OSAND_PROXY_IMAGE:-osand-proxy:latest}"
OSAND_OPENCODE_VERSION="${OSAND_OPENCODE_VERSION:-2.4.2}"
OSAND_NETWORK_NAME="${OSAND_NETWORK_NAME:-osand-net}"

die() {
  printf 'osand: %s\n' "$*" >&2
  exit 1
}

info() {
  printf 'osand: %s\n' "$*" >&2
}

require_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || die "missing required command: $cmd"
  done
}

ensure_osand_home() {
  mkdir -p "$OSAND_HOME/projects" "$OSAND_HOME/bin"
  if [[ ! -f "$OSAND_HOME/config" ]]; then
    cat >"$OSAND_HOME/config" <<EOF
OSAND_IMAGE=${OSAND_IMAGE}
OSAND_PROXY_IMAGE=${OSAND_PROXY_IMAGE}
OSAND_OPENCODE_VERSION=${OSAND_OPENCODE_VERSION}
OSAND_NETWORK_MODE=allowlist
EOF
  fi
  # shellcheck disable=SC1091
  source "$OSAND_HOME/config"
}

abs_path() {
  local target="$1"
  if [[ -d "$target" ]]; then
    (cd "$target" && pwd -P)
  elif [[ -e "$target" ]]; then
    local dir base
    dir="$(cd "$(dirname "$target")" && pwd -P)"
    base="$(basename "$target")"
    printf '%s/%s\n' "$dir" "$base"
  else
    die "path does not exist: $target"
  fi
}

project_id_for() {
  local root="$1"
  printf '%s' "$root" | shasum -a 256 | cut -c1-12
}

under_home() {
  local path="$1"
  case "$path" in
    "$HOME"|"$HOME"/*) return 0 ;;
    *) return 1 ;;
  esac
}
