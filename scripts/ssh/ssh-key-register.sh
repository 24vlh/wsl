#!/usr/bin/env bash
set +x
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

# Save an SSH private key in a folder that outlives the Linux system, usually on Windows:
#   <folder>/.ssh/<key>
#   <folder>/.ssh/autoadd/keys.list

ASSETS_DIR=""
KEY_PATH=""
HOST_NAME=""
ID_TAG=""
DEST_NAME=""
REPLACE=false
DRY_RUN=false
REPAIR_PUBLIC=false
PASSPHRASE_RETRY_LIMIT=5
DERIVED_PUBLIC_KEY=""
REGISTRY_TEMP=""
REGISTRY_FINAL_TEMP=""
REGISTER_ROLLBACK_DIR=""
REGISTER_COMMITTED=false
REGISTER_MUTATION_STARTED=false

cleanup_temporary_files() {
  local target backup
  if [ "$REGISTER_COMMITTED" != true ] && [ "$REGISTER_MUTATION_STARTED" = true ] && [ -n "$REGISTER_ROLLBACK_DIR" ]; then
    rm -f -- "$DEST_KEY.new" "$DEST_PUB.new"
    for target in "$DEST_KEY" "$DEST_PUB" "$KEYS_LIST"; do
      backup="$REGISTER_ROLLBACK_DIR/$(basename "$target")"
      if [ -e "$backup" ]; then
        mv -f -- "$backup" "$target"
      else
        rm -f -- "$target"
      fi
    done
  fi
  [ -z "$DERIVED_PUBLIC_KEY" ] || rm -f -- "$DERIVED_PUBLIC_KEY"
  [ -z "$REGISTRY_TEMP" ] || rm -f -- "$REGISTRY_TEMP"
  [ -z "$REGISTRY_FINAL_TEMP" ] || rm -f -- "$REGISTRY_FINAL_TEMP"
  [ -z "$REGISTER_ROLLBACK_DIR" ] || rm -rf -- "$REGISTER_ROLLBACK_DIR"
}
trap cleanup_temporary_files EXIT

usage() {
  cat <<EOF
Usage:
  ssh-key-register.sh --assets=<folder> --key=<private-key> --host=<domain-or-ip> --id=<local-alias> [--name=<asset-key-name>] [--replace] [--dry-run]
  ssh-key-register.sh --assets=<folder> --repair-public [--dry-run]

Examples:
  ssh-key-register.sh --assets=/mnt/d/keys --key="\$HOME/.ssh/id_ed25519_github_work" --host=github.com --id=github-work
  ssh-key-register.sh --assets=/mnt/d/keys --key="\$HOME/.ssh/id_ed25519_client" --host=example.com --id=client-prod
  ssh-key-register.sh --assets=/mnt/d/keys --key="\$HOME/.ssh/id_ed25519_client" --host=example.com --id=client-prod --dry-run
  ssh-key-register.sh --assets=/mnt/d/keys --repair-public

Fields:
  --assets is the folder that keeps your keys. It holds a .ssh folder with the keys and autoadd/keys.list.
  --host is the real SSH HostName, for example github.com, gitlab.com, example.com, or an IP address.
  --id is the local SSH Host alias written into ~/.ssh/config. Use it in commands such as git@github-work:ORG/REPO.git.
  --dry-run validates the registration and prints intended changes without writing files.
  --repair-public recreates only missing .pub companions for every key already registered in keys.list. It never creates,
  replaces, exports, or deletes a private key. Run it in an interactive terminal: for an encrypted key, the helper
  explicitly prompts on /dev/tty and validates the passphrase before deriving the public companion.
EOF
}

log() { echo "[ssh-key-register] $*"; }
die() { echo "[ssh-key-register][ERR] $*" >&2; exit 1; }

