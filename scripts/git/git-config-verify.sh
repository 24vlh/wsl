#!/usr/bin/env bash
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

# =========================
# Git Global Config Verifier
# =========================
#
# Modes:
#   (default) human-readable gating verification
#   --json    machine-readable gating verification, one JSON object per line
#   --report  read-only, non-gating state snapshot
#
# Behavior:
# - REQUIRED invariants -> failure if violated
# - OPTIONAL invariants -> warnings only
# - Never mutates config
#

MODE="human"
DEFAULT_NAME=""
DEFAULT_EMAIL=""

die() { echo "[git-verify][ERR] $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage:
  ./git-config-verify.sh [--json|--report] [--name=<name>] [--email=<address>]

Modes:
  no arguments  Human-readable gating verification.
  --json        Machine-readable gating verification, one JSON object per line.
  --report      Read-only, non-gating identity/signing snapshot.
  --help, -h    Show this help.

Add --name and --email to check for one exact identity. Without them, Git must
have some name and email.
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --json)
      [ "$MODE" = "human" ] || die "choose only one output mode"
      MODE="json"
      ;;
    --report)
      [ "$MODE" = "human" ] || die "choose only one output mode"
      MODE="report"
      ;;
    --help|-h)
      usage
      exit 0
      ;;
    --name=*) DEFAULT_NAME="${1#*=}" ;;
    --email=*) DEFAULT_EMAIL="${1#*=}" ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
  shift
done

# shellcheck source=scripts/git/git-lib.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/git-lib.sh"

command -v git >/dev/null 2>&1 || die "git not found"
[ "$(id -u)" -ne 0 ] || die "Run as the target WSL user, not root/sudo"

required_failures=0
optional_failures=0

json_escape() {
  local value="$1" char code out=''
  while [ -n "$value" ]; do
    char="${value:0:1}"
    value="${value:1}"
    case "$char" in
      \\) out+="\\\\" ;;
      '"') out+='\"' ;;
      $'\b') out+='\b' ;;
      $'\f') out+='\f' ;;
      $'\n') out+='\n' ;;
      $'\r') out+='\r' ;;
      $'\t') out+='\t' ;;
      *)
        printf -v code '%d' "'$char"
        if (( code < 32 )); then printf -v char '\\u%04x' "$code"; fi
        out+="$char"
        ;;
    esac
  done
  printf '%s' "$out"
}

emit_ok() {
  local level="$1" key="$2" value="$3"
  if [[ "$MODE" == human && $key == @(user.*|gpg.*|allowed_signers.*) ]]; then
    printf '[git-verify][OK]   (%s) %s\n' "$level" "$key"
    return
  fi
  if [ "$MODE" = "json" ]; then
    printf '{"level":"%s","key":"%s","value":"%s","status":"ok"}\n' \
      "$(json_escape "$level")" "$(json_escape "$key")" "$(json_escape "$value")"
  else
    printf "[git-verify][OK]   (%s) %s = %s\n" "$level" "$key" "$value"
  fi
}

emit_fail() {
  local level="$1" key="$2" actual="$3" expected="$4" mark=FAIL
  if [[ $level == optional ]]; then mark=NOTE; fi
  if [[ "$MODE" == human && $key == @(user.*|gpg.*|allowed_signers.*) ]]; then
    printf '[git-verify][%s] (%s) %s needs a different value\n' "$mark" "$level" "$key"
    return
  fi
  if [ "$MODE" = "json" ]; then
    printf '{"level":"%s","key":"%s","actual":"%s","expected":"%s","status":"fail"}\n' \
      "$(json_escape "$level")" "$(json_escape "$key")" "$(json_escape "$actual")" "$(json_escape "$expected")"
  else
    printf "[git-verify][%s] (%s) %s = '%s' (expected: '%s')\n" \
      "$mark" "$level" "$key" "$actual" "$expected"
  fi
}

