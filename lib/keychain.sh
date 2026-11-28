#!/usr/bin/env bash
# macOS Keychain helpers for GitHub PAT.

OSAND_KC_SERVICE_GITHUB="${OSAND_KC_SERVICE_GITHUB:-osand.github}"
OSAND_KC_ACCOUNT_GITHUB="${OSAND_KC_ACCOUNT_GITHUB:-token}"

keychain_set_github() {
  require_cmd security
  local token="${1:-}"
  if [[ -z "$token" ]]; then
    if [[ -t 0 ]]; then
      printf 'Paste fine-grained GitHub PAT (input hidden): ' >&2
      stty -echo
      IFS= read -r token
      stty echo
      printf '\n' >&2
    else
      IFS= read -r token
    fi
  fi
  [[ -n "$token" ]] || die "empty token"

  # Delete existing item if present, then add.
  security delete-generic-password -s "$OSAND_KC_SERVICE_GITHUB" -a "$OSAND_KC_ACCOUNT_GITHUB" >/dev/null 2>&1 || true
  security add-generic-password \
    -s "$OSAND_KC_SERVICE_GITHUB" \
    -a "$OSAND_KC_ACCOUNT_GITHUB" \
    -w "$token" \
    -U >/dev/null
  info "GitHub PAT stored in Keychain ($OSAND_KC_SERVICE_GITHUB)"
}

keychain_clear_github() {
  require_cmd security
  if security delete-generic-password -s "$OSAND_KC_SERVICE_GITHUB" -a "$OSAND_KC_ACCOUNT_GITHUB" >/dev/null 2>&1; then
    info "GitHub PAT removed from Keychain"
  else
    info "no GitHub PAT in Keychain"
  fi
}

keychain_get_github() {
  require_cmd security
  security find-generic-password -s "$OSAND_KC_SERVICE_GITHUB" -a "$OSAND_KC_ACCOUNT_GITHUB" -w 2>/dev/null || true
}

keychain_has_github() {
  require_cmd security
  security find-generic-password \
    -s "$OSAND_KC_SERVICE_GITHUB" \
    -a "$OSAND_KC_ACCOUNT_GITHUB" >/dev/null 2>&1
}
