#!/usr/bin/env bash
set +x
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

# ssh-install.sh — deterministic SSH auto-add installer for WSL
#
# PURPOSE
# Establishes a persistent, non-interactive SSH authentication environment for WSL.
# This script is responsible for INSTALLATION and KEY ROTATION only.
# Runtime behaviour is handled by generated components.
#
# CORE GUARANTEES
#
# 1. First-time install is INTERACTIVE
#    - First setup prompts here or during preparation of an encrypted PEM pair.
#    - Prompting is done via /dev/tty, so it works even when run with sudo.
#    - If no TTY is available, the installer FAILS HARD unless explicitly overridden.
#
# 2. Encrypted-at-rest passphrase storage
#    - For each key id defined in keys.list, the following are created:
#
#        ~/.ssh/autoadd/.passkey.<id>        (random per-key encryption secret)
#        ~/.ssh/autoadd/.passphrase.<id>.enc (encrypted SSH key passphrase)
#
#    - No plaintext passphrases are stored.
#    - Encryption uses OpenSSL + PBKDF2.
#    - Files are user-owned and permission-restricted (0600).
#
# 3. Non-interactive runtime
#    - SSH keys are loaded automatically without prompting.
#    - ssh-agent is reused if alive, or started safely with timeouts if missing.
#    - Terminals that open at the same time share one agent. The first one starts it.
#    - The agent runs as a service of the login (ssh-autoadd). As a program of the
#      terminal it would keep Linux running after the last window is closed.
#      Only where systemd is missing the terminal starts it.
#    - Agent environment is persisted to:
#
#        ~/.ssh/autoadd/agent.env
#
#    - Runtime shells never block or ask for input.
#
# 4. Correct shell environment propagation
#    - Shell startup is patched so that every new WSL shell:
#        a) sources agent.env (rehydrates SSH_AUTH_SOCK / SSH_AGENT_PID)
#        b) runs the loader to start/reuse agent and add keys
#        c) re-sources agent.env if a new agent was started
#
#    - As a result:
#        * ssh-add -l works immediately after `wsl`
#        * wsl sh -lc 'ssh-add -l' works from non-interactive login shells
#        * no manual sourcing is required
#        * environment variables are available in the current shell
#
# 5. Registry discipline (keys.list)
#    - keys.list is treated as user-owned configuration.
#    - The installer validates and normalises it but NEVER overwrites it.
#    - Malformed entries cause explicit failure.
#
# 6. No silent security downgrade
#    - The installer never silently:
#        * uses empty passphrases
#        * weakens encryption
#        * skips prompting
#
#    - Empty passphrases are allowed ONLY if explicitly requested.
#
# OPERATIONAL MODES
#
# - Standard install:
#       sudo ssh-install.sh
#
# - Force passphrase rotation:
#       sudo ssh-install.sh --force-reencrypt
#
# - Verification only (no changes):
#       ssh-install.sh --verify
#
# - Force full reinstall
#       sudo ssh-install.sh --reinstall:
#   Destroys ALL script-generated SSH autoadd state and rebuilds it
#   deterministically from the current keys.list. Automatically implies
#   --force-reencrypt. SSH keys and keys.list are NEVER touched.
#
# REINSTALL GUARANTEES
#
# --reinstall provides a CLEAN, DETERMINISTIC rebuild of all SSH autoadd
# derived state from the CURRENT keys.list.
#
# Guarantees:
#   - All script-generated artifacts are removed before reinstall
#   - SSH keys and keys.list are NEVER modified or deleted
#   - Managed blocks in ~/.ssh/config, ~/.bashrc, and ~/.profile are fully regenerated
#   - Reinstall ALWAYS implies --force-reencrypt
#   - A key without a passphrase needs --allow-empty. Without it nothing is removed
#   - Runtime ssh-agent state is best-effort cleaned but live shells may retain keys
#
# Non-goals:
#   - No inference of key rotation
#   - No historical reconciliation
#   - No silent destructive actions
#
# HEALTH CHECKS (AUTHORITATIVE)
#
# If something appears broken later, ONLY these checks matter:
#
#   ssh-add -l
#   ls ~/.ssh/autoadd/agent.env
#   ls ~/.ssh/autoadd/.passphrase.*.enc
#
# If all three pass, the system is healthy.
#
# NON-GOALS
#
# This script does NOT:
#   - generate SSH keys
#   - sync keys across machines
#   - integrate with GUI agents or Windows OpenSSH
#   - prompt at runtime

MODE="install"
TARGET_USER=""
FORCE_REENCRYPT=0
ALLOW_EMPTY=0
REINSTALL=0
ASSUME_YES=0
AUTH_RETRY_LIMIT=5
REQUIRE_LOADED=0
PARSED_KEYS_FILE=""

log()  { echo "[ssh-install] $*"; }
warn() { echo "[ssh-install][WARN] $*" >&2; }
die()  { echo "[ssh-install][ERR] $*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || die "missing: $1"; }
usage() {
  cat <<'EOF'
Usage:
  ssh-install.sh [--install|--verify] [--user <name>] [--require-loaded]
                 [--force-reencrypt] [--allow-empty] [--reinstall --yes]

--verify is read-only. --reinstall removes only the script-generated autoadd
state after an explicit confirmation; private keys and keys.list are preserved.
With --verify, add --require-loaded to check every registered key in this shell's SSH agent.
EOF
}

selected_mode=""
while [ $# -gt 0 ]; do
  if [[ $1 == --install || $1 == --verify ]]; then
    [[ -z $selected_mode || $selected_mode == "$1" ]] || die 'Select one SSH operation.'
    selected_mode=$1
  fi
  case "$1" in
    --help|-h) usage; exit 0 ;;
    --install) MODE="install" ;;
    --verify)  MODE="verify" ;;
    --require-loaded) REQUIRE_LOADED=1 ;;
    --user) shift; TARGET_USER="${1:-}"; [ -n "$TARGET_USER" ] || { echo "[ssh-install][ERR] --user requires value" >&2; exit 1; } ;;
    --force-reencrypt) FORCE_REENCRYPT=1 ;;
    --allow-empty) ALLOW_EMPTY=1 ;;
    --reinstall) REINSTALL=1 ;;
    --yes) ASSUME_YES=1 ;;
    *) echo "[ssh-install][ERR] Unknown arg: $1" >&2; exit 1 ;;
  esac
  shift