check_required() {
  local key="$1" expected="$2"
  local actual
  actual="$(git_get "$key")"

  if [ "$actual" != "$expected" ]; then
    emit_fail "required" "$key" "$actual" "$expected"
    required_failures=$((required_failures + 1))
  else
    emit_ok "required" "$key" "$actual"
  fi
}

check_required_nonempty() {
  local key="$1"
  local expected="$2"
  local actual
  actual="$(git_get "$key")"

  if [ -z "$actual" ]; then
    emit_fail "required" "$key" "$actual" "$expected"
    required_failures=$((required_failures + 1))
  else
    emit_ok "required" "$key" "$actual"
  fi
}

check_optional() {
  local key="$1" expected="$2"
  local actual
  actual="$(git_get "$key")"

  if [ "$actual" != "$expected" ]; then
    emit_fail "optional" "$key" "$actual" "$expected"
    optional_failures=$((optional_failures + 1))
  else
    emit_ok "optional" "$key" "$actual"
  fi
}

report_state() {
  local allowed allowed_status signing_key
  allowed="$(git_get gpg.ssh.allowedSignersFile)"
  signing_key="$(git_get user.signingkey)"
  allowed_status="not-configured"
  if [ -n "$allowed" ]; then
    if [ -f "$allowed" ] && [ ! -L "$allowed" ]; then
      allowed_status="present"
    elif [ -L "$allowed" ]; then
      allowed_status="symlink"
    else
      allowed_status="missing"
    fi
  fi

  cat <<EOF
[git-verify][REPORT] user.name=$(git_get user.name)
[git-verify][REPORT] user.email=$(git_get user.email)
[git-verify][REPORT] pull.rebase=$(git_get pull.rebase)
[git-verify][REPORT] rebase.autoStash=$(git_get rebase.autoStash)
[git-verify][REPORT] commit.gpgsign=$(git_get commit.gpgsign)
[git-verify][REPORT] gpg.format=$(git_get gpg.format)
[git-verify][REPORT] gpg.program=$(git_get gpg.program)
[git-verify][REPORT] user.signingkey=$signing_key
[git-verify][REPORT] signingkey.exists=$(if [ -n "$signing_key" ] && [ -e "$signing_key" ]; then echo yes; else echo no; fi)
[git-verify][REPORT] gpg.ssh.allowedSignersFile=$allowed
[git-verify][REPORT] allowed_signers.status=$allowed_status
EOF
}

check_ssh_backend() {
  local signing_key allowed pubkey key_type key_data
  signing_key="$(git_get user.signingkey)"
  allowed="$(git_get gpg.ssh.allowedSignersFile)"

  emit_ok "required" "gpg.format" "ssh"

  case "$signing_key" in
    *.pub)
      emit_fail "required" "user.signingkey" "$signing_key" "SSH private key path, not .pub"
      required_failures=$((required_failures + 1))
      ;;
    "")
      emit_fail "required" "user.signingkey" "$signing_key" "non-empty SSH private key path"
      required_failures=$((required_failures + 1))
      ;;
    *)
      if [ ! -f "$signing_key" ]; then
        emit_fail "required" "user.signingkey" "$signing_key" "existing SSH private key file"
        required_failures=$((required_failures + 1))
      elif [[ -L $signing_key || ! -O $signing_key || $(stat -c %h "$signing_key") != 1 || $(stat -c %a "$signing_key") != [46]00 ]]; then
        emit_fail "required" "user.signingkey" "$signing_key" "unlinked owner-only SSH private key file"
        required_failures=$((required_failures + 1))
      else
        emit_ok "required" "user.signingkey" "$signing_key"
      fi
      ;;
  esac

  if [ -z "$allowed" ]; then
    emit_fail "required" "gpg.ssh.allowedSignersFile" "$allowed" "configured allowed_signers file"
    required_failures=$((required_failures + 1))
  elif [ ! -f "$allowed" ]; then
    emit_fail "required" "gpg.ssh.allowedSignersFile" "$allowed" "existing allowed_signers file"
    required_failures=$((required_failures + 1))
  elif [ -L "$allowed" ]; then
    emit_fail "required" "gpg.ssh.allowedSignersFile" "$allowed" "non-symlink allowed_signers file"
    required_failures=$((required_failures + 1))
  else
    emit_ok "required" "gpg.ssh.allowedSignersFile" "$allowed"
    if [ ! -f "$signing_key.pub" ] || [ -L "$signing_key.pub" ]; then
      emit_fail "required" "user.signingkey.pub" "$signing_key.pub" "existing non-symlink public key companion"
      required_failures=$((required_failures + 1))
    elif ! signing_pair_matches "$signing_key"; then
      emit_fail "required" "user.signingkey.pub" "$signing_key.pub" "matching SSH public key"
      required_failures=$((required_failures + 1))
    else
      pubkey="$(awk 'NF >= 2 {print $1" "$2; exit}' "$signing_key.pub")"
      key_type="${pubkey%% *}"
      key_data="${pubkey#* }"
      if [ -z "$pubkey" ] || ! awk -v principal="$DEFAULT_EMAIL" -v key_type="$key_type" -v key_data="$key_data" \
        '$1 == principal && $2 == key_type && $3 == key_data { found = 1 } END { exit(found ? 0 : 1) }' "$allowed"; then
        emit_fail "required" "allowed_signers.entry" "missing" "$DEFAULT_EMAIL and selected public key"
        required_failures=$((required_failures + 1))
      else
        emit_ok "required" "allowed_signers.entry" "$DEFAULT_EMAIL selected public key"
      fi
    fi
  fi
}

