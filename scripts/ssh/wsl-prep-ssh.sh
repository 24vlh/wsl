#!/usr/bin/env bash
set +x
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"

usage() {
  cat <<'EOF'
Usage:
  wsl-prep-ssh.sh --src=<folder> [--user=<name>]

Copies your saved SSH keys into ~/.ssh. Run it as your own Linux user. As root,
add --user=<name>.

Example, with the keys in D:\keys\.ssh:
  ./wsl-prep-ssh.sh --src=/mnt/d/keys

The folder must contain:
  - .ssh/autoadd/keys.list
  - the listed private keys in .ssh, with their .pub files if you have them
EOF
}

SRC_DIR=""
USERNAME="${SUDO_USER:-$(id -un)}"
for arg in "$@"; do
  case "$arg" in
    --src=*) SRC_DIR="${arg#*=}" ;;
    --user=*) USERNAME="${arg#*=}" ;;
    --help|-h) usage; exit 0 ;;
    *) usage >&2; exit 1 ;;
  esac
done
[ -n "$SRC_DIR" ] || { usage >&2; exit 1; }
SRC_DIR="${SRC_DIR%/}"
[[ -d "$SRC_DIR" && $(realpath -e -- "$SRC_DIR") == "$SRC_DIR" ]] || { echo "Use the full path of a real folder without links: $SRC_DIR" >&2; exit 1; }
id "$USERNAME" >/dev/null 2>&1 || { echo "There is no Linux user named $USERNAME." >&2; exit 1; }
[[ $USERNAME != root ]] || { echo 'Choose your own Linux user with --user=<name>, not root.' >&2; exit 1; }
[[ $(id -u) == 0 || $USERNAME == "$(id -un)" ]] || { echo "Run this as $USERNAME, or as root with sudo." >&2; exit 1; }
USER_HOME="$(getent passwd "$USERNAME" | awk -F: '{print $6}')"
[[ -n $USER_HOME && -d $USER_HOME ]] || { echo "Home folder not found for $USERNAME: $USER_HOME" >&2; exit 1; }
# shellcheck source=scripts/ssh/ssh-lib.sh
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)/ssh-lib.sh"
prepare_ssh() (
  set -euo pipefail
  umask 077
  local source=$1 owner=$2 home=$3 ssh=$3/.ssh name target mode inventory stage line
  local key id pass derived item result
  [[ $(realpath -e -- "$home") == "$home" && "$home" != / ]] || { echo "Invalid home: $home" >&2; exit 1; }
  inventory=$(ssh_inventory "$source")
  for target in "$ssh" "$ssh/autoadd"; do
    [[ ! -L "$target" && ( ! -e "$target" || -d "$target" ) ]] ||
      { echo "Unsafe SSH directory: $target" >&2; exit 1; }
  done
  exec 9<"$home"
  flock -n 9 || { echo "Another operation is updating the owner home" >&2; exit 1; }
  # Check every conflict before publishing the first file. A new registry
  # may add keys but must not silently discard existing registrations.
  while IFS= read -r name; do
    target="$ssh/$name"
    [[ ! -L "$target" && ( ! -e "$target" || ( -f "$target" && $(stat -c %h "$target") == 1 ) ) ]] ||
      { echo "Unsafe SSH destination: $target" >&2; exit 1; }
    [[ -f "$target" ]] || continue
    if [[ "$name" == autoadd/keys.list ]]; then
      while IFS= read -r line || [[ -n "$line" ]]; do
        line=${line%$'\r'}
        [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
        grep -Fxq -- "$line" <(sed 's/\r$//' "$source/$name") ||
          { echo "The source omits an existing SSH registration. Review $target" >&2; exit 1; }
      done < "$target"
    else
      cmp -s -- "$source/$name" "$target" ||
        { echo "Existing SSH key differs. Review $target before continuing." >&2; exit 1; }
    fi
  done <<< "$inventory"
  install -d -m 0700 -o "$owner" -g "$owner" "$ssh" "$ssh/autoadd"
  stage=$(mktemp -d "$ssh/.prep.XXXXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  mkdir "$stage/autoadd"
  while IFS= read -r name; do
    mode=0600
    if [[ "$name" == *.pub ]]; then mode=0644; fi
    install -m "$mode" -o "$owner" -g "$owner" -- "$source/$name" "$stage/$name"
  done <<< "$inventory"
  cmp -s -- "$source/autoadd/keys.list" "$stage/autoadd/keys.list" || { echo 'Registry changed while staging' >&2; exit 1; }
  while IFS= read -r name; do
    if [[ $name == *.pub ]]; then
      key=$stage/${name%.pub}
      if ssh_pair_matches "$key" "$stage/$name" "$ssh/autoadd"; then continue; else result=$?; fi
      case $result in
        1) echo "Mismatched public companion $name" >&2; exit 1 ;;
        2) ;; # Traditional PEM needs a verified unlock before publication.
        *) echo "Cannot read the SSH key pair for $name. Check both file formats." >&2; exit 1 ;;
      esac
      id=$(ssh_registration_id "$stage/autoadd" "${name%.pub}")
      [[ $id =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || exit 1
      for item in ".passkey.$id" ".passphrase.$id.enc"; do
        [[ ! -e $ssh/autoadd/$item && ! -L $ssh/autoadd/$item ]] ||
          { echo "Cannot unlock the PEM key for $id using the stored credentials. Check the registration and use ssh-install.sh --force-reencrypt for a changed passphrase." >&2; exit 1; }
      done
      # Stage the same encrypted credentials used by the installer so a new
      # PEM key is checked before copying and prompts only once.
      pass=$(ssh_prompt "$key" "${key##*/}" 5)
      derived=$(ssh_derive "$key" "$pass")
      ssh_same_public "$derived" "$stage/$name" ||
        { echo "Mismatched public companion $name" >&2; exit 1; }
      openssl rand -hex 32 > "$stage/autoadd/.passkey.$id"
      printf '%s' "$pass" | openssl enc -aes-256-cbc -pbkdf2 -salt \
        -pass file:"$stage/autoadd/.passkey.$id" -out "$stage/autoadd/.passphrase.$id.enc"
      unset pass
    fi
  done <<< "$inventory"
  for item in "$stage"/autoadd/.passkey.* "$stage"/autoadd/.passphrase.*.enc; do
    [[ -f $item ]] || continue
    chmod 600 "$item"
    chown "$owner:$owner" "$item"
    mv -nT -- "$item" "$ssh/autoadd/${item##*/}"
    [[ ! -e $item ]] || { echo 'SSH credentials changed during preparation.' >&2; exit 1; }
  done
  while IFS= read -r name; do
    target="$ssh/$name"
    if [[ "$name" == autoadd/keys.list ]]; then
      mv -fT -- "$stage/$name" "$target"
    else
      mv -nT -- "$stage/$name" "$target"
      cmp -s -- "$source/$name" "$target" || { echo "SSH key changed during preparation: $target" >&2; exit 1; }
      mode=0600
      if [[ "$name" == *.pub ]]; then mode=0644; fi
      chmod "$mode" "$target"
      chown "$owner:$owner" "$target"
    fi
  done <<< "$inventory"
)

prepare_ssh "$SRC_DIR/.ssh" "$USERNAME" "$USER_HOME"
echo "[prep-ssh] SSH keys copied to $USER_HOME/.ssh. Now run ssh-install.sh from this folder."
