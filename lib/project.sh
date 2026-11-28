#!/usr/bin/env bash
# Per-project state under ~/.osand/projects/<id>.

project_dir() {
  local id="$1"
  printf '%s/projects/%s\n' "$OSAND_HOME" "$id"
}

meta_path() {
  printf '%s/meta.env\n' "$(project_dir "$1")"
}

find_project_root() {
  # Walk up from cwd for a .osand marker, else use cwd.
  local dir
  dir="$(abs_path "${1:-$PWD}")"
  while true; do
    if [[ -f "$dir/.osand" ]]; then
      printf '%s\n' "$dir"
      return 0
    fi
    if [[ "$dir" == "/" || "$dir" == "$HOME" ]]; then
      break
    fi
    dir="$(dirname "$dir")"
  done
  abs_path "${1:-$PWD}"
}

load_project_from_cwd() {
  local root id meta
  root="$(find_project_root "${1:-$PWD}")"
  under_home "$root" || die "project must live under \$HOME (Colima mount limit): $root"

  if [[ -f "$root/.osand" ]]; then
    # shellcheck disable=SC1090
    source "$root/.osand"
    id="${PROJECT_ID:-}"
    [[ -n "$id" ]] || die "invalid $root/.osand (missing PROJECT_ID)"
  else
    id="$(project_id_for "$root")"
  fi

  meta="$(meta_path "$id")"
  if [[ ! -f "$meta" ]]; then
    die "no sandbox for this directory; run: osand init"
  fi

  # shellcheck disable=SC1090
  source "$meta"

  if [[ -n "${PROJECT_ROOT:-}" && "$PROJECT_ROOT" != "$root" ]]; then
    # Prefer meta root (canonical) when marker found from a subdirectory.
    root="$PROJECT_ROOT"
  fi

  PROJECT_ID="$id"
  PROJECT_ROOT="$root"
  PROJECT_DIR="$(project_dir "$id")"
  CONTAINER_NAME="${CONTAINER_NAME:-osand-$id}"
  EXTRA_MOUNTS="${EXTRA_MOUNTS:-}"
  NETWORK_MODE="${NETWORK_MODE:-${OSAND_NETWORK_MODE:-allowlist}}"
}

write_meta() {
  local id="$1"
  local root="$2"
  local dir meta created saved_extra saved_mode
  dir="$(project_dir "$id")"
  meta="$(meta_path "$id")"
  mkdir -p "$dir/config" "$dir/data"

  saved_extra="${EXTRA_MOUNTS:-}"
  saved_mode="${NETWORK_MODE:-${OSAND_NETWORK_MODE:-allowlist}}"
  created="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  if [[ -f "$meta" ]]; then
    # Preserve CREATED_AT without clobbering in-memory mount/network updates.
    created="$(
      # shellcheck disable=SC1090
      CREATED_AT=""
      source "$meta" 2>/dev/null || true
      printf '%s' "${CREATED_AT:-}"
    )"
    [[ -n "$created" ]] || created="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  fi

  {
    printf 'PROJECT_ROOT=%q\n' "$root"
    printf 'CONTAINER_NAME=%q\n' "osand-$id"
    printf 'EXTRA_MOUNTS=%q\n' "$saved_extra"
    printf 'NETWORK_MODE=%q\n' "$saved_mode"
    printf 'CREATED_AT=%q\n' "$created"
  } >"$meta"
}

init_project() {
  local root id dir
  root="$(abs_path "${1:-$PWD}")"
  under_home "$root" || die "project must live under \$HOME (Colima mount limit): $root"

  ensure_osand_home
  ensure_docker

  id="$(project_id_for "$root")"
  dir="$(project_dir "$id")"

  if [[ -f "$(meta_path "$id")" ]]; then
    # shellcheck disable=SC1090
    source "$(meta_path "$id")"
    if [[ "${PROJECT_ROOT:-}" != "$root" ]]; then
      die "project-id collision for $root (existing: ${PROJECT_ROOT:-unknown})"
    fi
    info "sandbox already initialized: $id"
  else
    EXTRA_MOUNTS=""
    NETWORK_MODE="${OSAND_NETWORK_MODE:-allowlist}"
    write_meta "$id" "$root"
    info "initialized sandbox $id for $root"
  fi

  # Marker so osand works from project subdirectories.
  printf 'PROJECT_ID=%q\n' "$id" >"$root/.osand"

  build_images
  printf '%s\n' "$id"
}

parse_extra_mounts() {
  # Prints: host_path|container_path per line
  local mounts="${EXTRA_MOUNTS:-}"
  local entry host base dest seen=""
  [[ -z "$mounts" ]] && return 0

  IFS=':' read -ra entries <<<"$mounts"
  for entry in "${entries[@]}"; do
    [[ -z "$entry" ]] && continue
    host="$(abs_path "$entry")"
    under_home "$host" || die "extra mount must be under \$HOME: $host"
    base="$(basename "$host")"
    dest="/workspaces/$base"
    # Collision-safe rename
    if [[ " $seen " == *" $dest "* ]]; then
      dest="/workspaces/${base}-$(printf '%s' "$host" | shasum -a 256 | cut -c1-6)"
    fi
    seen+=" $dest"
    printf '%s|%s\n' "$host" "$dest"
  done
}

add_extra_mount() {
  local path abs current
  abs="$(abs_path "$1")"
  under_home "$abs" || die "extra mount must be under \$HOME: $abs"
  [[ -d "$abs" ]] || die "not a directory: $abs"

  current="${EXTRA_MOUNTS:-}"
  if [[ ":$current:" == *":$abs:"* ]]; then
    info "already mounted: $abs"
    return 0
  fi
  if [[ -z "$current" ]]; then
    EXTRA_MOUNTS="$abs"
  else
    EXTRA_MOUNTS="$current:$abs"
  fi
  write_meta "$PROJECT_ID" "$PROJECT_ROOT"
  info "added mount: $abs"
}

rm_extra_mount() {
  local abs="$1"
  if [[ "$abs" != /* ]]; then
    abs="$(abs_path "$abs")"
  fi
  local current="${EXTRA_MOUNTS:-}" next="" entry
  IFS=':' read -ra entries <<<"$current"
  for entry in "${entries[@]}"; do
    [[ -z "$entry" ]] && continue
    if [[ "$entry" == "$abs" ]]; then
      continue
    fi
    if [[ -z "$next" ]]; then
      next="$entry"
    else
      next="$next:$entry"
    fi
  done
  EXTRA_MOUNTS="$next"
  write_meta "$PROJECT_ID" "$PROJECT_ROOT"
  info "removed mount: $abs"
}

list_extra_mounts() {
  local line host dest
  printf 'primary: %s -> /workspace\n' "$PROJECT_ROOT"
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    host="${line%%|*}"
    dest="${line#*|}"
    printf 'extra:   %s -> %s\n' "$host" "$dest"
  done < <(parse_extra_mounts)
}