check_gpg_backend() {
  local program signing_key
  program="$(git_get gpg.program)"
  signing_key="$(git_get user.signingkey)"

  if [ -z "$program" ]; then
    emit_fail "required" "gpg.program" "$program" "configured GPG program"
    required_failures=$((required_failures + 1))
  elif ! command -v "$program" >/dev/null 2>&1; then
    emit_fail "required" "gpg.program" "$program" "program available on PATH"
    required_failures=$((required_failures + 1))
  else
    emit_ok "required" "gpg.program" "$program"
  fi

  if [ -z "$signing_key" ]; then
    emit_fail "required" "user.signingkey" "$signing_key" "non-empty GPG key ID"
    required_failures=$((required_failures + 1))
  else
    emit_ok "required" "user.signingkey" "$signing_key"
  fi
}

check_signing_required() {
  local format program
  check_required commit.gpgsign "true"
  format="$(git_get gpg.format)"
  program="$(git_get gpg.program)"

  if [ "$format" = "ssh" ]; then
    check_ssh_backend
  elif [ -n "$program" ]; then
    check_gpg_backend
  else
    emit_fail "required" "signing.backend" "unset" "gpg.format=ssh or gpg.program=<program>"
    required_failures=$((required_failures + 1))
    check_required_nonempty user.signingkey "configured signing key"
  fi
}

if [ "$MODE" = "report" ]; then
  report_state
  exit 0
fi

if [[ -n $DEFAULT_NAME ]]; then check_required user.name "$DEFAULT_NAME"; else check_required_nonempty user.name 'your name'; fi
if [[ -n $DEFAULT_EMAIL ]]; then check_required user.email "$DEFAULT_EMAIL"; else check_required_nonempty user.email 'your email'; fi
DEFAULT_EMAIL="$(git_get user.email)"
check_required pull.rebase "true"
check_required rebase.autoStash "true"

check_optional init.defaultBranch "main"
check_optional push.default "simple"
check_optional diff.algorithm "histogram"
check_optional merge.conflictstyle "zdiff3"
check_optional core.autocrlf "input"

check_signing_required

if [ "$MODE" = "human" ]; then
  echo
  echo "[git-verify] Required failures : $required_failures"
  echo "[git-verify] Optional notes    : $optional_failures"
fi

if [ "$required_failures" -gt 0 ]; then
  exit 1
fi

exit 0
