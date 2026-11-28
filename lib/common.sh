#!/usr/bin/env bash
# Shared helpers for osand.

set -euo pipefail

OSAND_HOME="${OSAND_HOME:-$HOME/.osand}"
OSAND_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OSAND_IMAGE="${OSAND_IMAGE:-osand-opencode:latest}"
OSAND_PROXY_IMAGE="${OSAND_PROXY_IMAGE:-osand-proxy:latest}"
OSAND_OPENCODE_VERSION="${OSAND_OPENCODE_VERSION:-2.4.2}"
# Agent + proxy (no outbound NAT). Proxy is also attached to the egress network.
OSAND_NETWORK_INTERNAL="${OSAND_NETWORK_INTERNAL:-osand-internal}"
OSAND_NETWORK_EGRESS="${OSAND_NETWORK_EGRESS:-osand-egress}"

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

# Decode a single printf-%q word into $2 without sourcing arbitrary shell.
# Rejects unquoted metacharacters so tampered meta/config cannot run commands.
assign_shell_quoted() {
  local quoted="$1"
  local dest="$2"
  local val
  if [[ "$quoted" =~ ^[A-Za-z0-9._/+=:@%~-]+$ ]]; then
    val="$quoted"
  elif [[ "$quoted" == "''" ]]; then
    val=""
  elif [[ "$quoted" =~ ^\$\' || "$quoted" =~ ^\' ]]; then
    # %q single-quote / $'...' form (eval must not double-quote the expansion).
    eval "val=${quoted}"
  elif [[ "$quoted" == *\\* ]]; then
    # %q backslash form (e.g. My\ Project). Reject shell metacharacters.
    case "$quoted" in
      *[\`\;\|\&\(\)\<\>\$]*|*$'\n'*|*$'\r'*) return 1 ;;
    esac
    eval "val=${quoted}"
  else
    return 1
  fi
  printf -v "$dest" '%s' "$val"
}

# Load KEY=value lines for an allowlist of keys. Values must be plain-safe or %q-quoted.
# Unknown keys are ignored (forward-compatible). Unsafe values for known keys die.
load_kv_file() {
  local file="$1"
  shift
  # Space-padded allowlist (Bash 3-compatible; no associative arrays).
  local allowed=" $* "
  local key line val

  [[ -f "$file" ]] || return 1

  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    [[ "$line" == *=* ]] || die "invalid line in $file: $line"
    key="${line%%=*}"
    val="${line#*=}"
    [[ "$key" =~ ^[A-Z][A-Z0-9_]*$ ]] || die "invalid key in $file: $key"
    [[ "$allowed" == *" $key "* ]] || continue
    assign_shell_quoted "$val" "$key" || die "unsafe value for $key in $file"
  done <"$file"
}

# Read a single key from a kv file (stdout). Empty if missing.
kv_get() {
  local file="$1" want="$2"
  local line key val=""
  [[ -f "$file" ]] || return 1
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ -z "$line" || "$line" == \#* ]] && continue
    key="${line%%=*}"
    [[ "$key" == "$want" ]] || continue
    assign_shell_quoted "${line#*=}" val || return 1
    printf '%s' "$val"
    return 0
  done <"$file"
  return 1
}

ensure_osand_home() {
  mkdir -p "$OSAND_HOME/projects" "$OSAND_HOME/bin"
  if [[ ! -f "$OSAND_HOME/config" ]]; then
    {
      printf 'OSAND_IMAGE=%q\n' "$OSAND_IMAGE"
      printf 'OSAND_PROXY_IMAGE=%q\n' "$OSAND_PROXY_IMAGE"
      printf 'OSAND_OPENCODE_VERSION=%q\n' "$OSAND_OPENCODE_VERSION"
      printf 'OSAND_NETWORK_MODE=%q\n' allowlist
    } >"$OSAND_HOME/config"
  fi
  load_kv_file "$OSAND_HOME/config" \
    OSAND_IMAGE OSAND_PROXY_IMAGE OSAND_OPENCODE_VERSION OSAND_NETWORK_MODE \
    || die "failed to load $OSAND_HOME/config"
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
  local home resolved
  home="$(cd "$HOME" && pwd -P)"
  if [[ -d "$path" || -e "$path" ]]; then
    resolved="$(abs_path "$path")"
  else
    resolved="$path"
  fi
  case "$resolved" in
    "$home"|"$home"/*) return 0 ;;
    *) return 1 ;;
  esac
}

# Paths that must never be bind-mounted into the agent container.
mount_is_denied() {
  local path="$1"
  local home
  home="$(cd "$HOME" && pwd -P)"

  [[ "$path" == "$home" ]] && return 0

  local denied=(
    "$home/.ssh"
    "$home/.gnupg"
    "$home/.aws"
    "$home/.kube"
    "$home/.docker"
    "$home/.colima"
    "$home/.osand"
    "$home/.config/gh"
    "$home/.config/gcloud"
    "$home/.config/gcloud-cli"
    "$home/Library/Keychains"
    "$home/Library/Application Support/Cursor/User"
  )
  local d
  for d in "${denied[@]}"; do
    case "$path" in
      "$d"|"$d"/*) return 0 ;;
    esac
  done
  return 1
}

assert_mount_allowed() {
  local path="$1"
  under_home "$path" || die "path must be under \$HOME: $path"
  mount_is_denied "$path" && die "refusing to mount sensitive path: $path"
}

# Colon-delimited list helpers (extra mounts).
join_colon() {
  local out="" item
  for item in "$@"; do
    [[ -z "$item" ]] && continue
    if [[ -z "$out" ]]; then
      out="$item"
    else
      out+=":$item"
    fi
  done
  printf '%s' "$out"
}

split_colon() {
  # Prints one entry per line from $1.
  local list="${1:-}"
  [[ -z "$list" ]] && return 0
  local entry
  local IFS=':'
  for entry in $list; do
    [[ -n "$entry" ]] && printf '%s\n' "$entry"
  done
}