done

if [[ $REQUIRE_LOADED == 1 && $MODE != verify ]]; then die '--require-loaded requires --verify'; fi
if [ "$MODE" = "verify" ] && [ "$REINSTALL" -eq 1 ]; then
  die "--reinstall is not permitted with --verify"
fi

resolve_user() {
  if [ -n "$TARGET_USER" ]; then echo "$TARGET_USER"; return; fi
  if [ "$(id -u)" -eq 0 ]; then
    [ -n "${SUDO_USER:-}" ] || die "Run with --user <name> when root"
    echo "$SUDO_USER"; return
  fi
  id -un
}

# shellcheck source=scripts/ssh/ssh-lib.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/ssh-lib.sh"

USER_NAME="$(resolve_user)"
[[ $(id -u) == 0 || $USER_NAME == "$(id -un)" ]] || die "Run this as $USER_NAME, or as root with sudo."
USER_HOME="$(getent passwd "$USER_NAME" | awk -F: '{print $6}')"
[ -n "$USER_HOME" ] || die "Cannot resolve home for $USER_NAME"

SSH_DIR="$USER_HOME/.ssh"
AUTO_DIR="$SSH_DIR/autoadd"
KEYS_LIST="$AUTO_DIR/keys.list"
LOADER="$AUTO_DIR/load_keys.sh"
AGENT_ENV="$AUTO_DIR/agent.env"
BASHRC="$USER_HOME/.bashrc"
BASHPROFILE="$USER_HOME/.bash_profile"
PROFILE="$USER_HOME/.profile"
SSH_CONFIG="$SSH_DIR/config"

[ ! -L "$SSH_DIR" ] || die "SSH directory must not be a symlink: $SSH_DIR"
[ ! -e "$SSH_DIR" ] || [ -d "$SSH_DIR" ] || die "SSH path exists but is not a directory: $SSH_DIR"
[ ! -L "$AUTO_DIR" ] || die "SSH autoadd directory must not be a symlink: $AUTO_DIR"
[ ! -e "$AUTO_DIR" ] || [ -d "$AUTO_DIR" ] || die "SSH autoadd path exists but is not a directory: $AUTO_DIR"

[[ $(realpath -e -- "$USER_HOME") == "$USER_HOME" && "$USER_HOME" != / ]] || die 'Unsafe user home'
for target in "$KEYS_LIST" "$LOADER" "$AGENT_ENV" "$BASHRC" "$BASHPROFILE" "$PROFILE" "$SSH_CONFIG"; do
  [[ ! -L "$target" && ( ! -e "$target" || ( -f "$target" && $(stat -c %h "$target") == 1 ) ) ]] ||
    die "Unsafe SSH setup file: $target"
done

for c in ssh ssh-agent ssh-add ssh-keygen openssl sed awk mktemp perl dd flock; do need "$c"; done
need setsid || die "missing: setsid (install util-linux)"

# Reinstall Teardown
reinstall_teardown() {
  log "REINSTALL MODE — derived SSH autoadd state will be destroyed"
  cat <<EOF

This will REMOVE script-generated state only:

  - ~/.ssh/autoadd/load_keys.sh
  - ~/.ssh/autoadd/agent.env
  - ~/.ssh/autoadd/.passkey.*
  - ~/.ssh/autoadd/.passphrase.*.enc
  - AUTOADD block in ~/.ssh/config
  - SSH-AUTOADD block in ~/.bashrc
  - SSH-AUTOADD-PROFILE block in ~/.profile

SSH keys and keys.list are NOT touched.

EOF

  if [ "$ASSUME_YES" -ne 1 ]; then
    [ -r /dev/tty ] || die "No TTY available for reinstall confirmation"
    read -rp "Type 'yes' to proceed: " ans </dev/tty
    [ "$ans" = "yes" ] || die "reinstall aborted"
  fi

  rm -f "$LOADER" "$AGENT_ENV" 2>/dev/null || true
  rm -f "$AUTO_DIR"/.passkey.* "$AUTO_DIR"/.passphrase.*.enc 2>/dev/null || true

  # Best-effort unload of autoadd-managed keys from agent
  if [ -n "${SSH_AUTH_SOCK:-}" ] && ssh-add -l >/dev/null 2>&1; then
    if [ -f "$KEYS_LIST" ]; then
      while IFS='|' read -r key _ id; do
        key="${key/#\~/$USER_HOME}"
        if [ -f "$key" ]; then
          ssh-add -d "$key" >/dev/null 2>&1 || true
        fi
      done <"$KEYS_LIST"
    else
      warn "keys.list missing during reinstall teardown; skipping agent key unload"
    fi
  else
    warn "ssh-agent not available; live shells may retain loaded keys"
  fi

  [ -f "$SSH_CONFIG" ] && perl -0777 -i -pe 's/# --- AUTOADD START ---.*?# --- AUTOADD END ---\n?//s' "$SSH_CONFIG"
  [ -f "$BASHRC" ] && perl -0777 -i -pe 's/# >>> SSH-AUTOADD START >>>.*?# <<< SSH-AUTOADD END <<<\n?//s' "$BASHRC"
  [ -f "$PROFILE" ] && perl -0777 -i -pe 's/# >>> SSH-AUTOADD-PROFILE START >>>.*?# <<< SSH-AUTOADD-PROFILE END <<<\n?//s' "$PROFILE"

  # Reassert config ownership and permissions
  if [ -f "$SSH_CONFIG" ]; then
    chown "$USER_NAME:$USER_NAME" "$SSH_CONFIG"
    chmod 600 "$SSH_CONFIG"
  fi

  FORCE_REENCRYPT=1
  log "reinstall teardown complete"
}

