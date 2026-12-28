#!/usr/bin/env bash
set -euo pipefail

# Copies each scripts/linux folder alone into an empty folder. Runs what works
# without root and checks the parts of the setup that change files.
root=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)
work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
fail() { echo "[linux] $*" >&2; exit 1; }
systems=(centos ubuntu debian)

for system in "${systems[@]}"; do
  cp -r -- "$root/scripts/linux/$system" "$work/only $system"
  # Only the two system files may differ.
  for file in bootstrap-wsl.sh npm-guard.sh microsoft.asc claude-code.asc wsl-setup.ps1 wsl-setup-lib.ps1; do
    cmp "$root/scripts/linux/centos/$file" "$work/only $system/$file" || fail "Copy your change in $file to all three systems."
  done
  env -i PATH=/usr/bin:/bin bash "$work/only $system/bootstrap-wsl.sh" --help | grep -q -- '--user=NAME'
  for arguments in '' '--user=root' '--user=Upper' '--user=me --verify --update' '--user=me --access=other' \
    '--user=me --tools=' '--user=me --tools=git,vim' '--user=me --tools=git --access=core' '--user=me --tools=git --update' \
    '--user=me --have --tools=git' '--user=me --have --verify'; do
    # shellcheck disable=SC2086 # Each case holds several arguments.
    if said=$(bash "$work/only $system/bootstrap-wsl.sh" $arguments 2>&1); then fail "$system accepted: $arguments"; fi
    # Refused for what was asked, not because this computer runs another system.
    [[ $said != *'This folder sets up'* ]] || fail "$system does not look at: $arguments"
  done
  # Another system is named before anything is changed.
  # shellcheck source=/dev/null
  here=$(. /etc/os-release && echo "$ID:${VERSION_ID:-}") wanted=$(. "$work/only $system/system.sh" && echo "$SYSTEM_ID")
  if [[ $here != "$wanted" ]]; then
    reason=$(bash "$work/only $system/bootstrap-wsl.sh" --user=me 2>&1) && fail "$system accepted $here."
    [[ $reason == *"This is $here"* ]] || fail "$system does not name the wrong system."
  fi
done

for system in "${systems[@]}"; do
  # Everything between the settings and the last part, without running the setup.
  # shellcheck disable=SC2016 # This is a pattern, not a variable.
  sed -n '/^conf=/,/^if \$have; then$/p' "$work/only $system/bootstrap-wsl.sh" | sed '$d' >"$work/$system.functions"
  AREA="$work/$system area" FOLDER="$work/only $system" FUNCTIONS="$work/$system.functions" bash -s <<'LINUXTEST'
set -euo pipefail
trap 'echo "[linux] $SYSTEM_NAME failed at line $LINENO: $BASH_COMMAND" >&2' ERR
mkdir "$AREA"
here=$FOLDER user=$(id -un) access=core update=false verify=false stop=false events=false single=false tools=()
source "$FOLDER/system.sh"
say() { echo "$*" >>"$AREA/said"; }
die() { echo "$*" >"$AREA/reason"; exit 1; }
event() { :; }
source "$FUNCTIONS"
conf=$AREA/wsl.conf path_profile=$AREA/path.sh
user_home() { echo "$AREA"; }
refused() { if ("$@") >/dev/null 2>&1; then echo "[linux] Accepted: $*" >&2; exit 1; fi; }

# wsl.conf keeps everything else, and the old file is saved before the first change.
cat >"$conf" <<'CONF'
# My notes
[boot]
command = "/usr/local/sbin/my start"
[automount]
options = "metadata"

[User]
default = other # old login
CONF
cp "$conf" "$AREA/before"
set_conf_value user default new
set_conf_value boot systemd true
cat >"$AREA/expected" <<'CONF'
# My notes
[boot]
systemd=true
command = "/usr/local/sbin/my start"
[automount]
options = "metadata"

