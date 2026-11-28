#!/usr/bin/env bash
# Image build and container lifecycle.

buildx_plugin_path() {
  # Homebrew installs docker-buildx outside the directories the Docker CLI
  # searches, so `docker buildx` stays "unknown" until the plugin is linked.
  local prefix candidate
  local candidates=()
  if command -v brew >/dev/null 2>&1; then
    prefix="$(brew --prefix docker-buildx 2>/dev/null || true)"
    if [[ -n "$prefix" ]]; then
      candidates+=("$prefix/bin/docker-buildx")
    fi
  fi
  candidates+=(
    /opt/homebrew/opt/docker-buildx/bin/docker-buildx
    /usr/local/opt/docker-buildx/bin/docker-buildx
    /opt/homebrew/lib/docker/cli-plugins/docker-buildx
    /usr/local/lib/docker/cli-plugins/docker-buildx
  )
  for candidate in "${candidates[@]}"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  return 1
}

ensure_buildx() {
  if docker buildx version >/dev/null 2>&1; then
    return 0
  fi

  local plugin dest
  plugin="$(buildx_plugin_path)" || return 1
  dest="${HOME}/.docker/cli-plugins/docker-buildx"
  mkdir -p "${HOME}/.docker/cli-plugins"
  if [[ -L "$dest" || ! -e "$dest" ]]; then
    ln -sfn "$plugin" "$dest"
  fi
  docker buildx version >/dev/null 2>&1
}

docker_build() {
  # Never set DOCKER_BUILDKIT=0. That selects the deprecated legacy builder.
  if ensure_buildx; then
    docker buildx build --load "$@"
  else
    docker build "$@"
  fi
}

build_images() {
  ensure_docker
  local uid gid
  uid="$(id -u)"
  gid="$(id -g)"

  info "building $OSAND_IMAGE (OpenCode ${OSAND_OPENCODE_VERSION})..."
  docker_build \
    --build-arg "OPENCODE_VERSION=${OSAND_OPENCODE_VERSION}" \
    --build-arg "HOST_UID=${uid}" \
    --build-arg "HOST_GID=${gid}" \
    -t "$OSAND_IMAGE" \
    "$OSAND_ROOT"

  info "building $OSAND_PROXY_IMAGE..."
  docker_build -t "$OSAND_PROXY_IMAGE" "$OSAND_ROOT/proxy"
}

container_running() {
  local name="$1"
  [[ "$(docker inspect -f '{{.State.Running}}' "$name" 2>/dev/null || echo false)" == "true" ]]
}

container_exists() {
  local name="$1"
  docker inspect "$name" >/dev/null 2>&1
}

stop_container() {
  local name="$1"
  if container_exists "$name"; then
    docker rm -f "$name" >/dev/null 2>&1 || true
    info "stopped $name"
  else
    info "no container named $name"
  fi
}

proxy_name_for() {
  printf '%s-proxy\n' "$1"
}

stop_sandbox_stack() {
  local cname="$1"
  stop_container "$cname"
  stop_container "$(proxy_name_for "$cname")"
}

ensure_networks() {
  docker network inspect "$OSAND_NETWORK_INTERNAL" >/dev/null 2>&1 \
    || docker network create --internal "$OSAND_NETWORK_INTERNAL" >/dev/null \
    || return 1
  docker network inspect "$OSAND_NETWORK_EGRESS" >/dev/null 2>&1 \
    || docker network create "$OSAND_NETWORK_EGRESS" >/dev/null \
    || return 1
}

ensure_proxy() {
  local cname="$1"
  local pname
  pname="$(proxy_name_for "$cname")"

  ensure_networks || return 1

  if container_running "$pname"; then
    # Ensure dual-homed even if an older proxy was left running.
    docker network connect "$OSAND_NETWORK_INTERNAL" "$pname" 2>/dev/null || true
    docker network connect "$OSAND_NETWORK_EGRESS" "$pname" 2>/dev/null || true
    return 0
  fi
  stop_container "$pname"

  # Egress network first (outbound NAT), then attach to internal for the agent.
  docker run -d \
    --name "$pname" \
    --network "$OSAND_NETWORK_EGRESS" \
    --restart unless-stopped \
    "$OSAND_PROXY_IMAGE" >/dev/null || return 1

  docker network connect "$OSAND_NETWORK_INTERNAL" "$pname" || return 1

  # Brief wait for tinyproxy to listen
  sleep 1
  container_running "$pname" || return 1
}

