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
    load_kv_file "$root/.osand" PROJECT_ID || die "invalid $root/.osand"
    id="${PROJECT_ID:-}"
    [[ -n "$id" ]] || die "invalid $root/.osand (missing PROJECT_ID)"
  else
    id="$(project_id_for "$root")"
  fi

  meta="$(meta_path "$id")"
  if [[ ! -f "$meta" ]]; then
    die "no sandbox for this directory; run: osand init"
  fi

  load_kv_file "$meta" \
    PROJECT_ROOT CONTAINER_NAME EXTRA_MOUNTS NETWORK_MODE CREATED_AT \
    || die "invalid $meta"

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
    created="$(kv_get "$meta" CREATED_AT || true)"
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
    load_kv_file "$(meta_path "$id")" PROJECT_ROOT || die "invalid meta for $id"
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
  local entry host base dest seen=""
  while IFS= read -r entry; do
    [[ -z "$entry" ]] && continue
    host="$(abs_path "$entry")"
    assert_mount_allowed "$host"
    base="$(basename "$host")"
    dest="/workspaces/$base"
    # Collision-safe rename
    if [[ " $seen " == *" $dest "* ]]; then
      dest="/workspaces/${base}-$(printf '%s' "$host" | shasum -a 256 | cut -c1-6)"
    fi
    seen+=" $dest"
    printf '%s|%s\n' "$host" "$dest"
  done < <(split_colon "${EXTRA_MOUNTS:-}")
}

add_extra_mount() {
  local abs current
  abs="$(abs_path "$1")"
  assert_mount_allowed "$abs"
  [[ -d "$abs" ]] || die "not a directory: $abs"

  current="${EXTRA_MOUNTS:-}"
  if [[ ":$current:" == *":$abs:"* ]]; then
    info "already mounted: $abs"
    return 0
  fi
  if [[ -z "$current" ]]; then
    EXTRA_MOUNTS="$abs"
  else
    EXTRA_MOUNTS="$(join_colon "$current" "$abs")"
  fi
  write_meta "$PROJECT_ID" "$PROJECT_ROOT"
  info "added mount: $abs"
}

rm_extra_mount() {
  local abs="$1"
  if [[ "$abs" != /* ]]; then
    abs="$(abs_path "$abs")"
  fi
  local entry next_items=()
  while IFS= read -r entry; do
    [[ -z "$entry" || "$entry" == "$abs" ]] && continue
    next_items+=("$entry")
  done < <(split_colon "${EXTRA_MOUNTS:-}")
  if [[ ${#next_items[@]} -eq 0 ]]; then
    EXTRA_MOUNTS=""
  else
    EXTRA_MOUNTS="$(join_colon "${next_items[@]}")"
  fi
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

set_network_mode() {
  local mode="$1"
  case "$mode" in
    open|allowlist) ;;
    *) die "network mode must be 'open' or 'allowlist'" ;;
  esac
  NETWORK_MODE="$mode"
  write_meta "$PROJECT_ID" "$PROJECT_ROOT"
  info "network mode set to $mode (takes effect on next start)"
}

show_network_mode() {
  printf 'network mode: %s\n' "${NETWORK_MODE:-allowlist}"
  if [[ "${NETWORK_MODE:-allowlist}" == "allowlist" ]]; then
    printf 'allowlist: internal Docker network; egress only via proxy (proxy/filter)\n'
  fi
}