expand_user_path() {
  local path="$1"
  case "$path" in
    \~) printf "%s\n" "$HOME" ;;
    \~/*) printf "%s/%s\n" "$HOME" "${path#\~/}" ;;
    *) printf "%s\n" "$path" ;;
  esac
}

reject_whitespace_or_control() {
  local label="$1"
  local value="$2"
  if [[ "$value" =~ [[:cntrl:][:space:]] ]]; then
    die "$label must not contain whitespace or control characters: $value"
  fi
}

validate_id() {
  local value="$1"
  [ -n "$value" ] || die "--id is required"
  if [[ ! $value =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]]; then
    die "--id must match [A-Za-z0-9._-]+: $value"
  fi
}

validate_key_name() {
  local value="$1"
  [ -n "$value" ] || die "key asset name cannot be empty"
  ssh_key_name_ok "$value" || die "Invalid or reserved private key filename: $value"
}

derive_public_file() (
  # Windows-mounted private keys often present permissive Linux mode bits.
  # OpenSSH correctly rejects those files, so derive through an isolated
  # Linux-native 0600 copy and erase it immediately afterwards.
  local private_key="$1"
  local output_file="$2"
  local secure_private pass=""

  command -v ssh-keygen >/dev/null 2>&1 || die "ssh-keygen is required to derive a public companion"
  secure_private="$(mktemp /tmp/wsl-key-register.private.XXXXXX)"
  trap 'rm -f -- "$secure_private"' EXIT
  if ! install -m 0600 "$private_key" "$secure_private"; then
    die "Could not create a protected temporary copy of private key: $private_key"
  fi
  # Do not make an empty-passphrase key interactive. For an encrypted key,
  # explicitly obtain the passphrase from the caller's terminal instead of
  # allowing ssh-keygen to fall back to SSH_ASKPASS.
  if ssh_derive "$secure_private" '' >"$output_file" 2>/dev/null; then
    [[ -s "$output_file" ]] || die "Derived public key companion is empty: $private_key"
    return 0
  fi
  pass="$(ssh_prompt "$secure_private" "$(basename "$private_key")" "$PASSPHRASE_RETRY_LIMIT")"
  if ! ssh_derive "$secure_private" "$pass" >"$output_file"; then
    rm -f -- "$output_file"
    unset pass
    die "Could not derive public key companion from $private_key"
  fi
  unset pass
  [[ -s "$output_file" ]] || die "Derived public key companion is empty: $private_key"
)

check_source_pair() {
  local result
  if ssh_pair_matches "$1" "$2"; then return 0; else result=$?; fi
  case $result in
    1) die "Mismatched public companion: $2" ;;
    2) ;;
    *) die "Cannot read the SSH key pair for $2" ;;
  esac
  if $DRY_RUN; then
    log "DRY RUN: unlock required to compare the PEM key with $2"
    return
  fi
  DERIVED_PUBLIC_KEY=$(mktemp)
  derive_public_file "$1" "$DERIVED_PUBLIC_KEY"
  ssh_same_public "$(cat "$DERIVED_PUBLIC_KEY")" "$2" || die "Mismatched public companion: $2"
  rm -f -- "$DERIVED_PUBLIC_KEY"
  DERIVED_PUBLIC_KEY=""
}

repair_registered_public_companions() {
  local line clean key host id field_count relative private_key public_key public_tmp count=0
  local -A ids=()

  [[ -d "$ASSETS_SSH_DIR" && ! -L "$ASSETS_SSH_DIR" ]] || die "Assets .ssh directory is missing or unsafe: $ASSETS_SSH_DIR"
  [[ -d "$AUTOADD_DIR" && ! -L "$AUTOADD_DIR" ]] || die "Unsafe registry directory: $AUTOADD_DIR"
  [[ -f "$KEYS_LIST" && ! -L "$KEYS_LIST" ]] || die "keys.list is missing or unsafe: $KEYS_LIST"

  while IFS= read -r line || [ -n "${line:-}" ]; do
    clean="${line%$'\r'}"
    [[ "$clean" =~ ^[[:space:]]*$ || "$clean" =~ ^[[:space:]]*# ]] && continue
    field_count="$(printf '%s' "$clean" | awk -F'|' '{print NF}')"
    [ "$field_count" -eq 3 ] || die "keys.list malformed (expected 3 fields): $clean"
    IFS='|' read -r key host id <<<"$clean"
    reject_whitespace_or_control "keys.list key_path" "$key"
    reject_whitespace_or_control "keys.list host" "$host"
    validate_id "$id"
    [[ -z ${ids[${id,,}]:-} ]] || die "Duplicate registration: $id"
    ids[${id,,}]=1
    # shellcheck disable=SC2088 # keys.list deliberately stores a literal ~.
    case "$key" in
      '~/.ssh/'*) relative="${key#\~/.ssh/}" ;;
      *) die "keys.list key_path must use ~/.ssh/<key-name> for durable repair: $key" ;;
    esac
    validate_key_name "$relative"
    private_key="$ASSETS_SSH_DIR/$relative"
    public_key="$private_key.pub"
    [[ -f "$private_key" && ! -L "$private_key" ]] || die "Registered private key is missing or unsafe: $private_key"
    [ ! -L "$public_key" ] || die "Registered public key companion must not be a symlink: $public_key"
    if [ -e "$public_key" ]; then
      [ -f "$public_key" ] || die "Registered public key companion is not a regular file: $public_key"
      check_source_pair "$private_key" "$public_key"
      log "public companion already present: $public_key"
      count=$((count + 1))
      continue
    fi
    if $DRY_RUN; then
      log "DRY RUN: would derive missing public companion: $public_key"
      count=$((count + 1))
      continue
    fi
    [[ ! -e "$public_key.new" && ! -L "$public_key.new" ]] || die "Interrupted public-key repair artifact exists: $public_key.new"
    public_tmp="$(mktemp /tmp/wsl-key-register.public.XXXXXX)"
    DERIVED_PUBLIC_KEY="$public_tmp"
    derive_public_file "$private_key" "$public_tmp"
    install -m 0644 "$public_tmp" "$public_key.new"
    mv -nT -- "$public_key.new" "$public_key"
    if [[ -e "$public_key.new" ]]; then
      rm -f -- "$public_key.new"
      die "A public key appeared during repair. Review $public_key."
    fi
    rm -f -- "$public_tmp"
    DERIVED_PUBLIC_KEY=""
    log "repaired missing public companion: $public_key"
    count=$((count + 1))
  done < "$KEYS_LIST"

  [ "$count" -gt 0 ] || die "keys.list has no valid entries: $KEYS_LIST"
}

while [ $# -gt 0 ]; do
  case "$1" in
    --assets=*) ASSETS_DIR="${1#*=}" ;;
    --key=*) KEY_PATH="${1#*=}" ;;
    --host=*) HOST_NAME="${1#*=}" ;;
    --id=*) ID_TAG="${1#*=}" ;;
    --name=*) DEST_NAME="${1#*=}" ;;
    --replace) REPLACE=true ;;
    --dry-run) DRY_RUN=true ;;
    --repair-public) REPAIR_PUBLIC=true ;;
    --help|-h) usage; exit 0 ;;
    *) die "Unknown argument: $1" ;;
  esac
  shift
done

[ "$(id -u)" -ne 0 ] || die "Run as the target WSL user, not root/sudo"
# shellcheck source=scripts/ssh/ssh-lib.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/ssh-lib.sh"
[ -n "$ASSETS_DIR" ] || die "--assets is required"
[[ ! "$ASSETS_DIR" =~ [[:cntrl:]] ]] || die "Invalid assets path."

ASSETS_DIR="$(expand_user_path "$ASSETS_DIR")"
ASSETS_DIR=${ASSETS_DIR%/}
[[ $(realpath -e -- "$ASSETS_DIR") == "$ASSETS_DIR" ]] || die "Use a real assets directory without linked parents."

[ -d "$ASSETS_DIR" ] || die "Assets directory not found: $ASSETS_DIR"
[ ! -L "$ASSETS_DIR" ] || die "Assets directory must not be a symlink: $ASSETS_DIR"

ASSETS_SSH_DIR="$ASSETS_DIR/.ssh"
AUTOADD_DIR="$ASSETS_SSH_DIR/autoadd"
KEYS_LIST="$AUTOADD_DIR/keys.list"

if $REPAIR_PUBLIC; then
  [ -z "$KEY_PATH$HOST_NAME$ID_TAG$DEST_NAME" ] || die "--repair-public cannot be combined with --key, --host, --id, or --name"
  $REPLACE && die "--repair-public cannot be combined with --replace"
  repair_registered_public_companions
  exit 0
fi

[ -n "$KEY_PATH" ] || die "--key is required"
[ -n "$HOST_NAME" ] || die "--host is required"
validate_id "$ID_TAG"
[[ ! "$KEY_PATH" =~ [[:cntrl:]] ]] || die "Invalid key path."
reject_whitespace_or_control "--host" "$HOST_NAME"
[[ "$HOST_NAME" != *"|"* ]] || die "Invalid host name."
KEY_PATH="$(expand_user_path "$KEY_PATH")"

[ -f "$KEY_PATH" ] || die "Private key not found: $KEY_PATH"
[ ! -L "$KEY_PATH" ] || die "Private key must not be a symlink: $KEY_PATH"
case "${KEY_PATH,,}" in
  *.pub) die "--key must point to the private key, not the public key: $KEY_PATH" ;;
esac

if [ -z "$DEST_NAME" ]; then
  DEST_NAME="$(basename "$KEY_PATH")"
fi
validate_key_name "$DEST_NAME"

DEST_KEY="$ASSETS_SSH_DIR/$DEST_NAME"
DEST_PUB="$DEST_KEY.pub"
SOURCE_PUB="$KEY_PATH.pub"
# keys.list uses a literal ~ because ssh-install.sh expands it for the target user.
# shellcheck disable=SC2088
REGISTRY_KEY="~/.ssh/$DEST_NAME"

[ ! -L "$ASSETS_SSH_DIR" ] || die "Assets .ssh directory must not be a symlink: $ASSETS_SSH_DIR"
[ ! -e "$ASSETS_SSH_DIR" ] || [ -d "$ASSETS_SSH_DIR" ] || die "Assets .ssh path exists but is not a directory: $ASSETS_SSH_DIR"
[ ! -L "$AUTOADD_DIR" ] || die "Assets autoadd directory must not be a symlink: $AUTOADD_DIR"
[ ! -e "$AUTOADD_DIR" ] || [ -d "$AUTOADD_DIR" ] || die "Assets autoadd path exists but is not a directory: $AUTOADD_DIR"

if [ -e "$DEST_KEY" ] && [ ! -f "$DEST_KEY" ]; then
  die "Destination key exists but is not a regular file: $DEST_KEY"
fi
[ ! -L "$DEST_KEY" ] || die "Destination key must not be a symlink: $DEST_KEY"
[ ! -L "$DEST_PUB" ] || die "Destination public key must not be a symlink: $DEST_PUB"
if [ -e "$DEST_PUB" ] && [ ! -f "$DEST_PUB" ]; then
  die "Destination public key exists but is not a regular file: $DEST_PUB"
fi

if [ -f "$DEST_KEY" ] && ! cmp -s "$KEY_PATH" "$DEST_KEY"; then
  $REPLACE || die "Destination key already exists with different content: $DEST_KEY (use --replace intentionally)"
fi

if [ -e "$KEYS_LIST" ] && [ ! -f "$KEYS_LIST" ]; then
  die "keys.list exists but is not a regular file: $KEYS_LIST"
fi
[ ! -L "$KEYS_LIST" ] || die "keys.list must not be a symlink: $KEYS_LIST"

if [[ -e "$DEST_KEY.new" || -L "$DEST_KEY.new" || -e "$DEST_PUB.new" || -L "$DEST_PUB.new" ]]; then
  die "Interrupted key replacement artifact exists beside the destination; remove it after inspection: $DEST_KEY.new or $DEST_PUB.new"
fi

tmp=""
if ! $DRY_RUN; then
  # Parse into a private temporary file before creating or changing any
  # durable .ssh/autoadd state. The final replacement is created on the
  # assets filesystem only after the registry has passed validation.
  tmp="$(mktemp /tmp/wsl-keys-register.XXXXXX)"
  REGISTRY_TEMP="$tmp"
fi
found_id=false
declare -A seen_ids=()
if [ -f "$KEYS_LIST" ]; then
  while IFS= read -r line || [ -n "${line:-}" ]; do
    clean="${line%$'\r'}"
    if [[ "$clean" =~ ^[[:space:]]*$ ]] || [[ "$clean" =~ ^[[:space:]]*# ]]; then
      if ! $DRY_RUN; then
        printf "%s\n" "$line" >>"$tmp"
      fi
      continue
    fi

    field_count="$(printf "%s" "$clean" | awk -F'|' '{print NF}')"
    [ "$field_count" -eq 3 ] || die "Existing keys.list line is malformed: $clean"
    IFS='|' read -r existing_key existing_host existing_id <<<"$clean"
    if [ -z "$existing_key" ] || [ -z "$existing_host" ] || [ -z "$existing_id" ]; then
      die "Existing keys.list line is incomplete: $clean"
    fi
    if [[ ! "$existing_key" =~ ^\~/\.ssh/[^/]+$ ]] || ! ssh_key_name_ok "${existing_key##*/}"; then
      die "Unsafe registered key path."
    fi
    reject_whitespace_or_control "existing keys.list host" "$existing_host"
    if ! printf "%s" "$existing_id" | grep -qE '^[A-Za-z0-9_][A-Za-z0-9._-]*$'; then
      die "Existing keys.list id must match [A-Za-z0-9._-]+: $existing_id"
    fi
    if [ "${seen_ids["${existing_id,,}"]+x}" = "x" ]; then
      die "Existing keys.list contains duplicate id: $existing_id"
    fi
    seen_ids["${existing_id,,}"]=1

    if [[ ${existing_id,,} == "${ID_TAG,,}" ]]; then
      found_id=true
      if ! $REPLACE; then
        [ -z "$tmp" ] || rm -f "$tmp"
        die "keys.list already contains id '$ID_TAG' (use --replace intentionally)"
      fi
      continue
    fi

    if ! $DRY_RUN; then
      printf "%s\n" "$clean" >>"$tmp"
    fi
  done <"$KEYS_LIST"
