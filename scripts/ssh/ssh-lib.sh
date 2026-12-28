#!/usr/bin/env bash
# Used by the other scripts in this folder.

ssh_error() { echo "[ssh][ERR] $*" >&2; }

ssh_key_name_ok() {
  local name=$1
  [[ $name =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || return 1
  case "${name,,}" in
    *.pub|config|known_hosts|authorized_keys|autoadd|keys.list) return 1 ;;
  esac
}

# Without a controlling terminal OpenSSH reads only the supplied line. Keep
# passphrases out of program arguments, the environment and temporary files.
ssh_derive() {
  printf '%s\n' "$2" | SSH_ASKPASS_REQUIRE=never setsid -w ssh-keygen -y -f "$1" 2>/dev/null
}

# ssh_prompt <key file> <name> <tries> [1 when a key without a passphrase is fine] [which one, such as "1 of 2"]
# The passphrase goes to standard output, so everything for the person goes straight to the terminal.
ssh_prompt() {
  local key=$1 id=$2 limit=$3 allow_empty=${4:-0} which=${5:-} pass left
  # A key without a passphrase needs no question.
  if [[ $allow_empty == 1 ]] && ssh_derive "$key" '' >/dev/null; then return 0; fi
  if ! { : <> /dev/tty; } 2>/dev/null; then
    echo "Unlock $id in an interactive terminal. A passphrase cannot be read here." >&2
    return 1
  fi
  printf '\nKey%s: %s\n' "${which:+ $which}" "$id" >/dev/tty
  for ((left=limit-1; left>=0; left--)); do
    if ! IFS= read -rsp 'Passphrase (nothing appears while you type): ' pass </dev/tty 2>/dev/tty; then
      printf '\n' >/dev/tty
      echo "Stopped reading the passphrase for $id." >&2
      return 1
    fi
    printf '\n' >/dev/tty
    if [[ -z $pass ]]; then
      printf 'Nothing was typed. ' >/dev/tty
      [[ $allow_empty == 1 ]] || printf 'A key without a passphrase needs --allow-empty. ' >/dev/tty
    elif ssh_derive "$key" "$pass" >/dev/null; then
      printf 'Accepted.\n' >/dev/tty
      printf '%s' "$pass"
      return 0
    else
      printf 'This does not open %s. ' "$id" >/dev/tty
    fi
    if (( left )); then printf 'Type it again. Tries left: %s\n' "$left" >/dev/tty; else printf '\n' >/dev/tty; fi
  done
  echo "$id stays locked after $limit tries. If the passphrase is right, the file may be damaged or in another format." >&2
  return 1
}

ssh_same_public() {
  local expected actual
  expected=$(awk 'NF >= 2 { print $1, $2 }' <<< "$1")
  actual=$(awk 'NF && $1 !~ /^#/ { print $1, $2 }' "$2") || return 1
  [[ -n $expected && $expected != *$'\n'* && $expected == "$actual" ]]
}

ssh_registration_id() {
  local registry=$1/keys.list
  [[ -d $1 && ! -L $1 && -f $registry && ! -L $registry ]] || return 1
  awk -F'|' -v key="~/.ssh/$2" '$1 == key { sub(/\r$/, "", $3); print $3; exit }' "$registry"
}

ssh_saved_public() (
  set +x
  local auto=$1 id=$2 key=$3 file pass
  [[ ! -L $auto && $id =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] || return 1
  for file in "$auto/.passkey.$id" "$auto/.passphrase.$id.enc"; do
    [[ -f $file && ! -L $file && $(stat -c %h "$file") == 1 && $(stat -c %a "$file") == [46]00 ]] || return 1
  done
  pass=$(openssl enc -d -aes-256-cbc -pbkdf2 -pass file:"$auto/.passkey.$id" -in "$auto/.passphrase.$id.enc" 2>/dev/null) || return 1
  ssh_derive "$key" "$pass"
)

# A private filename can make ssh-keygen read the adjacent .pub instead.
# Compare independently. Return 2 when PEM needs an unlock, 3 for unreadable
# material and 1 only when the two readable public identities differ.
ssh_pair_matches() {
  local key=$1 public=$2 auto=${3:-} a b id derived
  [[ -f $key && ! -L $key && -f $public && ! -L $public ]] || return 3
  grep -qE '^-----BEGIN ([A-Z0-9]+ )?PRIVATE KEY-----$' "$key" || return 3
  b=$(ssh-keygen -E sha256 -lf "$public" 2>/dev/null | awk '{print $2}') || return 3
  [[ $b == SHA256:* && $b != *$'\n'* ]] || return 3
  if a=$(ssh-keygen -E sha256 -lf /dev/fd/3 3< "$key" 2>/dev/null | awk '{print $2}') && [[ $a == SHA256:* ]]; then
    [[ $a == "$b" ]]
    return
  fi
  grep -qE '^-----BEGIN ((EC|RSA|DSA|ENCRYPTED) )?PRIVATE KEY-----$' "$key" || return 3
  if ! derived=$(ssh_derive "$key" ''); then
    [[ -n $auto ]] || return 2
    id=$(ssh_registration_id "$auto" "${key##*/}") || return 2
    derived=$(ssh_saved_public "$auto" "$id" "$key") || return 2
  fi
  ssh_same_public "$derived" "$public"
}

# List the key files that keys.list names. Refuse a list or folder with mistakes.
ssh_inventory() {
  local dir=$1 registry=$1/autoadd/keys.list line name id link
  local -A seen_ids=() seen_keys=()
  [[ -d "$dir" && ! -L "$dir" && ! -L "$dir/autoadd" ]] ||
    { ssh_error "This must be a real folder: $dir"; return 1; }
  link=$(find "$dir" -type l -print -quit) || return 1
  [[ -z "$link" ]] || { ssh_error "Links are not allowed: $link"; return 1; }
  [[ -f "$registry" ]] || { ssh_error "Missing file: $registry"; return 1; }
  while IFS= read -r line || [[ -n "$line" ]]; do
    line=${line%$'\r'}
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    [[ "$line" =~ ^\~/\.ssh/([A-Za-z0-9_][A-Za-z0-9._-]*)\|[^\|[:space:][:cntrl:]]+\|([A-Za-z0-9_][A-Za-z0-9._-]*)$ ]] ||
      { ssh_error "Each line in $registry needs three fields, for example ~/.ssh/id_ed25519|github.com|github"; return 1; }
    name=${BASH_REMATCH[1]}
    id=${BASH_REMATCH[2],,}
    [[ -z ${seen_ids[$id]:-} ]] || { ssh_error "Duplicate SSH key identifier: $id"; return 1; }
    seen_ids[$id]=1
    ssh_key_name_ok "$name" || { ssh_error "Invalid private key filename: $name"; return 1; }
    [[ -f $dir/$name && -s $dir/$name ]] ||
      { ssh_error "Missing or empty file: $dir/$name"; return 1; }
    if [[ -z ${seen_keys[$name]:-} ]]; then
      printf '%s\n' "$name"
      seen_keys[$name]=1
      if [[ -e "$dir/$name.pub" ]]; then
        [[ -s "$dir/$name.pub" && -f "$dir/$name.pub" ]] ||
          { ssh_error "Invalid SSH companion: $dir/$name.pub"; return 1; }
        printf '%s.pub\n' "$name"
      fi
    fi
  done < "$registry"
  (( ${#seen_keys[@]} )) || { ssh_error "No keys are listed in $registry"; return 1; }
  printf 'autoadd/keys.list\n'
}
