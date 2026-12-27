#!/usr/bin/env bash
set -euo pipefail

# Checks or installs bubblewrap, the sandbox that Codex uses on Linux.
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=scripts/tooling/tooling-lib.sh
source "$SCRIPT_DIR/tooling-lib.sh"

INSTALL_MODE=0
VERIFY_ONLY=0

log() { echo "[codex-sandbox-prereqs] $*"; }
warn() { echo "[codex-sandbox-prereqs][WARN] $*" >&2; }
err() { echo "[codex-sandbox-prereqs][ERR] $*" >&2; }

usage() {
  cat <<EOF
Usage:
  sudo ./codex-sandbox-prereqs.sh --install
  ./codex-sandbox-prereqs.sh --verify

Checks that:
  - this is WSL with a supported Linux
  - bwrap is on PATH and runs
  - user namespaces are available to normal users
  - a small isolated command runs

--install adds the bubblewrap package first.
EOF
}

for arg in "$@"; do
  case "$arg" in
    --install)
      INSTALL_MODE=1
      ;;
    --verify)
      VERIFY_ONLY=1
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      err "Unknown argument: $arg"
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "$INSTALL_MODE" -eq 0 && "$VERIFY_ONLY" -eq 0 ]]; then
  VERIFY_ONLY=1
fi

if [[ "$INSTALL_MODE" -eq 1 && "$VERIFY_ONLY" -eq 1 ]]; then
  err "Use either --install or --verify, not both."
  exit 1
fi

install_bubblewrap() {
  if [[ "$(id -u)" -ne 0 ]]; then
    err "Install mode requires root: sudo $0 --install"
    exit 1
  fi

  log 'Installing bubblewrap'
  tooling_install bubblewrap
}

check_userns() {
  local clone_file="/proc/sys/kernel/unprivileged_userns_clone"
  local max_file="/proc/sys/user/max_user_namespaces"

  if [[ -r "$clone_file" ]]; then
    case "$(cat "$clone_file")" in
      1) log "unprivileged_userns_clone is enabled." ;;
      0)
        warn "unprivileged_userns_clone is disabled."
        return 1
        ;;
      *) warn "Unexpected unprivileged_userns_clone value: $(cat "$clone_file")" ;;
    esac
  fi

  if [[ -r "$max_file" ]]; then
    if [[ "$(cat "$max_file")" -le 0 ]]; then
      warn "max_user_namespaces is not positive: $(cat "$max_file")"
      return 1
    fi
    log "max_user_namespaces is positive: $(cat "$max_file")"
  fi
}

verify_bwrap() {
  if ! command -v bwrap >/dev/null 2>&1; then
    err "bwrap is not on PATH. Run: sudo $0 --install"
    exit 1
  fi

  log "bwrap found: $(command -v bwrap)"
  local version
  version=$(bwrap --version) || { err 'Cannot run bubblewrap.'; exit 1; }
  [[ $version == 'bubblewrap '* ]] || { err 'Unexpected bubblewrap version output.'; exit 1; }
  log "bwrap version: $version"

  if ! check_userns; then
    warn "Codex may warn if user namespaces are unavailable in this WSL kernel."
  fi

  if ! bwrap --unshare-user --unshare-pid --proc /proc --dev /dev --ro-bind / / -- /bin/true; then
    err "bubblewrap is installed but an isolated sandbox smoke command failed."
    exit 1
  fi
  log "isolated bubblewrap smoke command passed."

  log "Codex sandbox prerequisite check complete."
}

main() {
  tooling_system || exit 1

  if [[ "$INSTALL_MODE" -eq 1 ]]; then
    install_bubblewrap
  fi

  verify_bwrap
}

main "$@"