stop_proxy() {
  local cname="$1"
  stop_container "$(proxy_name_for "$cname")"
}

# Populate global OSAND_DOCKER_ARGS for the project container.
build_docker_run_args() {
  OSAND_DOCKER_ARGS=()
  local home_in_ctr="/home/osand"

  local term="${TERM:-xterm-256color}"
  # TUIs often exit immediately under dumb/unknown terminals.
  case "$term" in
    dumb|unknown|"") term=xterm-256color ;;
  esac

  OSAND_DOCKER_ARGS+=(--name "$CONTAINER_NAME")
  OSAND_DOCKER_ARGS+=(-it)
  OSAND_DOCKER_ARGS+=(--rm)
  OSAND_DOCKER_ARGS+=(-w /workspace)
  OSAND_DOCKER_ARGS+=(-e "HOME=${home_in_ctr}")
  OSAND_DOCKER_ARGS+=(-e "TERM=${term}")
  OSAND_DOCKER_ARGS+=(-e "COLORTERM=${COLORTERM:-truecolor}")
  OSAND_DOCKER_ARGS+=(-v "${PROJECT_ROOT}:/workspace")
  OSAND_DOCKER_ARGS+=(-v "${PROJECT_DIR}/config:${home_in_ctr}/.config/opencode")
  OSAND_DOCKER_ARGS+=(-v "${PROJECT_DIR}/data:${home_in_ctr}/.local/share/opencode")

  local line host dest
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    host="${line%%|*}"
    dest="${line#*|}"
    OSAND_DOCKER_ARGS+=(-v "${host}:${dest}")
  done < <(parse_extra_mounts)

  if [[ -n "${GH_TOKEN:-}" ]]; then
    OSAND_DOCKER_ARGS+=(-e "GH_TOKEN=${GH_TOKEN}")
    OSAND_DOCKER_ARGS+=(-e "GITHUB_TOKEN=${GH_TOKEN}")
  fi

  if [[ "${NETWORK_MODE:-allowlist}" == "allowlist" ]]; then
    local pname
    pname="$(proxy_name_for "$CONTAINER_NAME")"
    # Internal network has no default route — only the proxy can reach the internet.
    OSAND_DOCKER_ARGS+=(--network "$OSAND_NETWORK_INTERNAL")
    OSAND_DOCKER_ARGS+=(-e "HTTP_PROXY=http://${pname}:8888")
    OSAND_DOCKER_ARGS+=(-e "HTTPS_PROXY=http://${pname}:8888")
    OSAND_DOCKER_ARGS+=(-e "http_proxy=http://${pname}:8888")
    OSAND_DOCKER_ARGS+=(-e "https_proxy=http://${pname}:8888")
    # Keep loopback off the proxy so the TUI can reach its local server.
    OSAND_DOCKER_ARGS+=(-e "NO_PROXY=localhost,127.0.0.1,::1")
    OSAND_DOCKER_ARGS+=(-e "no_proxy=localhost,127.0.0.1,::1")
  fi
}

start_sandbox() {
  ensure_docker
  load_project_from_cwd

  if container_running "$CONTAINER_NAME"; then
    info "container already running: $CONTAINER_NAME"
    info "run: docker attach $CONTAINER_NAME   (or: osand stop && osand start)"
    die "refusing to start a second instance"
  fi
  stop_container "$CONTAINER_NAME"

  GH_TOKEN="$(keychain_get_github || true)"
  export GH_TOKEN

  local mode="${NETWORK_MODE:-allowlist}"
  if [[ "$mode" == "allowlist" ]]; then
    ensure_proxy "$CONTAINER_NAME" \
      || die "proxy failed; refusing to start in allowlist mode (fix proxy, or: osand network open)"
  else
    stop_proxy "$CONTAINER_NAME" || true
  fi

  build_docker_run_args

  info "starting OpenCode in $CONTAINER_NAME (network=$mode)"
  if [[ -z "${GH_TOKEN:-}" ]]; then
    info "note: no GitHub PAT in Keychain (osand secret set github)"
  fi
  # --standalone keeps the server in-process. The default background service
  # model is a poor fit for ephemeral docker run -it --rm containers.
  exec docker run "${OSAND_DOCKER_ARGS[@]}" "$OSAND_IMAGE" --standalone
}