else
  log "keys.list does not exist yet: $KEYS_LIST"
  if ! $DRY_RUN; then
    printf "# key_path|host_or_hostname|id_tag\n" >>"$tmp"
  fi
fi

[[ ! -L "$SOURCE_PUB" && ( ! -e "$SOURCE_PUB" || -f "$SOURCE_PUB" ) ]] || die "Unsafe public key companion: $SOURCE_PUB"
private_digest=$(sha256sum < "$KEY_PATH")
if [ -f "$SOURCE_PUB" ]; then
  public_digest=$(sha256sum < "$SOURCE_PUB")
  check_source_pair "$KEY_PATH" "$SOURCE_PUB"
elif $DRY_RUN; then
  log "DRY RUN: registration will derive the missing public companion. An encrypted private key requires its passphrase."
else
  DERIVED_PUBLIC_KEY="$(mktemp)"
  SOURCE_PUB="$DERIVED_PUBLIC_KEY"
  derive_public_file "$KEY_PATH" "$SOURCE_PUB"
  public_digest=$(sha256sum < "$SOURCE_PUB")
fi

if $DRY_RUN; then
  cat <<EOF
[ssh-key-register] DRY RUN: no files were changed.
[ssh-key-register] key asset : $DEST_KEY
[ssh-key-register] public key: $DEST_PUB
[ssh-key-register] registry  : $KEYS_LIST
[ssh-key-register] entry     : $REGISTRY_KEY|$HOST_NAME|$ID_TAG
[ssh-key-register] action    : $(if $found_id; then echo "replace existing id"; else echo "add new id"; fi)