[User]
default=new
CONF
cmp "$conf" "$AREA/expected"
copies=("$conf".backup-*)
[[ ${#copies[@]} == 1 ]]
cmp "${copies[0]}" "$AREA/before"
[[ $(conf_value user default) == new && $(conf_value boot systemd) == true ]]
conf_is user default new
refused conf_is user default someone
# A second run changes nothing and saves nothing.
conf_saved=false
set_conf_value user default new
set_conf_value boot systemd true
cmp "$conf" "$AREA/expected"
! $conf_saved
# No file yet.
conf=$AREA/new.conf
set_conf_value user default new
set_conf_value boot systemd true
[[ $(conf_value user default) == new && $(conf_value boot systemd) == true ]]
# A link is never replaced.
ln -s "$AREA/before" "$AREA/link.conf"
conf=$AREA/link.conf
refused set_conf_value user default new
[[ -L $AREA/link.conf ]]

# The prompt is added once and the rest of .bashrc stays.
printf 'alias mine=true\n' >"$AREA/.bashrc"
chmod 600 "$AREA/.bashrc"
setup_shell
setup_shell
[[ $(grep -Fc "$prompt_start" "$AREA/.bashrc") == 1 && $(head -1 "$AREA/.bashrc") == 'alias mine=true' ]]
[[ $(stat -c %a "$AREA/.bashrc") == 600 && $(current_prompt) == "$prompt_text" ]]
bash -n "$AREA/.bashrc"
# A last line without a line break stays a line of its own. A prompt without its end is not touched.
printf 'alias mine=true' >"$AREA/.bashrc"
setup_shell
[[ $(head -1 "$AREA/.bashrc") == 'alias mine=true' && $(current_prompt) == "$prompt_text" ]]
printf '%s\nold\nalias mine=true\n' "$prompt_start" >"$AREA/.bashrc"
cp "$AREA/.bashrc" "$AREA/unfinished"
refused setup_shell
cmp "$AREA/.bashrc" "$AREA/unfinished"
grep -q 'without its end' "$AREA/reason"
same_text "$path_profile" "$path_text"

# One package folder is always missing, so df ends with an error although it says enough.
for free in 9 99999999; do
  ( df() { printf 'Avail\n%s\n' "$free"; return 1; }; [[ $free == 9 ]] || ! full; [[ $free != 9 ]] || full )
done

# What a missing tool would download, from the lists that are here already. Without them, nobody knows it.
if declare -f finish_interrupted >/dev/null; then
  (
    # As apt does it: a name that it does not know is taken for a pattern, and packages with other names answer.
    known=1 work=$AREA/look
    apt-cache() {
      echo "$*" >>"$AREA/looks"
      [[ -n $known ]] || { [[ ${*: -1} != g++ ]] || printf 'libgcc-s1:\n  Installed: 14.2.0-19\n  Candidate: 14.2.0-19\n'; return 0; }
      printf 'other:\n  Candidate: 9.9.9\n%s:\n  Installed: (none)\n  Candidate: %s\n  Version table:\n 500 https://%s\n' "${*: -1}" "$candidate" "$from"
    }
    apt-get() { [[ " $* " == *' --print-uris install '* ]] && echo "$*" >"$AREA/asked" && printf "'https://one.example/%s.deb' %s.deb %s SHA256:0\n" a a 1000 b b 234; }
    candidate=1:2.47.2-0.1 from=deb.debian.org
    [[ $(offer git) == '1234 2.47.2' ]]
    [[ $(offer --no-install-recommends python3 python3-pip) == '1234 2.47.2' ]]
    grep -q -- '--print-uris install --no-install-recommends python3 python3-pip$' "$AREA/asked"
    candidate=20.19.2+dfsg-1
    [[ $(offer nodejs) == '0 24' ]]
    candidate=24.24.0-1nodesource1 from=deb.nodesource.com/node_24.x
    [[ $(offer nodejs) == '1234 24.24.0' ]]
    # A fresh system: the lists and the source of Node.js come into a folder of our own, and no package answers for another.
    known=
    [[ -z $(offer git || true) && -z $(offer g++ make || true) ]]
    mkdir -p "$AREA/etc/sources"; echo 'deb http://deb.debian.org/debian trixie main' >"$AREA/etc/sources/mine.list"
    # An ordinary user may not read all of the lists that the system has. What is missing is loaded again.
    mkdir -p "$AREA/known lists/partial"; echo known >"$AREA/known lists/one"; touch -d '2026-08-04 10:00' "$AREA/known lists/one"; chmod 000 "$AREA/known lists/partial"
    apt_sources=$AREA/etc/sources apt_keys=$AREA/etc/keys apt_lists="$AREA/known lists"
    before=$(find "$AREA/etc" -type f -exec sha256sum {} +)
    download() { echo key >"$2"; }
    unset -f apt-get
    mkdir "$AREA/apt-bin"; printf '#!/bin/sh\necho "$*" >>"$AREA/updates"; [ "$(wc -l <"$AREA/updates")" -ge 3 ]\n' >"$AREA/apt-bin/apt-get"; chmod +x "$AREA/apt-bin/apt-get"
    PATH=$AREA/apt-bin:$PATH
    sleep() { :; }
    prepare_offer
    # Two requests for the lists failed here, and the third one brought them.
    [[ $(wc -l <"$AREA/updates") == 3 ]]
    grep -Eq "^-o Dir::Etc::sourceparts=$work/apt/sources -o Dir::State::lists=$work/apt/lists .* -qq -o APT::Update::Error-Mode=any update$" "$AREA/updates"
    [[ -s $work/apt/lists/one && -s $work/apt/sources/mine.list && -s $work/apt/sources/nodesource.sources && -s $work/apt/keys/nodesource.asc ]]
    # With the date of today most servers would answer that nothing is newer, and the old lists would count.
    [[ $(stat -c %Y "$work/apt/lists/one") == "$(stat -c %Y "$AREA/known lists/one")" ]]
    [[ $(find "$AREA/etc" -type f -exec sha256sum {} +) == "$before" ]]
    offer git || true
    tail -1 "$AREA/looks" | grep -q "Dir::State::lists=$work/apt/lists"
    # Without internet it goes on, and what is not known stays unknown.
    apt_sources=$AREA/etc/sources apt_keys=$AREA/etc/keys apt_look=() work=$AREA/look2
    download() { exit 10; }; printf '#!/bin/sh\nexit 100\n' >"$AREA/apt-bin/apt-get"
    prepare_offer
    [[ -z $(offer git || true) && $(offer nodejs) == '0 24' ]]
    # A system that knows everything loads nothing.
    known=1 apt_sources=$AREA/etc/sources apt_look=() work=$AREA/look3
    prepare_offer
    [[ ! -e $work && ${#apt_look[@]} == 0 ]]
  )
else
  mkdir "$AREA/no-dnf"
  ( work=$AREA/look PATH=$AREA/no-dnf; [[ -z $(offer git || true) ]] )
  (
    sleep() { :; }
    # Two requests for the lists failed here, and the third one brought them.
    offer() { echo "$*" >>"$AREA/requests"; [[ $(wc -l <"$AREA/requests") -ge 3 ]]; }
    prepare_offer
    [[ $(wc -l <"$AREA/requests") == 3 ]]
    # Without internet it goes on. After two minutes of silence it does not ask again.
    offer() { echo "$*" >>"$AREA/offline"; return 1; }
    prepare_offer
    offer() { echo "$*" >>"$AREA/silent"; return 124; }
    prepare_offer
    [[ $(wc -l <"$AREA/offline") == 3 && $(wc -l <"$AREA/silent") == 1 ]]
  )
fi

# Single tools: what the login can start already stays, and every other one comes alone, with its own packages.
(
  tools=(git python podman) installed=()
  tool_version() { [[ $1 == git ]]; }
  install_missing() { installed+=("${install_options[*]}|$*"); }
  add_node_source() { installed+=(source); }
  install_tools
  [[ ${#installed[@]} == 2 && ${installed[0]} == "${TOOL_OPTIONS[python]:-}|${TOOL_PACKAGES[python]}" && ${installed[1]} == "|${TOOL_PACKAGES[podman]}" ]]
  tools=(node) installed=()
  install_tools
  [[ ${installed[*]} == "|curl ca-certificates source |${TOOL_PACKAGES[node]}" ]]
  # pip recommends a whole compiler where the system is Ubuntu or Debian.
  ! declare -f finish_interrupted >/dev/null || [[ ${TOOL_OPTIONS[python]} == --no-install-recommends ]]
)
(
  as_user() { bash -c "$1"; }
  mkdir "$AREA/tools"
  printf '#!/bin/bash\necho "a warning" >&2; echo "git version 2.99.1"\n' >"$AREA/tools/git"
  chmod +x "$AREA/tools/git"
  PATH=$AREA/tools:$PATH
  [[ $(tool_version git 2>/dev/null) == 'git version 2.99.1' ]]
  printf '#!/bin/bash\nexit 127\n' >"$AREA/tools/git"
  refused tool_version git
)

# A failed installation shows the reason from the package manager and stops.
missing_packages() { printf '%s\n' "$@"; }
install_packages() { echo 'No space left on device'; return 1; }
refused install_missing first second
( install_missing first second || true ) >"$AREA/output" 2>&1 || true
grep -q 'No space left on device' "$AREA/output"
# So does a package manager that reports success without installing.
install_packages() { :; }
refused install_missing first
grep -q 'Still missing after the installation: first' "$AREA/reason"

# A system that you installed yourself: your package sources stay, and an unsuitable Node.js is named with the way out.
if declare -f add_source >/dev/null; then
  (
    cd "$AREA"
    apt_sources=./apt/sources.list.d apt_keys=./apt/keyrings
    download() { echo key >"$2"; }
    mkdir -p apt/sources.list.d
    echo '# deb https://one.example/packages stable main' >apt/sources.list.d/note.list
    add_source one https://one.example/packages stable https://one.example/one.gpg
    grep -Fxq 'Signed-By: ./apt/keyrings/one.gpg' apt/sources.list.d/one.sources
    echo 'deb [signed-by=/mine.gpg] https://two.example/packages stable main' >apt/sources.list.d/mine.list
    add_source two https://two.example/packages stable https://two.example/two.gpg
    [[ ! -e apt/sources.list.d/two.sources && ! -e apt/keyrings/two.gpg ]]
    # With update, the source from this setup gets its key again.
    rm apt/keyrings/one.gpg
    update=true
    add_source one https://one.example/packages stable https://one.example/one.gpg
    [[ -s apt/keyrings/one.gpg ]]
    # A key that comes with the folder is copied, not downloaded.
    download() { exit 9; }
    add_source three https://three.example/packages stable "$here/microsoft.asc"
    cmp apt/keyrings/three.asc "$here/microsoft.asc"
  )
  (
    add_source() { echo "$1" >>"$AREA/sources"; }
    dpkg-query() { [[ -n $installed ]] && echo "$installed"; }
    for installed in '' 'deinstall ok config-files 20.19.2' 'install ok installed 24.24.0-1nodesource1'; do
      rm -f "$AREA/sources"
      add_repositories full
      grep -Fxq nodesource "$AREA/sources"
      grep -Fxq claude-code "$AREA/sources"
    done
    # A login with a Claude CLI of its own needs no second one.
    mkdir -p "$AREA/.local/bin"; printf '#!/bin/sh\n' >"$AREA/.local/bin/claude"; chmod +x "$AREA/.local/bin/claude"
    rm "$AREA/sources"
    add_repositories full
    grep -Fxq github-cli "$AREA/sources"
    if grep -Fxq claude-code "$AREA/sources"; then exit 1; fi
    rm -r "$AREA/.local"
    rm "$AREA/sources"
    installed='install ok installed 20.19.2+dfsg-1'
    refused add_repositories full
    [[ ! -e $AREA/sources ]]
    grep -Fq "Node.js 20.19.2+dfsg-1 from $SYSTEM_NAME cannot run the tools of this setup" "$AREA/reason"
    grep -Fq 'sudo apt remove nodejs npm node-corepack libnode-dev' "$AREA/reason"
  )
fi

# A package list that cannot be read is an error, and an interrupted installation is finished without a question.
if declare -f finish_interrupted >/dev/null; then
  ( run() { echo "$*"; }; update_packages ) >"$AREA/output"
  grep -q '^dpkg --force-confdef --force-confold --configure -a$' "$AREA/output"
  grep -q '^apt-get -y -oDpkg::Options::=--force-confdef -oDpkg::Options::=--force-confold update -o APT::Update::Error-Mode=any$' "$AREA/output"
fi

# A new system gets all updates first, an existing one only when you ask.
updates=$(sed -n '/^# Without your login/,/^fi$\|; fi$/p' "$FOLDER/bootstrap-wsl.sh")
updated() { ( user=$1 update=$2; update_packages() { echo updated; }; eval "$updates" ); }
[[ $(updated no-such-login false) == updated && $(updated "$user" true) == updated && -z $(updated "$user" false) ]]

# A normal update never makes the check fail. Only a version that is too old does.
as_user() { bash -c "$1"; }
mkdir "$AREA/bin"
PATH=$AREA/bin:$PATH
for version in 22.22.3 24.24.0 26.1.0 99.0.0; do
  printf '#!/bin/bash\n[[ $1 == -p ]] && echo %s || echo v%s\n' "${version%%.*}" "$version" >"$AREA/bin/node"
  chmod +x "$AREA/bin/node"
  [[ $(node_ready) == "v$version" ]]
done
printf '#!/bin/bash\n[[ $1 == -p ]] && echo 20 || echo v20.1.0\n' >"$AREA/bin/node"
refused node_ready

# Every failed check is counted and shown with its reason.
check 'Good' true >"$AREA/checks"
check 'Bad' commands_present sh no-such-command >>"$AREA/checks"
[[ $failures == 1 ]]
grep -Fq '[WRONG] Bad: missing no-such-command' "$AREA/checks"

# npm, npx and yarn are switched off, and the message says what to use instead. The guard can't be used under another name.
for name in npm npx yarn; do
  ln -s "$FOLDER/npm-guard.sh" "$AREA/bin/$name"
  if "$name" install >"$AREA/output" 2>&1; then exit 1; fi
  grep -q 'Use pnpm' "$AREA/output"
  grep -q 'pnpm dlx .*in place of npx' "$AREA/output"
done
refused bash "$FOLDER/npm-guard.sh" install
LINUXTEST

  # The whole program with made-up steps: events, exit codes, the lock and a stop between two steps.
  script="$work/only $system/bootstrap-wsl.sh" run="$work/$system run"
  mkdir "$run"
  {
    echo 'set -euo pipefail; user=me update=false verify=false stop=false SYSTEM_NAME=Test BASE_PACKAGES=(base) CORE_PACKAGES=(core) FULL_PACKAGES=(full); declare -A TOOL_PACKAGES=([git]=git [node]=node [python]=python [podman]=podman [build]=make) TOOL_OPTIONS=()'
    # shellcheck disable=SC2016 # These lines are part of the program.
    echo 'access=${ACCESS:-core} lock=$RUN/lock have=${HAVE:-false} single=false; IFS=, read -ra tools <<<"${TOOLS:-}"; [[ $have == false && -z ${TOOLS:-} ]] || single=true'
    sed -n '/^events=false/,/^user=/p' "$script" | sed '$d'
    # shellcheck disable=SC2016
    echo '[[ -z ${EVENTS:-} ]] || { events=true; exec 3>&1 1>&2; }; [[ -z ${STOP:-} ]] || stop=true'
    # shellcheck disable=SC2016
    sed -n '/^if \$stop; then$/,/^fi$/p' "$script" | sed '/EUID/d'
    sed -n '/^# One setup at a time/,/^trap finish EXIT$/p' "$script"
    cat "$work/$system.functions"
    cat <<'STUBS'
update_packages() { :; }
missing_packages() { [[ -e $RUN/installed ]] || printf '%s\n' "$@"; }
install_packages() { run bash "$RUN/manager"; touch "$RUN/installed"; }
add_repositories() { :; }; prepare_offer() { :; }; setup_command_names() { :; }; setup_wsl() { :; }; setup_shell() { :; }; setup_user() { :; }; setup_node() { :; }
online() { [[ -z ${OFFLINE:-} ]]; }
full() { [[ -n ${FULL:-} ]]; }
sleep() { SECONDS=$((SECONDS + 400)); }
check_all() { check 'A "quoted" \ check' true; ! [[ -n ${WRONG:-} ]] || check Bad false; }
STUBS
    # shellcheck disable=SC2016
    echo 'eval "${CHANGE:-}"'
    # shellcheck disable=SC2016
    sed -n '/^if \$have; then$/,$p' "$script"
  } >"$run/program"
  # expect <exit code> <what it says> [NAME=value...]
  expect() {
    local code=0 want=$1 said=$2
    shift 2
    rm -f "$run/installed" "$run/again"
    # A shell can start a program in the background with Ctrl+C switched off, and then no trap in it hears Ctrl+C.
    env RUN="$run" EVENTS=1 "$@" setsid -w python3 -I -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp(sys.argv[1], sys.argv[1:])' \
      bash "$run/program" >"$run/events" 2>"$run/said" || code=$?
    [[ $code == "$want" ]] || { cat "$run/events" "$run/said" >&2; fail "$system ended with $code in place of $want: $*"; }
    grep -Fq -- "$said" "$run/events" || { cat "$run/events" >&2; fail "$system does not say: $said"; }
    python3 -I - "$run/events" "$code" <<'PYTHON' || fail "$system wrote wrong events: $*"
import json, sys
rows = [json.loads(line) for line in open(sys.argv[1], encoding='utf-8')]
assert all(list(row) == ['step', 'state', 'amount', 'total', 'code', 'message'] for row in rows), rows
last = {'0': 'finished', '15': 'stopped'}.get(sys.argv[2], 'failed')
assert [row['state'] for row in rows if row['state'] in ('finished', 'stopped', 'failed')] == [last] and rows[-1]['state'] == last, rows
assert bool(rows[-1]['code']) == (last != 'finished')
PYTHON
  }
  # The Claude CLI comes with the full tools, unless this login has its own.
  own="$run/home"
  mkdir -p "$own/.local/bin"
  : >"$run/manager"
  # shellcheck disable=SC2016 # The program expands these.
  asks='user_home() { echo "$RUN/home"; }; install_missing() { say "Asks for $*"; }'
  expect 0 '"state":"finished"' ACCESS=full CHANGE="$asks"
  grep -q 'Asks for core full claude-code$' "$run/said" || { cat "$run/said" >&2; fail "$system does not install the Claude CLI."; }
  printf '#!/bin/sh\n' >"$own/.local/bin/claude"; chmod +x "$own/.local/bin/claude"
  expect 0 '"state":"finished"' ACCESS=full CHANGE="$asks"
  grep -q 'Asks for core full$' "$run/said" || fail "$system installs a second Claude CLI."
  # A command that says nothing for minutes. A sign of life comes once a minute, and here a minute is short.
  mkdir "$run/quick"
  printf '#!/bin/sh\nexec /usr/bin/sleep 0.1\n' >"$run/quick/sleep"
  chmod +x "$run/quick/sleep"
  echo '/usr/bin/sleep 1' >"$run/manager"
  # shellcheck disable=SC2016 # The program expands these.
  expect 0 '"state":"finished"' CHANGE='PATH=$RUN/quick:$PATH'
  grep -q 'Still working. Minutes in this command so far: 0' "$run/said" || fail "$system is silent while a long command works."
  echo 'echo "(1/4): one.rpm"; echo "(4/4): two.rpm"; echo "  Preparing   :         1/1"; echo "  Installing  : one   1/2"; echo "  Installing  : two   2/2"; echo "  Verifying  : one   1/2"
    echo "dlstatus:3:50.5:Retrieving"; echo "pmstatus:one:100.0:Installed"' >"$run/manager"
  expect 0 '"message":"A \"quoted\" \\ check"'
  [[ $(grep -c '"state":"start"' "$run/events") == 6 && $(grep -c '"state":"done"' "$run/events") == 6 ]] || fail "$system does not name six steps."
  [[ $(sed -n 's/.*"progress","amount":\([0-9]*\).*/\1/p' "$run/events" | tr '\n' ' ') == '12 50 75 100 ' ]] || { cat "$run/events" >&2; fail "$system counts wrongly."; }
  if grep -q status: "$run/said"; then fail "$system shows the lines for programs."; fi
  expect 0 '"step":"checks","state":"start","amount":4,"total":4' ACCESS=linux
  if grep -q '"step":"tools"\|"step":"node"' "$run/events"; then fail "$system installs tools with only Linux."; fi
  echo 'echo "E: You do not have enough free space in /var/cache" >&2; exit 100' >"$run/manager"
  expect 12 '"code":"space"'
  echo 'echo "Curl error (23): Failed writing received data to disk/application for http://one.example/x [Failure writing output]" >&2; exit 1' >"$run/manager"
  expect 12 '"code":"space"'
  echo 'echo "error: write failed: Read-only file system" >&2; exit 1' >"$run/manager"
  expect 12 'The Windows drive that holds it is probably full'
  echo 'echo "E: Failed to fetch https://one.example/dists/x  Connection timed out" >&2; exit 100' >"$run/manager"
  expect 11 'https://one.example does not answer as it should'
  expect 10 '"code":"internet"' OFFLINE=1
  expect 12 '"code":"space"' FULL=1
  echo 'echo "dpkg: error: dpkg frontend lock was locked by another process with pid 7" >&2; exit 2' >"$run/manager"
  expect 13 '"code":"busy"'
  # shellcheck disable=SC2016 # The manager is a script of its own.
  echo 'if [[ ! -e $RUN/again ]]; then touch "$RUN/again"; exit 200; fi' >"$run/manager"
  expect 0 '"state":"finished"'
  grep -q 'Waiting up to ten minutes' "$run/said" || fail "$system does not say that it waits."
  # Corepack gives up at the first request that fails, so setup asks up to three times. Everything else gets no second try.
  # shellcheck disable=SC2016 # The manager is a script of its own.
  refused='echo x >>"$RUN/tries"; [[ $(wc -l <"$RUN/tries") == "${GOOD:-}" ]] || { echo "Internal Error: Error when performing the request to https://two.example/pnpm; for troubleshooting help, see https://three.example/x" >&2; exit 1; }'
  echo "$refused" >"$run/manager"
  expect 0 '"state":"finished"' GOOD=3
  rm "$run/tries"
  expect 11 'https://two.example does not answer as it should'
  [[ $(wc -l <"$run/tries") == 3 ]] || fail "$system asks $(wc -l <"$run/tries") times in place of three."
  # shellcheck disable=SC2016 # The manager is a script of its own.
  echo 'echo x >>"$RUN/others"; echo "E: Something else" >&2; exit 100' >"$run/manager"
  expect 1 'This step ended with code 100'
  [[ $(wc -l <"$run/others") == 1 ]] || fail "$system starts a command again that failed for another reason."
  # Without a connection apt and dnf would ask for up to 18 minutes. Setup ends them itself, with everything that they have started, and says
  # why. As long as something arrives, a server answers or an installation has begun, they go on.
  mkdir -p "$run/bin"
  # shellcheck disable=SC2016 # The program expands these.
  loads='PATH=$RUN/bin:$PATH; sleep() { command sleep 0.05; }; arrived() { cat "$RUN/bytes"; }; installing() { [[ -e $RUN/began ]]; }
    install_packages() { run apt-get install; run dnf install; touch "$RUN/installed"; }'
  # shellcheck disable=SC2016 # This one is a script of its own.
  printf '%s\n' '#!/bin/bash' 'command sleep "${LONG:-1}" & echo $! >"$RUN/part"; wait $!; echo "${0##*/}" >>"$RUN/whole-way"' >"$run/bin/apt-get"
  chmod +x "$run/bin/apt-get"
  cp "$run/bin/apt-get" "$run/bin/dnf"
  echo 0 >"$run/bytes"
  began=$SECONDS
  expect 10 'There is no internet connection. Check it, then start the same again.' OFFLINE=1 LONG=60 CHANGE="$loads"
  [[ ! -e $run/whole-way && $((SECONDS - began)) -lt 40 ]] || fail "$system waits until the package manager gives up."
  ! kill -0 "$(<"$run/part")" 2>/dev/null || fail "$system leaves a part of the package manager running."
  expect 0 '"state":"finished"' CHANGE="$loads"
  touch "$run/began"
  expect 0 '"state":"finished"' OFFLINE=1 CHANGE="$loads"
  rm "$run/began"
  # shellcheck disable=SC2016
  expect 0 '"state":"finished"' OFFLINE=1 CHANGE="$loads"'; arrived() { echo $(( $(date +%s%N) / 1000 )); }'
  [[ $(tr '\n' ' ' <"$run/whole-way") == 'apt-get dnf apt-get dnf apt-get dnf ' ]] || fail "$system ends a package manager that works."
  : >"$run/manager"
  expect 14 '"state":"wrong","amount":0,"total":0,"code":"check","message":"Bad"' WRONG=1
  # Single tools: only these two steps, one answer for each tool, and nothing that belongs to the whole setup.
  # shellcheck disable=SC2016 # The program expands these.
  single='for name in update_packages setup_user setup_wsl setup_shell setup_node add_repositories check_all; do eval "$name() { touch \"\$RUN/too-much\"; }"; done
    tool_version() { [[ $1 == git || -e $RUN/installed ]] && echo "$1 version 2.5.1"; }; add_node_source() { :; }; offer() { echo "5000000 3.4"; }'
  expect 0 '"step":"node","state":"ok","amount":0,"total":0,"code":"","message":"Node.js: node version 2.5.1"' TOOLS=git,node CHANGE="$single"
  [[ $(grep -o '"step":"[a-z]*","state":"start"' "$run/events" | tr -d '\n') == '"step":"tools","state":"start""step":"checks","state":"start"' ]] || fail "$system does more than add the tools."
  grep -q 'Git is there already' "$run/said" || fail "$system does not leave a tool that is there."
  expect 14 '"step":"node","state":"wrong"' TOOLS=git,node CHANGE="$single; verify=true"
  [[ ! -e $run/installed ]] || fail "$system installs during a check."
  expect 0 '"step":"git","state":"there","amount":0,"total":0,"code":"","message":"2.5.1"' HAVE=true CHANGE="$single"
  grep -Fq '"step":"podman","state":"missing","amount":5000000,"total":0,"code":"","message":"3.4"' "$run/events" || fail "$system does not say what a tool needs."
  [[ $(grep -c '"state":"\(there\|missing\)"' "$run/events") == 5 && ! -e $run/installed ]] || fail "$system does not show five tools."
  expect 0 '"step":"build","state":"missing","amount":0,"total":0,"code":"","message":""' HAVE=true CHANGE="$single; offer() { return 1; }"
  [[ ! -e $run/too-much ]] || fail "$system changes more than the tools."
  # A look works while a setup runs.
  # shellcheck disable=SC2016
  expect 0 '"state":"finished"' CHANGE='setup_user() { HAVE=true EVENTS= CHANGE= bash "$RUN/program" >&2; }; tool_version() { echo 1.0; }'
  # A command that ends with 12 for its own reasons is not "no space".
  expect 1 'This step ended with an error' CHANGE='setup_user() { return 12; }'
  # shellcheck disable=SC2016 # The program expands these.
  expect 15 'Stopped after step 2 of 6' CHANGE='setup_user() { STOP=1 bash "$RUN/program" >&2; }'
  # Ctrl+C reaches everything that belongs to the terminal: answered at once, and the installation ends normally.
  # shellcheck disable=SC2016
  echo 'kill -INT -- "-$(<"$RUN/lock")"; sleep 0.5; grep -q "Stopping after this step" "$RUN/said" && echo done >"$RUN/whole"' >"$run/manager"
  expect 15 'Stopped after step 1 of 6'
  [[ -s $run/whole ]] || fail "$system does not answer at once."
  # A command that breaks off after you stopped it is no error.
  # shellcheck disable=SC2016
  echo 'kill -INT -- "-$(<"$RUN/lock")"; sleep 0.2; exit 100' >"$run/manager"
  expect 15 '"code":"stopped"'
  # So does a stop while it waits for another installation, and one during the checks.
  # shellcheck disable=SC2016
  echo 'STOP=1 bash "$RUN/program" >&2; exit 200' >"$run/manager"
  # shellcheck disable=SC2016
  expect 15 '"code":"stopped"' CHANGE='sleep() { SECONDS=$((SECONDS + 400)); touch "$RUN/waited"; }'
  [[ ! -e $run/waited ]] || fail "$system goes on waiting after a stop."
  : >"$run/manager"
  # shellcheck disable=SC2016
  expect 15 '"code":"stopped"' CHANGE='verify=true; check_all() { check One env STOP=1 bash "$RUN/program"; check Two false; }'
  if grep -q '"message":"Two' "$run/events"; then fail "$system goes on with the checks after a stop."; fi
  # shellcheck disable=SC2016
  expect 0 '"state":"finished"' CHANGE='setup_user() { code=0; EVENTS= CHANGE= bash "$RUN/program" >&2 || code=$?; (( code == 13 )); }'
  RUN=$run STOP=1 bash "$run/program" | grep -q 'No setup is running' || fail "$system stops a setup that does not run."
  echo "[linux][OK] scripts/linux/$system alone: options, wsl.conf, prompt, packages, single tools, versions, npm guard, events, exit codes, lock and stop"
done
