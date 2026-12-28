#!/usr/bin/env bash
set -euo pipefail

# Copies scripts/ssh alone into an empty folder and runs that copy with
# throwaway keys, home folders and agents. Never reads real keys.
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
(( EUID != 0 )) || { echo '[ssh] Run this test as a normal user.' >&2; exit 1; }
work=$(mktemp -d)
# An agent of this test ends with it, also when the test fails. Its name is only in this folder.
trap 'pkill -f -- "-a $work/" || true; rm -rf -- "$work"' EXIT
trap 'echo "[ssh] Failed at line $LINENO: $BASH_COMMAND" >&2' ERR
fail() { echo "[ssh] $*" >&2; exit 1; }
ok() { echo "[fixtures][OK] scripts/ssh alone: $*"; }
unset SSH_AUTH_SOCK SSH_AGENT_PID SUDO_USER DISPLAY WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS
# No service of this computer is ever started: the folder for services is an empty one of this test.
export XDG_RUNTIME_DIR="$work/run"; mkdir -m 700 "$XDG_RUNTIME_DIR"
me=$(id -un)
folder="$work/only ssh"
cp -r -- "$root/scripts/ssh" "$folder"
# Only the account lookup changes, so that the copies use a throwaway home.
# shellcheck disable=SC2016
sed -i 's/^USER_HOME=.*/USER_HOME="$HOME"/' "$folder/ssh-install.sh" "$folder/wsl-prep-ssh.sh"

refuses() { if "$@" > "$work/refused" 2>&1; then fail "Accepted: $*"; fi; }
new_home() { HOME="$work/homes/$1"; export HOME; mkdir -p "$HOME"; }
# Answer each prompt after it appears. The transcript must never show a passphrase.
terminal() {
  local command_line=$1 result=0; shift
  printf '%s\n' "$@" | timeout 60 script -qefc "$command_line" -E never /dev/null > "$work/terminal" || result=$?
  if grep -Eq 'synthetic (pem|native|wrong|other)' "$work/terminal"; then fail 'Terminal printed a test passphrase'; fi
  return "$result"
}