# A login shell reads .bash_profile if there is one, and .profile otherwise. Never
# create .bash_profile: on Ubuntu and Debian it would hide the existing .profile.
ensure_bash_profile_sources_bashrc() {
  [ -f "$BASHPROFILE" ] || return 0
  if ! grep -q '^[[:space:]]*\.[[:space:]]\+\~\/\.bashrc' "$BASHPROFILE" 2>/dev/null \
     && ! grep -q '^[[:space:]]*source[[:space:]]\+\~\/\.bashrc' "$BASHPROFILE" 2>/dev/null; then
    cat >>"$BASHPROFILE" <<'EOF'

# Ensure login shells load interactive configuration
if [ -f ~/.bashrc ]; then
  . ~/.bashrc
fi
EOF
    chown "$USER_NAME:$USER_NAME" "$BASHPROFILE"
  fi
}

# Ensure keys.list exists (do NOT overwrite if present)
if [ ! -f "$KEYS_LIST" ]; then
  if [ "$MODE" = "verify" ]; then
    die "keys.list missing; verify requires real entries"
  fi
  if [ "$REINSTALL" -eq 1 ]; then
    die "keys.list missing during --reinstall; populate it and re-run"
  fi
  # There is no registry to parse in this first-install case. Create only the
  # documented template, then stop so the user can supply real entries.
  mkdir -p "$SSH_DIR" "$AUTO_DIR"
  chmod 700 "$SSH_DIR" "$AUTO_DIR"
  chown "$USER_NAME:$USER_NAME" "$SSH_DIR" "$AUTO_DIR"
  cat >"$KEYS_LIST" <<EOF
# key_path|host_or_hostname|id_tag
# ~/.ssh/id_ed25519|github.com|github
# ~/.ssh/id_ed25519_client|client.example.com|client-prod
EOF
  chown "$USER_NAME:$USER_NAME" "$KEYS_LIST"
  chmod 600 "$KEYS_LIST"
  log "created keys.list template at $KEYS_LIST (edit it, then re-run installer)"
  if [ "$MODE" = "verify" ]; then
    die "keys.list missing; template created but verify requires real entries"
  fi
  log "no valid entries yet; exiting cleanly"
  exit 0
fi