Apply for real:
EOF
  # The preview must still work when a Windows path contains a literal dollar sign.
  command_args=("$(realpath -- "${BASH_SOURCE[0]}")" "--assets=$ASSETS_DIR" "--key=$KEY_PATH"
                "--host=$HOST_NAME" "--id=$ID_TAG" "--name=$DEST_NAME")
  if $REPLACE; then command_args+=(--replace); fi
  printf '  bash'
  printf ' %q' "${command_args[@]}"
  printf '\n'
  exit 0
fi

# Registry validation succeeded; only now may durable .ssh/autoadd state be
# created or changed.
mkdir -p "$AUTOADD_DIR"
chmod 700 "$ASSETS_SSH_DIR" "$AUTOADD_DIR" 2>/dev/null || true

REGISTER_ROLLBACK_DIR="$(mktemp -d "$AUTOADD_DIR/.register.rollback.XXXXXX")"
for target in "$DEST_KEY" "$DEST_PUB" "$KEYS_LIST"; do
  if [ -e "$target" ]; then cp -p -- "$target" "$REGISTER_ROLLBACK_DIR/$(basename "$target")"; fi
done

REGISTER_MUTATION_STARTED=true
install -m 600 "$KEY_PATH" "$DEST_KEY.new"
install -m 644 "$SOURCE_PUB" "$DEST_PUB.new"
# Bind the staged bytes to the validated pair without a second PEM prompt.
[[ ! -L $DEST_KEY.new && ! -L $DEST_PUB.new && -f $DEST_KEY.new && -f $DEST_PUB.new &&
   $(sha256sum < "$DEST_KEY.new") == "$private_digest" && $(sha256sum < "$DEST_PUB.new") == "$public_digest" ]] ||
  die 'The staged SSH key pair changed.'
