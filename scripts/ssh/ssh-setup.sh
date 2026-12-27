#!/usr/bin/env bash
# Sets up one SSH key in a few questions, with the other scripts in this folder.
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=scripts/ssh/ssh-lib.sh
source "$here/ssh-lib.sh"

usage() {
  cat <<'EOF2'
Usage: bash ssh-setup.sh --assets=FOLDER [--key=NAME] [--host=SERVER] [--id=NAME]
       bash ssh-setup.sh --key-only [--key=NAME] [--folder=FOLDER]

Creates an SSH key or uses the one you have, saves a copy for the next installation and loads it whenever you open
Linux. What you leave out is asked. After a reinstall it suggests the key you saved. Run it again for another key or server.

  --assets  Folder that keeps a copy of your keys, usually the tools folder on Windows
  --key     Name of the key in ~/.ssh. Default id_ed25519. It is created if it does not exist and never replaced
  --host    The server, such as github.com
  --id      Short name that you type in place of the server, such as github

  --key-only  Only create a new key. No copy is saved, nothing is registered and nothing is loaded
  --folder    Another folder than ~/.ssh for this key. Works only with --key-only
EOF2
}
die() { ssh_error "$*"; exit 1; }
say() { printf '\n\033[1m%s\033[0m\n' "$*"; }
# ask <variable> <question> <default>
ask() {
  local answer
  [[ -z ${!1} ]] || return 0
  read -rp "$2 [$3]: " answer || die 'Stopped. Nothing more was changed.'
  printf -v "$1" '%s' "${answer:-$3}"
}

# new_key <file>
new_key() {
  [[ ! -e $1.pub ]] || die "There is a public key without its private key: $1.pub. Move it away or choose another name."
  (umask 077; mkdir -p -- "$(dirname -- "$1")")
  ssh-keygen -q -t ed25519 -C '' -f "$1"
}

assets='' key='' host='' id='' folder='' only=false
for argument; do
  case $argument in
    --assets=*) assets=${argument#*=} ;;
    --key=*) key=${argument#*=} ;;
    --host=*) host=${argument#*=} ;;
    --id=*) id=${argument#*=} ;;
    --key-only) only=true ;;
    --folder=*) folder=${argument#*=} ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "Unknown option: $argument" ;;
  esac
done
(( EUID != 0 )) || die 'Run this with your own login, without sudo.'
if $only; then
  [[ -z $assets$host$id ]] || die '--key-only creates a key and nothing else. Leave out --assets, --host and --id.'
  ask key 'Name of the new key' id_ed25519
  ssh_key_name_ok "$key" || die 'Use only letters, digits, dots, hyphens and underscores, without .pub.'
  folder=${folder:-$HOME/.ssh} folder=${folder/#\~/$HOME} file=${folder%/}/$key
  [[ ! -e $file && ! -L $file ]] || die "This key exists already and stays as it is: $file"
  echo 'Creating a new key. The passphrase protects it if somebody copies the file.'
  new_key "$file"
  printf 'The key is in %s. Its public key is:\n' "$file"
  cat -- "$file.pub"
  exit 0
fi
[[ -z $folder ]] || die '--folder works only with --key-only. A key that is saved and loaded lies in ~/.ssh.'
# shellcheck disable=SC2016 # An example to copy, not a value.
[[ -n $assets ]] || die 'Add --assets with the folder that keeps your keys, for example --assets="$PWD" in the tools folder.'
[[ -d $assets ]] || die "This folder does not exist: $assets"
[[ $(realpath -- "$assets") != "$(realpath -- "$HOME")" ]] || die 'Choose another folder than your home folder. The copy has to outlive this Linux.'

# entry <key name, or nothing for the first one>: name, server and short name of a key that was saved before
saved=$assets/.ssh list=$assets/.ssh/autoadd/keys.list
entry() {
  [[ -f $list ]] || return 0
  awk -F'|' -v key="$1" '/^~\/\.ssh\// { sub(/^~\/\.ssh\//, "", $1); sub(/\r$/, "", $3)
    if (key == "" || key == $1) { print $1, $2, $3; exit } }' "$list"
}

say '1. The key'
read -r first _ <<< "$(entry '')"
ask key 'Name of the key in ~/.ssh' "${first:-id_ed25519}"
ssh_key_name_ok "$key" || die 'Use only letters, digits, dots, hyphens and underscores, without .pub.'
file=$HOME/.ssh/$key
read -r known old_host old_id <<< "$(entry "$key")"
if [[ ! -e $file && -n $known ]]; then
  echo "Using the copy in $saved."
  bash "$here/wsl-prep-ssh.sh" --src="$assets" > /dev/null
fi
if [[ -e $file ]]; then
  echo "Using the key you have: $file"
else
  echo 'Creating a new key. You type its passphrase here and once more below, then never again.'
  echo 'It protects the copy of the key on Windows. Linux remembers it, so whoever has this Linux or a backup of it can use the key.'
  new_key "$file"
fi

say '2. The server'
ask host 'Server' "${old_host:-github.com}"
short=${host%%.*}
[[ $host =~ [a-zA-Z] ]] || short=server
[[ $host != "${old_host:-}" ]] || short=$old_id
ask id 'Short name for it' "$short"
# shellcheck disable=SC2088 # The list holds the tilde itself.
if ! { grep -Fxq -- "~/.ssh/$key|$host|$id" <(tr -d '\r' < "$list") && cmp -s -- "$file" "$saved/$key"; } 2>/dev/null; then
  bash "$here/ssh-key-register.sh" --assets="$assets" --key="$file" --host="$host" --id="$id" > /dev/null ||
    die 'Nothing was changed. Run this again with another key name or short name.'
fi
echo "The key is saved in $saved and belongs to $host."

say '3. Load the key whenever you open Linux'
bash "$here/wsl-prep-ssh.sh" --src="$assets" > /dev/null
bash "$here/ssh-install.sh" --install --allow-empty > /dev/null
echo 'It is loaded in every new Linux window.'

say 'Done. The server needs your public key'
if [[ -f $file.pub ]]; then cat -- "$file.pub"; else ssh-keygen -y -f "$file"; fi
echo
case $host in
  github.com) echo 'Copy the line above and add it on https://github.com/settings/ssh/new' ;;
  gitlab.com) echo 'Copy the line above and add it on https://gitlab.com/-/user_settings/ssh_keys' ;;
  *) echo "Copy the line above and add it to ~/.ssh/authorized_keys on $host." ;;
esac
echo "Then open a new Linux window and test it: ssh -T git@$id"
echo "Keep the folder $assets private. It holds a copy of your key."