parse_keys() {
  # Output valid records: key|host|id
  local line key host id n=0
  local -A seen_ids=()
  while IFS= read -r line || [ -n "${line:-}" ]; do
    line="${line%$'\r'}"
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    [[ "$line" =~ ^[[:space:]]*# ]] && continue

    # Must have exactly 3 fields
    if [ "$(printf "%s" "$line" | awk -F'|' '{print NF}')" -ne 3 ]; then
      die "keys.list malformed (expected 3 fields): $line"
    fi

    IFS='|' read -r key host id <<<"$line"

    [ -n "${key// }" ]  || die "keys.list empty key_path: $line"
    [ -n "${host// }" ] || die "keys.list empty host: $line"
    [ -n "${id// }" ]   || die "keys.list empty id: $line"

    # Reject control chars and whitespace in key/host entries.
    if printf "%s" "$key" | grep -qE '[[:cntrl:][:space:]]'; then
      die "keys.list key_path contains whitespace/control chars: '$key'"
    fi
    if printf "%s" "$host" | grep -qE '[[:cntrl:][:space:]]'; then
      die "keys.list host contains whitespace/control chars: '$host'"
    fi

    if [[ ! "$key" =~ ^\~/\.ssh/[^/]+$ ]] || ! ssh_key_name_ok "${key##*/}"; then
      die "Unsafe registry key path: $key"
    fi
    local private="$SSH_DIR/${key##*/}"
    [[ -f "$private" && ! -L "$private" && $(stat -c %h "$private") == 1 ]] || die "Unsafe or missing registered key: $private"
    # ID must be strict filename-safe token and unique.
    if [[ ! $id =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
      die "keys.list id contains unsupported chars: '$id' (allowed: A-Z a-z 0-9 . _ -)"
    fi
    for target in "$AUTO_DIR/.passkey.$id" "$AUTO_DIR/.passphrase.$id.enc" "$private.pub"; do
      [[ ! -L "$target" && ( ! -e "$target" || ( -f "$target" && $(stat -c %h "$target") == 1 ) ) ]] || die "Unsafe SSH file: $target"
    done
    if [ "${seen_ids["${id,,}"]+x}" = "x" ]; then
      die "keys.list duplicate id: '$id'"
    fi
    seen_ids["${id,,}"]=1

    n=$((n+1))
    printf "%s|%s|%s\n" "$key" "$host" "$id"
  done <"$KEYS_LIST"

  [ "$n" -gt 0 ] || die "keys.list has no valid entries"
}

# Parse exactly once in the parent shell before generated SSH state, hooks, or
# configuration are changed. Process substitution would hide a parser failure
# from set -e, so every later consumer reads this validated private file.
PARSED_KEYS_FILE="$(mktemp /tmp/wsl-keys.parsed.XXXXXX)"
trap 'rm -f -- "$PARSED_KEYS_FILE"' EXIT
parse_keys > "$PARSED_KEYS_FILE"
chmod 600 "$PARSED_KEYS_FILE"

if [ "$MODE" != "verify" ]; then
  mkdir -p "$SSH_DIR" "$AUTO_DIR"
  chmod 700 "$SSH_DIR" "$AUTO_DIR"
  chown "$USER_NAME:$USER_NAME" "$SSH_DIR" "$AUTO_DIR"
  chown "$USER_NAME:$USER_NAME" "$KEYS_LIST"
  chmod 600 "$KEYS_LIST"
fi

# A key that could not be set up again keeps the present setup.
if (( REINSTALL && ! ALLOW_EMPTY )); then
  while IFS='|' read -r key _ id; do
    if ssh_derive "${key/#\~/$USER_HOME}" '' > /dev/null; then die "$id has no passphrase. Nothing was changed. Add --allow-empty to set it up like that."; fi
  done < "$PARSED_KEYS_FILE"
fi
[ "$REINSTALL" -eq 1 ] && reinstall_teardown

# Parser preflight has succeeded; only now may the installer create or edit
# shell hooks and other derived SSH state.
if [ "$MODE" != "verify" ]; then
  [ -f "$BASHRC" ] || { : >"$BASHRC"; chown "$USER_NAME:$USER_NAME" "$BASHRC"; chmod 644 "$BASHRC"; }
  [ -f "$PROFILE" ] || { : >"$PROFILE"; chown "$USER_NAME:$USER_NAME" "$PROFILE"; chmod 644 "$PROFILE"; }
fi

decrypt_stored_passphrase() {
  local passkey="$1"
  local passenc="$2"
  openssl enc -d -aes-256-cbc -pbkdf2 -pass file:"$passkey" -in "$passenc" 2>/dev/null
}

stored_passphrase_unlocks_key() {
  local key="$1"
  local passkey="$2"
  local passenc="$3"
  local pass=""
  pass="$(decrypt_stored_passphrase "$passkey" "$passenc")" || return 1
  ssh_derive "$key" "$pass" >/dev/null 2>&1 || return 1
  return 0
}

ensure_public_companion() {
  # A public companion is reproducible from its private key.  Fresh WSL
  # recovery may legitimately have the durable private key and registry but
  # lack <key>.pub, so repair that harmless omission only after the private
  # key and its encrypted passphrase artifact have both been verified.
  local key="$1"
  local passkey="$2"
  local passenc="$3"
  local public_key="${key}.pub"
  local public_new="${public_key}.new"
  local derived pass expected existing

  [ ! -L "$public_key" ] || die "public key companion must not be a symlink: $public_key"
  [ ! -e "$public_key" ] || [ -f "$public_key" ] || die "public key companion must be a regular file: $public_key"
  [[ ! -e $public_new && ! -L $public_new ]] || die "interrupted public-key repair artifact exists: $public_new"

  pass="$(decrypt_stored_passphrase "$passkey" "$passenc")" || die "could not decrypt stored passphrase while validating public key companion: $key"
  derived="$(mktemp "${SSH_DIR}/.$(basename "$key").public.XXXXXX")"
  if ! ssh_derive "$key" "$pass" >"$derived"; then
    rm -f -- "$derived"
    unset pass
    die "could not derive public key companion from private key: $key"
  fi
  unset pass

  expected="$(awk 'NF >= 2 { print $1 " " $2; exit }' "$derived")"
  [ -n "$expected" ] || { rm -f -- "$derived"; die "derived public key is empty: $key"; }

  if [ -f "$public_key" ]; then
    ssh-keygen -lf "$public_key" >/dev/null 2>&1 || { rm -f -- "$derived"; die "public key companion is not parseable: $public_key"; }
    existing="$(awk 'NF >= 2 { print $1 " " $2; exit }' "$public_key")"
    [ "$existing" = "$expected" ] || { rm -f -- "$derived"; die "public key companion does not match private key: $public_key"; }
    rm -f -- "$derived"
    return 0
  fi

  install -o "$USER_NAME" -g "$USER_NAME" -m 0644 "$derived" "$public_new"
  mv -nT -- "$public_new" "$public_key"
  if [[ -e $public_new ]]; then
    rm -f -- "$public_new" "$derived"
    die "Public companion appeared during repair: $public_key"
  fi
  rm -f -- "$derived"
  log "repaired missing public key companion: $public_key"
}

# The key files whose passphrase has to be typed, so that each question can say how many there are.
locked_keys() {
  local key id
  while IFS='|' read -r key _ id; do
    [[ $FORCE_REENCRYPT == 1 || ! -f $AUTO_DIR/.passphrase.$id.enc ]] || continue
    key=${key/#\~/$USER_HOME}
    chmod 600 "$key"
    if [[ $ALLOW_EMPTY == 1 ]] && ssh_derive "$key" '' >/dev/null; then continue; fi
    printf '%s\n' "$key"
  done < "$PARSED_KEYS_FILE" | sort -u
}

create_or_reencrypt_artifacts() {
  local key_path host id locked count asked=0
  # One key can belong to several servers. It is typed once.
  local -A typed=()
  locked=$(locked_keys)
  count=$(grep -c . <<< "$locked" || true)
  if (( count )); then
    { printf '\nLinux needs the passphrase of each saved key once. Then it remembers it.\n' >/dev/tty; } 2>/dev/null || true
  fi
  while IFS='|' read -r key_path host id; do
    local key="$key_path"
    key="${key/#\~/$USER_HOME}"
    [ -f "$key" ] || die "missing key file for id=$id: $key"
    chmod 600 "$key"
    chown "$USER_NAME:$USER_NAME" "$key" 2>/dev/null || true

    local passkey="$AUTO_DIR/.passkey.$id"
    local passenc="$AUTO_DIR/.passphrase.$id.enc"

    # Validate the input before creating or replacing either saved artifact.
    local P derived
    if [ "$FORCE_REENCRYPT" -eq 1 ] || [ ! -f "$passenc" ]; then
      if [[ -n ${typed[$key]+typed} ]]; then
        P=${typed[$key]}
      else
        if grep -Fxq -- "$key" <<< "$locked"; then asked=$((asked + 1)); fi
        P="$(ssh_prompt "$key" "${key##*/}" "$AUTH_RETRY_LIMIT" "$ALLOW_EMPTY" "$asked of $count")"
        typed[$key]=$P
      fi
      if [[ -f $key.pub ]]; then
        derived=$(ssh_derive "$key" "$P") || die "could not read private key for id=$id"
        ssh_same_public "$derived" "$key.pub" || die "public key companion does not match private key for id=$id"
      fi
    elif [ ! -f "$passkey" ]; then
      die "missing encryption secret for id=$id. Use --force-reencrypt with the original passphrase."
    fi

    if [ ! -f "$passkey" ]; then
      local old_umask
      old_umask="$(umask)"
      umask 077
      openssl rand -hex 32 >"$passkey"
      umask "$old_umask"
      chmod 600 "$passkey"
      chown "$USER_NAME:$USER_NAME" "$passkey"
      log "created $passkey"
    else
      chmod 600 "$passkey" || true
      chown "$USER_NAME:$USER_NAME" "$passkey" || true
    fi

    # Ensure passenc exists OR reencrypt if forced
    if [ "$FORCE_REENCRYPT" -eq 1 ] || [ ! -f "$passenc" ]; then
      printf "%s" "$P" | openssl enc -aes-256-cbc -pbkdf2 -salt \
        -pass file:"$passkey" -out "$passenc"
      unset P
      chmod 600 "$passenc"
      chown "$USER_NAME:$USER_NAME" "$passenc"
      log "encrypted passphrase stored in $passenc"
    else
      chmod 600 "$passenc" || true
      chown "$USER_NAME:$USER_NAME" "$passenc" || true
    fi

    if ! stored_passphrase_unlocks_key "$key" "$passkey" "$passenc"; then
      die "stored passphrase does not unlock key for id=$id ($key). Re-run with --force-reencrypt and enter the correct passphrase."
    fi
    ensure_public_companion "$key" "$passkey" "$passenc"
  done < "$PARSED_KEYS_FILE"
}

write_loader() {
  cat >"$LOADER" <<'EOF'
#!/usr/bin/env bash
set +x
set -euo pipefail

AUTO_DIR="$HOME/.ssh/autoadd"
KEYS_LIST="$AUTO_DIR/keys.list"
AGENT_ENV="$AUTO_DIR/agent.env"
LOCK="$AUTO_DIR/.lock"
RUNTIME="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"
SOCKET="${RUNTIME%/}/ssh-autoadd.sock"

dbg() {
  if [ "${SSH_AUTOADD_DEBUG:-0}" = "1" ]; then
    echo "[ssh-autoadd] $*" >&2
  fi
}

run_timeout() {
  local secs="$1"; shift
  perl -e 'alarm $ARGV[0]; exec @ARGV[1..$#ARGV];' "$secs" "$@"
}

sanitize_line() { printf "%s" "${1%$'\r'}"; }

agent_responding() {
  local rc=0
  ssh-add -l >/dev/null 2>&1 || rc=$?
  [ "$rc" -eq 0 ] || [ "$rc" -eq 1 ]
}

persist_agent_env() {
  [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "$SSH_AUTH_SOCK" ] || return 1
  [[ $SSH_AUTH_SOCK != *"'"* && ! $SSH_AUTH_SOCK =~ [[:cntrl:]] ]] || return 1
  [[ -z ${SSH_AGENT_PID:-} || $SSH_AGENT_PID =~ ^[1-9][0-9]*$ ]] || return 1
  local tmp
  tmp=$(mktemp "$AUTO_DIR/.agent.XXXXXXXX") || return 1
  if ! {
    echo "export SSH_AUTH_SOCK='$SSH_AUTH_SOCK'"
    if [ -n "${SSH_AGENT_PID:-}" ]; then
      echo "export SSH_AGENT_PID='$SSH_AGENT_PID'"
    else
      echo "unset SSH_AGENT_PID"
    fi
  } >"$tmp" || ! mv -fT -- "$tmp" "$AGENT_ENV"; then
    rm -f -- "$tmp"
    return 1
  fi
}

use_current_agent_if_valid() {
  [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "$SSH_AUTH_SOCK" ] || return 1

  if [ -n "${SSH_AGENT_PID:-}" ] && ! kill -0 "$SSH_AGENT_PID" 2>/dev/null; then
    dbg "current SSH_AGENT_PID is stale: $SSH_AGENT_PID"
    return 1
  fi
  if ! agent_responding; then
    dbg "current SSH_AUTH_SOCK is not a usable agent: $SSH_AUTH_SOCK"
    return 1
  fi

  persist_agent_env || dbg "failed to persist current agent env"
  dbg "using current agent sock=${SSH_AUTH_SOCK} pid=${SSH_AGENT_PID:-unknown}"
  return 0
}

load_agent_env_if_valid() {
  [ -f "$AGENT_ENV" ] || return 1
  # shellcheck disable=SC1090
  . "$AGENT_ENV" || return 1

  [ -n "${SSH_AUTH_SOCK:-}" ] && [ -S "$SSH_AUTH_SOCK" ] || return 1
  if [ -n "${SSH_AGENT_PID:-}" ] && ! kill -0 "$SSH_AGENT_PID" 2>/dev/null; then
    dbg "persisted SSH_AGENT_PID is stale: $SSH_AGENT_PID"
    return 1
  fi
  if ! agent_responding; then
    dbg "persisted SSH_AUTH_SOCK is not usable: $SSH_AUTH_SOCK"
    return 1
  fi

  export SSH_AUTH_SOCK
  if [ -n "${SSH_AGENT_PID:-}" ]; then
    export SSH_AGENT_PID
  else
    unset SSH_AGENT_PID
  fi

  dbg "reused persisted agent sock=$SSH_AUTH_SOCK pid=${SSH_AGENT_PID:-unknown}"
  return 0
}

# WSL counts every program that a terminal has started. So an agent of the terminal would keep
# Linux running for good. As a service of the login it does not.
start_agent_as_service() {
  [ -d "${SOCKET%/*}" ] || return 1
  run_timeout 5 systemctl --user stop ssh-autoadd.service >/dev/null 2>&1 || true
  rm -f -- "$SOCKET"
  run_timeout 5 systemd-run --user --quiet --collect --unit=ssh-autoadd \
    --description='SSH agent with the keys of ssh-install.sh' ssh-agent -D -a "$SOCKET" >/dev/null 2>&1 || return 1
  export SSH_AUTH_SOCK="$SOCKET"
  local try
  for try in {1..50}; do
    if agent_responding; then
      persist_agent_env || return 1
      dbg "started agent as a service, try $try, sock=$SOCKET"
      return 0
    fi
    sleep 0.1
  done
  return 1
}

start_agent_safely() {
  dbg "starting ssh-agent"
  local out
  unset SSH_AUTH_SOCK SSH_AGENT_PID
  start_agent_as_service && return 0
  dbg "no service of the login, so this terminal starts the agent"
  unset SSH_AUTH_SOCK
  # The agent must not keep the lock of this loader.
  out="$(run_timeout 5 ssh-agent -s 2>/dev/null 9>&- || true)"
  [ -n "$out" ] || { dbg "ssh-agent failed/timeout"; return 1; }
  # OpenSSH 10.1 and later put the socket into the home folder and write its name without quotes. So this text is read and never run.
  SSH_AUTH_SOCK=$(sed -n 's/^SSH_AUTH_SOCK=\(.*\); export SSH_AUTH_SOCK;$/\1/p' <<<"$out")
  SSH_AGENT_PID=$(sed -n 's/^SSH_AGENT_PID=\([0-9]*\); export SSH_AGENT_PID;$/\1/p' <<<"$out")
  export SSH_AUTH_SOCK SSH_AGENT_PID
  if [ -z "${SSH_AUTH_SOCK:-}" ] || [ ! -S "$SSH_AUTH_SOCK" ]; then
    dbg "agent sock invalid"
    return 1
  fi
  [ -n "${SSH_AGENT_PID:-}" ] || { dbg "agent pid missing"; return 1; }
  agent_responding || { dbg "new agent not responding"; return 1; }
  persist_agent_env || { dbg "failed to persist new agent env"; return 1; }
  dbg "started agent pid=$SSH_AGENT_PID sock=$SSH_AUTH_SOCK"
  return 0
}

restart_agent_safely() {
  dbg "restarting agent"
  unset SSH_AUTH_SOCK SSH_AGENT_PID
  rm -f "$AGENT_ENV" 2>/dev/null || true
  start_agent_safely
}

ensure_agent() {
  use_current_agent_if_valid && return 0
  unset SSH_AUTH_SOCK SSH_AGENT_PID
  load_agent_env_if_valid && return 0
  start_agent_safely && return 0
  return 1
}

fingerprint_loaded() {
  local fp="$1"
  [ -n "$fp" ] || return 1
  ssh-add -l 2>/dev/null | grep -Fq "$fp"
}

decrypt_passphrase() {
  local passkey="$1" passenc="$2"
  run_timeout 5 openssl enc -d -aes-256-cbc -pbkdf2 -pass file:"$passkey" -in "$passenc" 2>/dev/null
}

try_add_key() {
  printf '%s\n' "$2" | SSH_ASKPASS_REQUIRE=never run_timeout 5 setsid -w ssh-add "$1" >/dev/null 2>&1
}

add_key() {
  local key="$1" id="$2"
  local passkey="$AUTO_DIR/.passkey.$id"
  local passenc="$AUTO_DIR/.passphrase.$id.enc"

  [ -f "$key" ] || { dbg "missing key: $key"; return 1; }
  [ -f "$passkey" ] || { dbg "missing passkey: $passkey"; return 1; }
  [ -f "$passenc" ] || { dbg "missing passenc: $passenc"; return 1; }

  local fp pass derived
  if ! pass="$(decrypt_passphrase "$passkey" "$passenc")"; then
    dbg "failed to decrypt stored passphrase for id=$id"
    return 1
  fi
  derived=$(printf '%s\n' "$pass" | SSH_ASKPASS_REQUIRE=never run_timeout 5 setsid -w ssh-keygen -y -f "$key" 2>/dev/null) || return 1
  fp=$(ssh-keygen -E sha256 -lf - <<< "$derived" | awk '{print $2}') || return 1
  [[ $fp == SHA256:* && $fp == "$(ssh-keygen -E sha256 -lf "$key.pub" | awk '{print $2}')" ]] || return 1
  if fingerprint_loaded "$fp"; then
    dbg "already loaded: $id"
    return 0
  fi

  if try_add_key "$key" "$pass"; then
    if [ -n "$fp" ] && ! fingerprint_loaded "$fp"; then
      dbg "ssh-add succeeded but key is still missing: $id"
    else
      unset pass
      dbg "loaded key: $id"
      return 0
    fi
  fi

  dbg "retrying key add after agent restart: $id"
  if restart_agent_safely && try_add_key "$key" "$pass"; then
    if [ -n "$fp" ] && ! fingerprint_loaded "$fp"; then
      unset pass
      dbg "retry succeeded but key is still missing: $id"
      return 1
    fi
    unset pass
    dbg "loaded key after restart: $id"
    return 0
  fi

  unset pass
  dbg "unable to add key after retry: $id"
  return 1
}

main() {
  local failures=0 line key _host id private target
  umask 077
  declare -A seen_ids=()

  [[ -f $KEYS_LIST && ! -L $KEYS_LIST && ! -L $AGENT_ENV && ! -L $AUTO_DIR && ! -L $HOME/.ssh && ! -L $LOCK ]] || exit 1
  # WSL opens a login of its own beside every terminal. Without the lock both would start an agent.
  exec 9>"$LOCK"
  flock -w 10 9 || dbg "another terminal still loads the keys"
  if ! ensure_agent; then
    dbg "unable to ensure a usable ssh-agent"
    exit 1
  fi

  while IFS= read -r line || [ -n "${line:-}" ]; do
    line="$(sanitize_line "${line:-}")"
    [[ "$line" =~ ^[[:space:]]*$ ]] && continue
    [[ "$line" =~ ^[[:space:]]*# ]] && continue

    if [ "$(printf "%s" "$line" | awk -F'|' '{print NF}')" -ne 3 ]; then
      dbg "skipping malformed keys.list line: $line"
      failures=$((failures+1))
      continue
    fi

    IFS='|' read -r key _host id <<<"$line"
    key="$(sanitize_line "${key:-}")"
    id="$(sanitize_line "${id:-}")"
    if [ -z "${key// }" ] || [ -z "${id// }" ]; then
      dbg "skipping incomplete keys.list line: $line"
      failures=$((failures+1))
      continue
    fi
    if printf "%s" "$key" | grep -qE '[[:cntrl:][:space:]]'; then
      dbg "skipping key with whitespace/control chars: $key"
      failures=$((failures+1))
      continue
    fi
    if [[ ! $id =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
      dbg "skipping invalid key id: $id"
      failures=$((failures+1))
      continue
    fi
    if [[ ! $key =~ ^\~/\.ssh/[A-Za-z0-9_][A-Za-z0-9._-]*$ || $key == *.pub ]]; then
      dbg 'Invalid key path in registry'
      return 1
    fi
    private="$HOME/.ssh/${key##*/}"
    for target in "$private" "$private.pub" "$AUTO_DIR/.passkey.$id" "$AUTO_DIR/.passphrase.$id.enc"; do
      if [[ ! -f $target || -L $target || $(stat -c %h "$target") != 1 ]]; then
        dbg "Unsafe SSH file for $id"
        return 1
      fi
    done
    if [ "${seen_ids["${id,,}"]+x}" = "x" ]; then
      dbg "skipping duplicate key id: $id"
      failures=$((failures+1))
      continue
    fi
    seen_ids["${id,,}"]=1

    add_key "$private" "$id" || failures=$((failures+1))
  done <"$KEYS_LIST"

  if [ "$failures" -gt 0 ]; then
    dbg "completed with $failures issue(s)"
    return 1
  fi
  return 0
}
main
EOF
  chmod 700 "$LOADER"
  chown "$USER_NAME:$USER_NAME" "$LOADER"
}

write_ssh_config() {
  touch "$SSH_CONFIG"
  chmod 600 "$SSH_CONFIG"
  chown "$USER_NAME:$USER_NAME" "$SSH_CONFIG"
  perl -0777 -i -pe 's/# --- AUTOADD START ---.*?# --- AUTOADD END ---\n?//s; s/([^\n])\z/$1\n/' "$SSH_CONFIG"
  {
    echo "# --- AUTOADD START ---"
    while IFS='|' read -r key host id; do
      local k="$key"
      k="${k/#\~/$USER_HOME}"
      echo
      echo "Host $id"
      echo "  HostName $host"
      echo "  IdentityFile \"$k\""
      echo "  IdentitiesOnly yes"
      echo "  IdentityAgent \$SSH_AUTH_SOCK"
    done < "$PARSED_KEYS_FILE"
    echo
    echo "# --- AUTOADD END ---"
  } >>"$SSH_CONFIG"
}

write_bashrc_hook() {
  perl -0777 -i -pe 's/\n?# >>> SSH-AUTOADD START >>>.*?# <<< SSH-AUTOADD END <<<\n?//s' "$BASHRC" 2>/dev/null || true
  cat >>"$BASHRC" <<'EOF'

# >>> SSH-AUTOADD START >>>
# Managed by ssh-install.sh
AUTOADD_ENV="$HOME/.ssh/autoadd/agent.env"

# 1) Import any persisted agent env into THIS shell (child processes cannot export back).
if [ -f "$AUTOADD_ENV" ]; then
  # shellcheck disable=SC1090
  . "$AUTOADD_ENV" || true
fi

# 2) Run loader (starts/reuses agent, writes/updates agent.env, adds keys)
if [ -x "$HOME/.ssh/autoadd/load_keys.sh" ]; then
  "$HOME/.ssh/autoadd/load_keys.sh" >/dev/null 2>&1 || true
fi

# 3) Re-import after loader in case it started a new agent
if [ -f "$AUTOADD_ENV" ]; then
  # shellcheck disable=SC1090
  . "$AUTOADD_ENV" || true
fi
# <<< SSH-AUTOADD END <<<
EOF
  chown "$USER_NAME:$USER_NAME" "$BASHRC"
}

write_profile_hook() {
  perl -0777 -i -pe 's/\n?# >>> SSH-AUTOADD-PROFILE START >>>.*?# <<< SSH-AUTOADD-PROFILE END <<<\n?//s' "$PROFILE" 2>/dev/null || true
  cat >>"$PROFILE" <<'EOF'

# >>> SSH-AUTOADD-PROFILE START >>>
# Managed by ssh-install.sh
AUTOADD_ENV="$HOME/.ssh/autoadd/agent.env"

# Import persisted agent env into POSIX login shells such as `wsl sh -lc`.
if [ -f "$AUTOADD_ENV" ]; then
  . "$AUTOADD_ENV" || true
fi

# Refresh or start the agent in a child process, then re-import the persisted env.
if [ -x "$HOME/.ssh/autoadd/load_keys.sh" ]; then
  "$HOME/.ssh/autoadd/load_keys.sh" >/dev/null 2>&1 || true
fi

if [ -f "$AUTOADD_ENV" ]; then
  . "$AUTOADD_ENV" || true
fi
# <<< SSH-AUTOADD-PROFILE END <<<
EOF
  chown "$USER_NAME:$USER_NAME" "$PROFILE"
}

verify_final() {
  local failures=0 loaded fp
  if (( REQUIRE_LOADED )); then
    loaded=$(ssh-add -E sha256 -l 2>/dev/null | awk '{print $2}') ||
      die 'No loaded SSH identities in this login. Open a new login shell and check ssh-add -l.'
  fi
  [ -x "$LOADER" ] || { warn "missing or non-executable loader: $LOADER"; failures=$((failures+1)); }
  if [ ! -f "$BASHRC" ] || ! grep -q '# >>> SSH-AUTOADD START >>>' "$BASHRC"; then
    warn "missing SSH-AUTOADD block in $BASHRC"
    failures=$((failures+1))
  fi
  if [ ! -f "$PROFILE" ] || ! grep -q '# >>> SSH-AUTOADD-PROFILE START >>>' "$PROFILE"; then
    warn "missing SSH-AUTOADD-PROFILE block in $PROFILE"
    failures=$((failures+1))
  fi
  if [ ! -f "$SSH_CONFIG" ] || ! grep -q '# --- AUTOADD START ---' "$SSH_CONFIG"; then
    warn "missing AUTOADD block in $SSH_CONFIG"
    failures=$((failures+1))
  fi

  while IFS='|' read -r key host id; do
    local k="$key"
    k="${k/#\~/$USER_HOME}"
    local passkey="$AUTO_DIR/.passkey.$id"
    local passenc="$AUTO_DIR/.passphrase.$id.enc"
    [ -f "$k" ] || { warn "missing key file: $k"; failures=$((failures+1)); }
    [ -r "$k" ] || { warn "unreadable key file: $k"; failures=$((failures+1)); }
    [ -f "$passkey" ] || { warn "missing $passkey"; failures=$((failures+1)); }
    [ -f "$passenc" ] || { warn "missing $passenc"; failures=$((failures+1)); }
    [ -r "$passkey" ] || { warn "unreadable $passkey"; failures=$((failures+1)); }
    [ -r "$passenc" ] || { warn "unreadable $passenc"; failures=$((failures+1)); }
    if ! ssh_pair_matches "$k" "$k.pub" "$AUTO_DIR"; then
      warn "Cannot verify the key pair for $id. Check the public companion and stored passphrase."
      failures=$((failures+1))
    elif (( REQUIRE_LOADED )); then
      fp=$(ssh-keygen -E sha256 -lf "$k.pub" | awk '{print $2}')
      if ! grep -Fxq -- "$fp" <<< "$loaded"; then
        warn "The registered key $id is missing from this login's SSH agent. Check ssh-add -l and the login loader."
        failures=$((failures+1))
      else
        log "loaded: ${k##*/} for $host"
      fi
    fi
    for secret in "$k" "$passkey" "$passenc"; do
      if [[ -f $secret && ( $(stat -c %U "$secret") != "$USER_NAME" || $(stat -c %a "$secret") != [46]00 ) ]]; then
        warn "Incorrect owner or permissions on $secret"
        failures=$((failures+1))
      fi
    done
    if [ -f "$k" ] && [ -f "$passkey" ] && [ -f "$passenc" ]; then
      if ! stored_passphrase_unlocks_key "$k" "$passkey" "$passenc"; then
        warn "stored passphrase cannot unlock key id=$id ($k)"
        failures=$((failures+1))
      fi
    fi
  done < "$PARSED_KEYS_FILE"

  [ "$failures" -eq 0 ] || die "verify failed with $failures issue(s)"
  log "verify OK"
}

if [ "$MODE" = "verify" ]; then
  verify_final
  exit 0
fi

# Install flow
ensure_bash_profile_sources_bashrc
create_or_reencrypt_artifacts
write_loader
write_ssh_config
write_bashrc_hook
write_profile_hook
verify_final
log "Done. Open a new terminal and check the loaded keys with ssh-add -l."