mv -fT -- "$DEST_KEY.new" "$DEST_KEY"
mv -fT -- "$DEST_PUB.new" "$DEST_PUB"

printf "%s|%s|%s\n" "$REGISTRY_KEY" "$HOST_NAME" "$ID_TAG" >>"$tmp"
registry_tmp="$(mktemp "$AUTOADD_DIR/.keys.list.XXXXXX")"
REGISTRY_FINAL_TEMP="$registry_tmp"
install -m 600 "$tmp" "$registry_tmp"
mv -f -- "$registry_tmp" "$KEYS_LIST"
rm -f -- "$tmp"
chmod 600 "$KEYS_LIST" 2>/dev/null || true
REGISTER_COMMITTED=true

if $found_id; then
  log "replaced keys.list entry: $ID_TAG"
else
  log "added keys.list entry: $ID_TAG"
fi

cat <<EOF
[ssh-key-register] key asset : $DEST_KEY
[ssh-key-register] registry  : $KEYS_LIST
[ssh-key-register] entry     : $REGISTRY_KEY|$HOST_NAME|$ID_TAG

To use the updated list in this system, run wsl-prep-ssh.sh --src=$ASSETS_DIR and
then ssh-install.sh, both from this folder. Open a new terminal and check the
loaded keys with ssh-add -l.

Check the alias locally, then use your remote login in place of remote-user:
  ssh -G $ID_TAG
  ssh remote-user@$ID_TAG

For GitHub/GitLab remotes:
  git remote set-url origin git@$ID_TAG:OWNER/REPO.git
EOF
