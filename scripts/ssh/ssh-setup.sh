#!/usr/bin/env bash
# Sets up one SSH key in a few questions, with the other scripts in this folder.
set -euo pipefail
export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${PATH:-}"
here=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
# shellcheck source=scripts/ssh/ssh-lib.sh
source "$here/ssh-lib.sh"

usage() {
  cat <<'EOF2'
Usage: bash ssh-setup.sh --assets=FOLDER [--from=FOLDER] [--key=NAME] [--host=SERVER] [--id=NAME]
       bash ssh-setup.sh --key-only [--key=NAME] [--folder=FOLDER]

Creates an SSH key or uses the one you have, saves a copy for the next installation and loads it whenever you open
Linux. What you leave out is asked. After a reinstall it suggests the key you saved. Run it again for another key or server.

  --assets  Folder that keeps a copy of your keys, usually the tools folder on Windows
  --from    Folder with a key that you have already, such as 'D:\My keys'. The key is copied and the original stays.
            It shows the private keys that it finds there. A private key is a file such as id_ed25519, and
            id_ed25519.pub is its public half. If the folder has autoadd/keys.list, the server comes from there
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

assets='' from='' key='' host='' id='' folder='' only=false
for argument; do
  case $argument in
    --assets=*) assets=${argument#*=} ;;
    --from=*) from=${argument#*=}; [[ -n $from ]] || die '--from needs the folder with your key.' ;;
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
  [[ -z $assets$from$host$id ]] || die '--key-only creates a key and nothing else. Leave out --assets, --from, --host and --id.'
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

# entry <keys.list> <key name, or nothing for the first one>: name, server and short name of a key that was saved before
saved=$assets/.ssh list=$assets/.ssh/autoadd/keys.list
entry() {
  [[ -f $1 ]] || return 0
  awk -F'|' -v key="$2" '/^~\/\.ssh\// { sub(/^~\/\.ssh\//, "", $1); sub(/\r$/, "", $3)
    if (key == "" || key == $1) { print $1, $2, $3; exit } }' "$1"
}
# taken <short name>: another key uses it already
taken() {
  [[ -f $list ]] || return 1
  awk -F'|' -v key="~/.ssh/$key" -v id="${1,,}" '{ sub(/\r$/, "", $3) } $1 != key && tolower($3) == id { found=1 } END { exit !found }' "$list"
}
# private_keys <folder>: the names of the private keys in it. They are known by their first line.
private_keys() {
  find "$1" -maxdepth 1 -type f -size -64k -exec grep -lE -- '^-----BEGIN ([A-Z0-9]+ )*PRIVATE KEY-----' {} + | sed 's|.*/||' | LC_ALL=C sort || true
}

say '1. The key'
found='' suggested=''
if [[ -n $from ]]; then
  given=$from
  # A folder as Windows writes it
  if [[ $from == [A-Za-z]:* || $from == \\\\* ]]; then from=$(wslpath -u "$from" 2>/dev/null) || die "Linux does not find this folder: $given"; fi
  from=${from/#\~/$HOME} from=${from%/}
  [[ -d $from ]] || die "This folder does not exist: $given"
  found=$(private_keys "$from")
  if [[ -z $found && -d $from/.ssh ]]; then from=$from/.ssh; found=$(private_keys "$from"); fi
  [[ -n $found ]] || die "There is no private key in $given. It is a file such as id_ed25519 that begins with BEGIN and PRIVATE KEY. A file that ends with .pub is only its public half. A PuTTY key (.ppk) has to be exported as an OpenSSH key in PuTTYgen first."
  echo "Private keys in $given:"
  printf '  %s\n' "${found//$'\n'/$'\n'  }"
  while read -r name; do
    if [[ -z $suggested || ( -e $HOME/.ssh/$suggested && ! -e $HOME/.ssh/$name ) ]]; then suggested=$name; fi
  done <<< "$found"
  ask key 'Which one' "$suggested"
else
  read -r suggested _ <<< "$(entry "$list" '')"
  ask key 'Name of the key in ~/.ssh' "${suggested:-id_ed25519}"
fi
ssh_key_name_ok "$key" || die 'Use only letters, digits, dots, hyphens and underscores, without .pub.'
file=$HOME/.ssh/$key
read -r known old_host old_id <<< "$(entry "$list" "$key")"
if [[ -n $from ]]; then
  grep -Fxq -- "$key" <<< "$found" || die "There is no private key named $key in $given."
  [[ ! -e $file ]] || cmp -s -- "$from/$key" "$file" || die "Another key named $key is in ~/.ssh already and stays as it is. Give the one in $given another name first."
  [[ -n $known ]] || read -r known old_host old_id <<< "$(entry "$from/autoadd/keys.list" "$key")"
elif [[ ! -e $file && -n $known ]]; then
  echo "Using the copy in $saved."
  bash "$here/wsl-prep-ssh.sh" --src="$assets" > /dev/null
fi
origin=$file
if [[ -n $from ]]; then
  origin=$from/$key
  echo "Copying $key from $given. The original stays there."
elif [[ -e $file ]]; then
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
# Two keys for the same server need two short names.
base=$short number=2
while taken "$short"; do short=$base-$((number++)); done
ask id 'Short name for it' "$short"
# shellcheck disable=SC2088 # The list holds the tilde itself.
if ! { grep -Fxq -- "~/.ssh/$key|$host|$id" <(tr -d '\r' < "$list") && cmp -s -- "$origin" "$saved/$key"; } 2>/dev/null; then
  bash "$here/ssh-key-register.sh" --assets="$assets" --key="$origin" --host="$host" --id="$id" > /dev/null ||
    die 'Nothing was changed. Run this again with another key name or short name.'
fi
echo "The key is saved in $saved and belongs to $host."

say '3. Load the key whenever you open Linux'
bash "$here/wsl-prep-ssh.sh" --src="$assets" > /dev/null
bash "$here/ssh-install.sh" --install --allow-empty > /dev/null
echo 'It is loaded in every new Linux window.'

if [[ -n $from ]]; then say 'Done. This is the public key, if the server does not have it yet'; else say 'Done. The server needs your public key'; fi
if [[ -f $file.pub ]]; then cat -- "$file.pub"; else ssh-keygen -y -f "$file"; fi
echo
case $host in
  github.com) echo 'Copy the line above and add it on https://github.com/settings/ssh/new' ;;
  gitlab.com) echo 'Copy the line above and add it on https://gitlab.com/-/user_settings/ssh_keys' ;;
  *) echo "Copy the line above and add it to ~/.ssh/authorized_keys on $host." ;;
esac
echo "Then open a new Linux window and test it: ssh -T git@$id"
echo "Keep the folder $assets private. It holds a copy of your key."
rest=''
while read -r name; do [[ -z $name || -e $HOME/.ssh/$name ]] || rest+=" $name"; done <<< "$found"
[[ -z $rest ]] || printf '\nStill in %s:%s\nRun the same command again for each key that you want here.\n' "$given" "$rest"