# The guided setup. Enter alone takes every suggestion, and the new key has no passphrase here.
new_home setup
saved="$work/Windows tools"
mkdir "$saved"
setup=(setsid -w bash "$folder/ssh-setup.sh" "--assets=$saved")
key="$HOME/.ssh/id_ed25519"
printf '\n\n\n\n\n' | "${setup[@]}" > "$work/setup" 2>&1 || { cat "$work/setup" >&2; fail 'The guided setup failed'; }
cmp "$key" "$saved/.ssh/id_ed25519"
# shellcheck disable=SC2088
grep -Fqx '~/.ssh/id_ed25519|github.com|github' "$HOME/.ssh/autoadd/keys.list"
grep -Fqx "$(cat "$key.pub")" "$work/setup" || fail 'The public key is not shown'
grep -Fq 'https://github.com/settings/ssh/new' "$work/setup"
[[ $(stat -c %a "$HOME/.ssh") == 700 ]] || fail 'Others can read the SSH folder'
# Again with the same answers: the key stays, nothing is registered twice.
sha256sum "$key" "$key.pub" > "$work/first"
printf '\n\n\n' | "${setup[@]}" > "$work/setup" 2>&1 || { cat "$work/setup" >&2; fail 'The second guided setup failed'; }
sha256sum -c --status "$work/first" || fail 'An existing key was replaced'
[[ $(grep -c '^~' "$saved/.ssh/autoadd/keys.list") == 1 ]] || fail 'The key is registered twice'
# After a reinstall the home folder is empty. Enter alone brings the saved key back and creates no new one.
new_home reinstalled
printf '\n\n\n' | "${setup[@]}" > "$work/setup" 2>&1 || { cat "$work/setup" >&2; fail 'The setup after a reinstall failed'; }
cmp "$HOME/.ssh/id_ed25519" "$key" || fail 'The saved key did not come back'
# Starting again keeps the present setup when a key could not be set up again.
refuses bash "$folder/ssh-install.sh" --reinstall --yes
grep -Fq 'Nothing was changed' "$work/refused" || { cat "$work/refused" >&2; fail 'A key without a passphrase is not named'; }
bash "$folder/ssh-install.sh" --verify > "$work/verify" || { cat "$work/verify" >&2; fail 'The refused new start removed the setup'; }
bash "$folder/ssh-install.sh" --reinstall --yes --allow-empty > "$work/again" 2>&1 || { cat "$work/again" >&2; fail 'A key without a passphrase could not start again'; }
bash "$folder/ssh-install.sh" --verify > "$work/verify"
key="$HOME/.ssh/id_ed25519"
# A second key with a passphrase for another server, all of it given as options.
ssh-keygen -q -t ed25519 -C '' -N 'synthetic native' -f "$HOME/.ssh/id_work"
terminal "$(printf 'bash %q --assets=%q --key=id_work --host=192.0.2.7 --id=work' "$folder/ssh-setup.sh" "$saved")" 'synthetic native' 'synthetic native' 'synthetic native' || { cat "$work/terminal" >&2; fail 'A second key was not set up'; }
[[ $(grep -c '^~' "$HOME/.ssh/autoadd/keys.list") == 2 ]] || fail 'The second key is not registered'
grep -Fq 'authorized_keys on 192.0.2.7' "$work/terminal"
bash "$folder/ssh-install.sh" --verify > "$work/verify"
refuses "${setup[@]}" --key=../x < /dev/null
refuses "${setup[@]}" --key=id_new < /dev/null
refuses bash "$folder/ssh-setup.sh" --assets="$HOME" --key=id_work
refuses bash "$folder/ssh-setup.sh"
cp "$key.pub" "$HOME/.ssh/id_lonely.pub"
refuses "${setup[@]}" --key=id_lonely < /dev/null
grep -Fq 'without its private key' "$work/refused"
ok 'the guided setup creates, registers, loads and shows a key, and never replaces one'
# Keys that you have already come in from any folder, also when Windows names it. The originals stay as they are.
new_home 'keys from before'
saved="$work/new tools" old="$work/old keys"
mkdir -p "$saved" "$old/.ssh/autoadd"
# shellcheck disable=SC2317,SC2329 # The setup calls it.
wslpath() { [[ $1 == -u && $2 == 'D:\old keys' ]] && echo "$old"; }
export -f wslpath; export old
ssh-keygen -q -t ed25519 -C '' -N 'synthetic native' -f "$old/.ssh/id_first"
ssh-keygen -q -t ed25519 -C '' -N 'synthetic other' -f "$old/.ssh/id_second"
printf 'only text\n' > "$old/.ssh/notes"
# shellcheck disable=SC2088
printf '%s\r\n' '~/.ssh/id_first|github.com|mine' > "$old/.ssh/autoadd/keys.list"
chmod 644 "$old/.ssh/id_first"
find "$old" -type f -exec sha256sum {} + > "$work/first"
from=(setsid -w bash "$folder/ssh-setup.sh" "--assets=$saved" '--from=D:\old keys')
bring=$(printf 'bash %q --assets=%q --from=%q' "$folder/ssh-setup.sh" "$saved" 'D:\old keys')
# The key and its server come from the folder. The passphrase is typed once, with a wrong one before it.
terminal "$bring --key=id_first --host=github.com --id=mine" 'synthetic wrong' 'synthetic native' || { cat "$work/terminal" >&2; fail 'A key from another folder did not come in'; }
grep -Fq 'Key 1 of 1: id_first' "$work/terminal" || { cat "$work/terminal" >&2; fail 'The question does not name the key'; }
grep -Fq 'This does not open id_first. Type it again. Tries left: 4' "$work/terminal" || fail 'A wrong passphrase is not named'
[[ $(grep -c 'Accepted' "$work/terminal") == 1 ]] || fail 'A right passphrase is not confirmed'
grep -Fq "Still in D:\\old keys: id_second" "$work/terminal" || { cat "$work/terminal" >&2; fail 'The other key is not named'; }
cmp "$old/.ssh/id_first" "$HOME/.ssh/id_first"
cmp "$old/.ssh/id_first" "$saved/.ssh/id_first"
[[ $(stat -c %a "$HOME/.ssh/id_first") == 600 && ! -e $HOME/.ssh/notes ]] || fail 'Copied too much, or others can read the key'
# Enter alone suggests the key that is not here yet, and another short name for the same server.
rm -rf "$HOME/.ssh/autoadd/.passphrase.mine.enc"
terminal "$bring" '' '' '' 'synthetic native' 'synthetic other' || { cat "$work/terminal" >&2; fail 'The second key did not come in'; }
# shellcheck disable=SC2088
grep -Fqx '~/.ssh/id_second|github.com|github' "$saved/.ssh/autoadd/keys.list" || { cat "$saved/.ssh/autoadd/keys.list" >&2; fail 'The suggestions for the second key'; }
[[ $(grep -o 'Key [12] of 2: id_[a-z]*' "$work/terminal" | tr '\n' ' ') == 'Key 1 of 2: id_first Key 2 of 2: id_second ' ]] || { cat "$work/terminal" >&2; fail 'Two keys are not counted'; }
if grep -q 'Still in' "$work/terminal"; then fail 'It names a key that is here already'; fi
# A third key for the same server, without a passphrase. Its suggested short name is free.
mkdir "$old/more"; ssh-keygen -q -t ed25519 -C '' -N '' -f "$old/more/id_third"
printf '\n\n\n' | setsid -w bash "$folder/ssh-setup.sh" "--assets=$saved" "--from=$old/more" > "$work/setup" 2>&1 || { cat "$work/setup" >&2; fail 'The third key did not come in'; }
# shellcheck disable=SC2088
grep -Fqx '~/.ssh/id_third|github.com|github-2' "$saved/.ssh/autoadd/keys.list" || fail 'Two keys for one server get the same short name'
bash "$folder/ssh-install.sh" --verify > "$work/verify" || { cat "$work/verify" >&2; fail 'The keys from before do not work'; }
sha256sum -c --status "$work/first" || fail 'An original was changed'
# What cannot come in says why, and nothing changes.
find "$HOME/.ssh" "$saved" -type f -exec sha256sum {} + > "$work/first"
mkdir "$old/empty"; cp "$old/more/id_third.pub" "$old/empty"
refuses "${setup[@]}" --from="$old/empty" < /dev/null
grep -Fq 'only its public half' "$work/refused"
refuses "${setup[@]}" --from="$old/nowhere" < /dev/null
refuses "${setup[@]}" --from='E:\nowhere' < /dev/null
grep -Fq 'does not find this folder: E:\nowhere' "$work/refused"
refuses "${from[@]}" --key=id_nothing < /dev/null
refuses "${from[@]}" --key-only < /dev/null
ssh-keygen -q -t ed25519 -C '' -N '' -f "$old/empty/id_third"  <<< y > /dev/null
refuses setsid -w bash "$folder/ssh-setup.sh" "--assets=$saved" "--from=$old/empty" --key=id_third < /dev/null
grep -Fq 'Another key named id_third is in ~/.ssh already' "$work/refused"
sha256sum -c --status "$work/first" || fail 'A refused key changed something'
unset -f wslpath
ok 'keys that you have already come in from another folder, each passphrase is typed once, and the originals stay'
# Only a key, with a name and folder of your own. Nothing is copied, registered or loaded.
new_home 'only a key'
only=(setsid -w bash "$folder/ssh-setup.sh" --key-only)
printf '\n\n' | "${only[@]}" --key=id_ed25519_work --folder="$HOME/my keys/work" > "$work/only" 2>&1 || { cat "$work/only" >&2; fail 'A key in another folder was not made'; }
made="$HOME/my keys/work/id_ed25519_work"
[[ $(ssh-keygen -y -P '' -f "$made") == "$(cut -d' ' -f1,2 "$made.pub")" && $(stat -c %a "$made") == 600 ]] || fail 'The pair does not fit or others can read it'
grep -Fqx "$(cat "$made.pub")" "$work/only" || fail 'The public key of the new key is not shown'
[[ $(find "$HOME" -type f | wc -l) == 2 ]] || fail 'It made more than the key'
printf '\n\n\n' | "${only[@]}" > "$work/only" 2>&1 || { cat "$work/only" >&2; fail 'A key with the suggested name was not made'; }
[[ $(find "$HOME" -type f | wc -l) == 4 && -s $HOME/.ssh/id_ed25519 && $(stat -c %a "$HOME/.ssh") == 700 ]] || fail 'The key with the suggested name'
printf '\n\n' | "${only[@]}" --key=id_tilde --folder='~/tilde' > "$work/only" 2>&1; [[ -s $HOME/tilde/id_tilde ]] || fail 'A folder that begins with ~'
sha256sum "$made" "$made.pub" > "$work/first"
refuses "${only[@]}" --key=id_ed25519_work --folder="$HOME/my keys/work" < /dev/null
grep -Fq 'exists already and stays' "$work/refused"
sha256sum -c --status "$work/first" || fail 'The key was replaced'
refuses "${only[@]}" --key=../x < /dev/null
refuses "${only[@]}" --key=id_x --host=example.com < /dev/null
refuses "${setup[@]}" --key=id_x --folder="$HOME/keys" < /dev/null
grep -Fq -- '--folder works only with --key-only' "$work/refused"
ok 'only a key, in a folder of your own, without a copy or an entry in the list'

