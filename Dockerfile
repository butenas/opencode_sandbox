# osand sandbox: stay on the official OpenCode image (Alpine/musl) so the
# binary's dynamic linker matches. Copying that binary onto Debian breaks with:
#   exec /usr/local/bin/opencode: no such file or directory
ARG OPENCODE_VERSION=2.4.2
FROM ghcr.io/anomalyco/opencode:${OPENCODE_VERSION}

USER root

RUN apk add --no-cache \
    bash \
    ca-certificates \
    curl \
    git \
    github-cli \
    shadow

# Match macOS host uid/gid so bind-mounted edits are owned by you.
# Do NOT rename existing Alpine groups (macOS staff is often GID 20).
ARG HOST_UID=1000
ARG HOST_GID=1000
ARG HOST_USER=osand

RUN set -eux; \
  if ! getent group "${HOST_GID}" >/dev/null 2>&1; then \
    groupadd -g "${HOST_GID}" "${HOST_USER}"; \
  fi; \
  if getent passwd "${HOST_UID}" >/dev/null 2>&1; then \
    existing="$(getent passwd "${HOST_UID}" | cut -d: -f1)"; \
    usermod -l "${HOST_USER}" -g "${HOST_GID}" -d "/home/${HOST_USER}" -m "${existing}" 2>/dev/null \
      || usermod -g "${HOST_GID}" -d "/home/${HOST_USER}" -m "${existing}" || true; \
  else \
    useradd -m -o -u "${HOST_UID}" -g "${HOST_GID}" -s /bin/bash "${HOST_USER}"; \
  fi; \
  mkdir -p "/home/${HOST_USER}/.config/opencode" "/home/${HOST_USER}/.local/share/opencode" /workspace /workspaces; \
  chown -R "${HOST_UID}:${HOST_GID}" "/home/${HOST_USER}" /workspace /workspaces

ENV HOME=/home/osand
USER ${HOST_UID}:${HOST_GID}
WORKDIR /workspace

ENTRYPOINT ["opencode"]
CMD []
