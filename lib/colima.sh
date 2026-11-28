#!/usr/bin/env bash
# Colima / Docker runtime helpers.

ensure_colima() {
  require_cmd colima docker

  if colima status >/dev/null 2>&1; then
    return 0
  fi

  info "starting Colima..."
  # Prefer Apple Virtualization + virtiofs when available.
  if colima start --help 2>&1 | grep -q -- '--vm-type'; then
    colima start --vm-type vz --mount-type virtiofs || colima start
  else
    colima start
  fi

  colima status >/dev/null 2>&1 || die "Colima failed to start"
  info "Colima is running"
}

ensure_docker() {
  ensure_colima
  docker info >/dev/null 2>&1 || die "docker daemon is not reachable (is Colima running?)"
}
