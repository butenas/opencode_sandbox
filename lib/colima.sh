#!/usr/bin/env bash
# Colima / Docker runtime helpers.

colima_running() {
  colima status >/dev/null 2>&1
}

ensure_colima() {
  require_cmd colima docker

  if colima_running; then
    return 0
  fi

  info "Colima is stopped; starting it..."
  # Resume the existing VM when one is already configured. A fresh install
  # prefers Apple Virtualization + virtiofs.
  if [[ -f "${COLIMA_HOME:-$HOME/.colima}/default/colima.yaml" ]]; then
    colima start
  elif colima start --help 2>&1 | grep -q -- '--vm-type'; then
    colima start --vm-type vz --mount-type virtiofs || colima start
  else
    colima start
  fi

  colima_running || die "Colima failed to start"
  info "Colima is running"
}

ensure_docker() {
  ensure_colima
  local attempt
  # The Docker socket can lag a moment behind "colima is running".
  for attempt in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
    if docker info >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  die "docker daemon is not reachable after starting Colima"
}
