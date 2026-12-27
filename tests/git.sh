#!/usr/bin/env bash
set -euo pipefail

# Copies scripts/git alone into an empty folder and runs that copy with a
# throwaway home folder and throwaway keys.
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
(( EUID != 0 )) || { echo '[git] Run this test as a normal user.' >&2; exit 1; }
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
mkdir -p "$work/git owner"
cp -r -- "$root/scripts/git" "$work/only git"

env -i HOME="$work/git owner" PATH=/usr/bin:/bin bash -s -- "$work/only git" <<'GITTEST'
set -euo pipefail
export GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_GLOBAL="$HOME/.gitconfig"
trap 'echo "[git] Failed at line $LINENO: $BASH_COMMAND" >&2' ERR
folder=$1
defaults() { bash "$folder/git-config-defaults.sh" "$@"; }
signing() { bash "$folder/git-signing-setup.sh" "$@"; }
verify() { bash "$folder/git-config-verify.sh" "$@"; }
refuses() { if "$@" > "$HOME/refused" 2>&1; then echo "[git] Accepted: $*" >&2; exit 1; fi; }
same() { cmp "$1" "$GIT_CONFIG_GLOBAL"; }

# Without an identity, nothing is written and the message says what to add.
refuses defaults --advanced-defaults
grep -Fq -- '--name="Your Name" --email=you@example.com' "$HOME/refused"
[[ ! -e $GIT_CONFIG_GLOBAL ]]
refuses defaults --advanced-defaults --name='Example User' --email='not an address'
refuses signing --ssh-default
[[ ! -e $GIT_CONFIG_GLOBAL ]]
defaults --advanced-defaults --name='Example User' --email=test@example.invalid --dry-run >/dev/null
[[ ! -e $GIT_CONFIG_GLOBAL ]]

# The common defaults alone give a new repository the branch main.
defaults --defaults --name='Example User' --email=test@example.invalid >/dev/null
git init -q "$HOME/first"
[[ $(git -C "$HOME/first" symbolic-ref --short HEAD) == main ]]
[[ -z $(git config --global push.default) ]]
defaults --advanced-defaults >/dev/null
refuses signing --ssh-default
grep -Fq 'SSH signing key not found' "$HOME/refused"
mkdir -p "$HOME/.ssh"
key="$HOME/.ssh/id_ed25519_test"
ssh-keygen -q -t ed25519 -N '' -f "$key"
signing --ssh-key="$key" >/dev/null
verify > "$HOME/summary"
if grep -Eq 'Example User|test@example.invalid|id_ed25519_test|/\.ssh/' "$HOME/summary"; then exit 1; fi
printf 'sample\n' > "$HOME/sample"
ssh-keygen -q -Y sign -n git -f "$key" "$HOME/sample" 2>/dev/null
ssh-keygen -Y verify -n git -f "$HOME/.config/git/allowed_signers" -I "$(git config --global user.email)" -s "$HOME/sample.sig" < "$HOME/sample" >/dev/null
git init -q "$HOME/repository"
git -C "$HOME/repository" commit -q --allow-empty -m 'Signed test'
git -C "$HOME/repository" verify-commit HEAD 2>/dev/null
verify --json --name='Example User' --email=test@example.invalid > "$HOME/report"
python3 -I -B -c 'import json,sys; assert all(json.loads(line)["status"]=="ok" for line in sys.stdin)' < "$HOME/report"
refuses verify --email=other@example.invalid

# A second run keeps the identity and the signing key, and changes nothing.
cp "$GIT_CONFIG_GLOBAL" "$HOME/before"
defaults --advanced-defaults >/dev/null
signing --ssh-default >/dev/null
same "$HOME/before"
printf '\n\ninvalid\n' | refuses defaults
same "$HOME/before"

# A key and a .pub file that do not belong together, and foreign signers.
ssh-keygen -q -t ed25519 -N '' -f "$HOME/unrelated"
mv "$key" "$HOME/real"
mv "$HOME/unrelated" "$key"
refuses signing --ssh-default
refuses verify
same "$HOME/before"
mv "$HOME/real" "$key"
printf 'different\n' > "$HOME/.config/git/allowed_signers"
refuses verify
refuses signing --ssh-default
grep -Fq 'Add this line' "$HOME/refused"
same "$HOME/before"

# An older encrypted PEM key needs its passphrase, from a terminal.
rm -- "$HOME/.config/git/allowed_signers"
pem="$HOME/.ssh/id_ec"
ssh-keygen -q -t ecdsa -b 384 -m PEM -C fixture -N 'synthetic pem' -f "$pem"
command_line=$(printf 'bash %q --ssh-key=%q' "$folder/git-signing-setup.sh" "$pem")
# ssh-keygen discards what was typed before its prompt appears.
answer() {
  : > "$HOME/terminal"
  { until grep -Fq 'Enter passphrase' "$HOME/terminal"; do sleep 0.05; done; printf '%s\n' "$1"; } |
    timeout 20 script -qefc "$command_line" -E never /dev/null > "$HOME/terminal"
}
if answer 'synthetic wrong'; then exit 1; fi
same "$HOME/before"
answer 'synthetic pem'
[[ $(git config --global user.signingkey) == "$pem" ]]
cp "$HOME/before" "$GIT_CONFIG_GLOBAL"

# Values with quotes and line breaks stay readable in the report.
name=$'Name "Quoted" \\ embedded\nnext'
git config --global user.name "$name"
if verify --json --name='Example User' > "$HOME/drift"; then exit 1; fi
python3 -I -B -c 'import json,sys; assert json.loads(sys.stdin.readline())["actual"]==sys.argv[1]' "$name" < "$HOME/drift"
cp "$GIT_CONFIG_GLOBAL" "$HOME/previous"
refuses defaults --advanced-defaults
same "$HOME/previous"
# A chosen name replaces the old one, and the old one is shown.
defaults --advanced-defaults --name='New Name' > "$HOME/replaced"
grep -Fq 'Replacing user.name' "$HOME/replaced"
[[ $(git config --global user.name) == 'New Name' ]]
GITTEST
echo '[fixtures][OK] scripts/git alone: identity, SSH signing, repeat application, signer conflicts and JSON escaping'
