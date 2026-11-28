#!/usr/bin/env bash
# Network mode helpers (open vs allowlist).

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
    printf 'allowlist hosts: see proxy/filter in the osand repo\n'
  fi
}