# Install, repeat, load with a separate agent, and refuse a linked .pub file.
for login in .bash_profile .profile; do
  new_home "agent $login"
  auto="$HOME/.ssh/autoadd"
  mkdir -p "$auto"
  printf '# existing\nexport KEEP_ME=yes\n' > "$HOME/$login"
  # Your own SSH configuration can end without a line break.
  printf 'Host mine\n  User me' > "$HOME/.ssh/config"
  # shellcheck disable=SC2088
  printf '%s\n' '~/.ssh/fixture|example.invalid|example' > "$auto/keys.list"
  ssh-keygen -q -t ed25519 -N fixture -f "$HOME/.ssh/fixture"
  openssl rand -hex 32 > "$auto/.passkey.example"
  printf fixture | openssl enc -aes-256-cbc -pbkdf2 -salt -pass file:"$auto/.passkey.example" -out "$auto/.passphrase.example.enc"
  bash "$folder/ssh-install.sh" --install > "$work/install"
  bash "$folder/ssh-install.sh" --verify --user "$me" > "$work/verify"
  cat "$HOME/.bashrc" "$HOME/.profile" > "$HOME/initial"
  bash "$folder/ssh-install.sh" --install > "$work/install"
  cmp "$HOME/initial" <(cat "$HOME/.bashrc" "$HOME/.profile")
  ssh -G -F "$HOME/.ssh/config" mine > "$work/configuration" || fail 'ssh cannot read its configuration'
  grep -Fxq 'user me' "$work/configuration" || fail 'Your own SSH setting was changed'
  [[ $(grep -c 'AUTOADD START' "$HOME/.ssh/config") == 1 ]] || fail 'The SSH setting is there twice'
  # A new .bash_profile would hide the .profile that Ubuntu and Debian use.
  [[ $login == .bash_profile || ! -e $HOME/.bash_profile ]] || fail 'Created a .bash_profile that hides .profile'
  # shellcheck disable=SC2016
  SSH_AUTOADD_DEBUG=1 ssh-agent -a "$HOME/agent.sock" bash -seu -- "$folder" > "$work/agent" 2>&1 <<'AGENT' || { cat "$work/agent" >&2; fail 'Agent loading failed'; }
loader="$HOME/.ssh/autoadd/load_keys.sh"
bash -n "$loader"
# A login shell, as WSL opens it, loads the key and keeps the user's own settings.
[[ $(bash -lc 'printf "%s " "$KEEP_ME"; ssh-add -l | wc -l') == 'yes 1' ]]
"$loader"
[[ $(ssh-add -l | wc -l) == 1 ]]
bash "$1/ssh-install.sh" --verify --require-loaded
mv "$HOME/.ssh/fixture.pub" "$HOME/original"
ln -s "$HOME/original" "$HOME/.ssh/fixture.pub"
if "$loader"; then exit 1; fi
AGENT
  refuses bash "$folder/ssh-install.sh" --verify
done
refuses bash "$folder/ssh-install.sh" --verify --user nobody
grep -Fq 'Run this as nobody' "$work/refused"
ok 'installation, repeat, login files, separate agent and linked file refusal'

# WSL opens a login of its own beside every terminal. Six logins at once have to share one agent, started by the service of the login.
# Where there is no such service, the terminal starts it. An agent of the terminal keeps Linux running, so that is only the second choice.
tools="$work/made-up tools"; mkdir "$tools"; agents="$work/agents"
real=$(command -v ssh-agent)
# From version 10.1 on, OpenSSH puts the socket of an agent into the home folder, and it writes that name without quotes. This home has a space.
cat > "$tools/ssh-agent" <<TOOL
#!/bin/sh
echo "\$@" >> "$agents"
case " \$* " in *' -a '*) ;; *) set -- "\$@" -a "\$HOME/.ssh/agent of its own" ;; esac
exec "$real" "\$@"
TOOL
cat > "$tools/systemd-run" <<'TOOL'
#!/usr/bin/env bash
[[ -e $XDG_RUNTIME_DIR/services ]] || exit 1
echo "$@" >> "$XDG_RUNTIME_DIR/services"
while [[ $1 == -* ]]; do shift; done
setsid "$@" > /dev/null 2>&1 9>&- &
TOOL
printf '#!/bin/sh\nexit 1\n' > "$tools/systemctl"
chmod +x "$tools"/*
for way in service terminal; do
  HOME="$work/homes/agent .profile"; export HOME; auto="$HOME/.ssh/autoadd"
  [[ -L $HOME/.ssh/fixture.pub ]] && mv -fT "$HOME/original" "$HOME/.ssh/fixture.pub"
  rm -f "$auto/agent.env"; : > "$agents"
  if [[ $way == service ]]; then : > "$XDG_RUNTIME_DIR/services"; else rm "$XDG_RUNTIME_DIR/services"; fi
  for n in {1..6}; do
    # shellcheck disable=SC2016
    SSH_AUTOADD_DEBUG=1 PATH="$tools:$PATH" timeout 60 bash -lc 'echo "$(ssh-add -l | wc -l) $SSH_AUTH_SOCK"' > "$work/login $n" 2> "$work/login $n said" &
  done
  wait
  cat "$work"/login\ [1-6] | sort -u > "$work/logins"
  socket=$(cut -d' ' -f2- "$work/logins")
  [[ $(wc -l < "$work/logins") == 1 && $(cut -d' ' -f1 "$work/logins") == 1 && -S $socket ]] || { cat "$work/logins" "$work"/login\ *said >&2; fail "Six logins at once do not share one agent with the key ($way)"; }
  [[ $(wc -l < "$agents") == 1 ]] || { cat "$agents" >&2; fail "More than one agent was started ($way)"; }
  if [[ $way == service ]]; then
    [[ $socket == "$XDG_RUNTIME_DIR/ssh-autoadd.sock" ]] || fail 'The agent does not belong to the service'
    grep -Eq -- '--user .*--unit=ssh-autoadd .*ssh-agent -D -a' "$XDG_RUNTIME_DIR/services" || fail 'The service was asked for something else'
  fi
  # The agent lives on, and it must not hold the lock, or every later login would wait.
  flock -n "$auto/.lock" true || fail "The agent holds the lock ($way)"
  # Only the agent of this test ends. Its number comes from its own file, or from its socket in the folder of this test.
  # shellcheck disable=SC1091
  if [[ $way == service ]]; then number=$(pgrep -u "$me" -f -- "-a $XDG_RUNTIME_DIR/ssh-autoadd.sock"); else number=$(. "$auto/agent.env"; echo "$SSH_AGENT_PID"); fi
  [[ $number =~ ^[0-9]+$ && $(tr '\0' ' ' < "/proc/$number/cmdline") == *ssh-agent* ]] || fail "The agent of this test is not known ($way): $number"
  kill "$number"
done
ok 'six logins at once share one agent, which belongs to the login and not to the terminal'

# A template appears when no list exists yet.
new_home template
bash "$folder/ssh-install.sh" --install > "$work/template"
# shellcheck disable=SC2088
grep -Fq '~/.ssh/id_ed25519|github.com|github' "$HOME/.ssh/autoadd/keys.list"

# Keys on a Windows drive look readable to everyone, so OpenSSH refuses them there.
new_home register
saved="$work/Windows user/keys"
source_dir="$work/source path \$sample"
mkdir -p "$saved/.ssh/autoadd" "$source_dir"
ssh-keygen -q -t ed25519 -C fixture -N 'synthetic native' -f "$saved/.ssh/id_ed25519_test"
rm -- "$saved/.ssh/id_ed25519_test.pub"
chmod 644 "$saved/.ssh/id_ed25519_test"
# shellcheck disable=SC2088
printf '%s\n' '~/.ssh/id_ed25519_test|github.com|github' > "$saved/.ssh/autoadd/keys.list"
register() { bash "$folder/ssh-key-register.sh" --assets="$saved" "$@"; }
register --repair-public --dry-run > "$work/preview"
[[ ! -e $saved/.ssh/id_ed25519_test.pub ]] || fail 'The preview wrote a file'
terminal "$(printf 'bash %q --assets=%q --repair-public' "$folder/ssh-key-register.sh" "$saved")" 'synthetic native'
grep -Fq 'Key: id_ed25519_test' "$work/terminal" || fail 'No passphrase prompt'
ssh-keygen -lf "$saved/.ssh/id_ed25519_test.pub" >/dev/null
ssh-keygen -q -t ed25519 -C fixture -N '' -f "$source_dir/id_ed25519_extra"
rm -- "$source_dir/id_ed25519_extra.pub"
extra=(--key="$source_dir/id_ed25519_extra" --host=example.com --id=extra)
register "${extra[@]}" --dry-run > "$work/preview"
[[ ! -e $saved/.ssh/id_ed25519_extra ]] || fail 'The preview wrote a key'
bash -uc "$(tail -1 "$work/preview")" > "$work/registered"
[[ -f $saved/.ssh/id_ed25519_extra && -f $saved/.ssh/id_ed25519_extra.pub ]] || fail 'The key pair was not saved'
# shellcheck disable=SC2088
grep -Fqx '~/.ssh/id_ed25519_extra|example.com|extra' "$saved/.ssh/autoadd/keys.list"
refuses bash "$folder/ssh-key-register.sh" --assets="$saved/../keys" --repair-public --dry-run
cp "$saved/.ssh/id_ed25519_test.pub" "$source_dir/id_ed25519_extra.pub"
refuses register "${extra[@]}" --replace
grep -Fq 'Mismatched public companion' "$work/refused"
printf 'invalid\n' > "$source_dir/id_ed25519_extra.pub"
refuses register "${extra[@]}" --replace
grep -Fq 'Cannot read the SSH key pair' "$work/refused"
ssh-keygen -lf "$saved/.ssh/id_ed25519_extra.pub" >/dev/null || fail 'A refused key damaged the saved one'
ssh-keygen -q -t ecdsa -b 384 -m PEM -C fixture -N 'synthetic pem' -f "$source_dir/id_ec"
register_pem=$(printf 'bash %q --assets=%q --key=%q --host=example.invalid --id=ec' "$folder/ssh-key-register.sh" "$saved" "$source_dir/id_ec")
bash -c "$register_pem --dry-run" > "$work/preview"
grep -Fq 'unlock required' "$work/preview"
[[ ! -e $saved/.ssh/id_ec ]] || fail 'The PEM preview wrote a key'
terminal "$register_pem" 'synthetic pem'
cmp "$source_dir/id_ec" "$saved/.ssh/id_ec"
cmp "$source_dir/id_ec.pub" "$saved/.ssh/id_ec.pub"
ok 'saves and repairs keys in a folder with spaces, with a preview first'

# Copying saved keys into a home folder.
saved="$work/clean"
new_home 'owner home'
mkdir -p "$saved/.ssh/autoadd" "$HOME/.ssh"
prepare() { bash "$folder/wsl-prep-ssh.sh" --src="$saved"; }
ssh-keygen -q -t ed25519 -N '' -f "$saved/.ssh/id_ed25519_test"
list="$saved/.ssh/autoadd/keys.list"
refuses prepare
grep -Fq "Missing file: $list" "$work/refused"
printf '# nothing yet\n' > "$list"
refuses prepare
grep -Fq 'No keys are listed' "$work/refused"
for bad in '../id_ed25519_test' 'id_ed25519_test_more' 'id_ed25519_test.pub'; do
  # shellcheck disable=SC2088
  printf '~/.ssh/%s|example.invalid|example\n' "$bad" > "$list"
  refuses prepare
done
# shellcheck disable=SC2088
printf '%s\n' '~/.ssh/id_ed25519_test|github.com|github' > "$list"
ln -s /nonexistent "$saved/.ssh/untrusted-link"
refuses prepare
grep -Fq 'Links are not allowed' "$work/refused"
unlink "$saved/.ssh/untrusted-link"
printf 'not registered\n' > "$saved/.ssh/agent.env"
key="$HOME/.ssh/id_ed25519_test"
printf 'local work\n' > "$key"
refuses prepare
grep -Fxq 'local work' "$key" || fail 'An existing key was overwritten'
rm "$key"
mv "$saved/.ssh/id_ed25519_test.pub" "$work/public"
cp "$work/Windows user/keys/.ssh/id_ed25519_extra.pub" "$saved/.ssh/id_ed25519_test.pub"
refuses prepare
[[ ! -e $key ]] || fail 'Half a key pair was copied'
mv "$work/public" "$saved/.ssh/id_ed25519_test.pub"
prepare > "$work/prepared"
[[ ! -e $HOME/.ssh/agent.env && $(stat -c %a "$key") == 600 ]] || fail 'Copied too much, or with wrong permissions'
cmp "$list" "$HOME/.ssh/autoadd/keys.list"
refuses bash "$folder/wsl-prep-ssh.sh" --src="$saved" --user=root
ok 'copies only listed keys, keeps existing ones and refuses links and wrong pairs'

# Encrypted OpenSSH and PEM keys, from the saved folder to a loaded agent.
new_home pem
saved="$work/SSH sources"
mkdir -p "$saved/.ssh/autoadd"
# shellcheck disable=SC2088
printf '%s\r\n' '~/.ssh/id_ec_test|example.invalid|signing' '~/.ssh/id_extra|extra.invalid|extra' > "$saved/.ssh/autoadd/keys.list"
pem="$saved/.ssh/id_ec_test"
native="$saved/.ssh/id_extra"
ssh-keygen -q -t ecdsa -b 384 -m PEM -C fixture -f "$pem" -N ' synthetic pem '
ssh-keygen -q -t ed25519 -C fixture -f "$native" -N 'synthetic native'
sha256sum "$pem" "$pem.pub" "$native" "$native.pub" "$saved/.ssh/autoadd/keys.list" > "$HOME/originals"
prepare_line=$(printf 'bash %q --src=%q' "$folder/wsl-prep-ssh.sh" "$saved")
install_line=$(printf 'bash %q --install' "$folder/ssh-install.sh")
if terminal "$prepare_line" 'synthetic wrong'{1..5}; then fail 'PEM accepted a wrong passphrase'; fi
grep -Fq 'after 5 tries' "$work/terminal"
[[ ! -e $HOME/.ssh/id_ec_test && ! -e $HOME/.ssh/autoadd/.passkey.signing ]]
mv "$pem.pub" "$HOME/right"
cp "$native.pub" "$pem.pub"
if terminal "$prepare_line" ' synthetic pem '; then fail 'PEM accepted a different .pub file'; fi
grep -Fq 'Mismatched public companion' "$work/terminal"
[[ ! -e $HOME/.ssh/id_ec_test && ! -e $HOME/.ssh/autoadd/keys.list ]]
mv "$HOME/right" "$pem.pub"
terminal "$prepare_line" ' synthetic pem '
if terminal "$install_line" 'synthetic wrong'{1..5}; then fail 'OpenSSH accepted a wrong passphrase'; fi
grep -Fq 'after 5 tries' "$work/terminal"
[[ ! -e $HOME/.ssh/autoadd/.passkey.extra && ! -e $HOME/.ssh/autoadd/.passphrase.extra.enc ]]
terminal "$install_line" 'synthetic native'
bash "$folder/wsl-prep-ssh.sh" --src="$saved" < /dev/null > "$work/prepared"
bash "$folder/ssh-install.sh" --verify > "$work/verify"
rm -- "$HOME/.ssh/id_ec_test.pub"
bash "$folder/ssh-install.sh" --install < /dev/null > "$work/install"
cmp <(awk '{print $1,$2}' "$pem.pub") <(awk '{print $1,$2}' "$HOME/.ssh/id_ec_test.pub")
ssh-agent -a "$HOME/agent.sock" bash -seu -- "$folder" > "$work/agent" 2>&1 <<'AGENT' || { cat "$work/agent" >&2; fail 'Encrypted keys were not loaded'; }
"$HOME/.ssh/autoadd/load_keys.sh"
"$HOME/.ssh/autoadd/load_keys.sh"
[[ $(ssh-add -l | wc -l) == 2 ]]
bash "$1/ssh-install.sh" --verify --require-loaded > "$HOME/agent-check"
[[ $(grep -c "loaded: id_.* for " "$HOME/agent-check") == 2 ]]
ssh-add -d "$HOME/.ssh/id_extra.pub"
if bash "$1/ssh-install.sh" --verify --require-loaded > "$HOME/agent-check" 2>&1; then exit 1; fi
grep -q 'registered key extra is missing' "$HOME/agent-check"
AGENT
cp "$native.pub" "$HOME/.ssh/id_ec_test.pub"
refuses bash "$folder/ssh-install.sh" --verify
sha256sum -c --status "$HOME/originals"
ok 'encrypted P-384 PEM and OpenSSH keys, wrong passphrases, repair and agent loading'
