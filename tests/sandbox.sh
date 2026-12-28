#!/usr/bin/env bash
# Every folder in scripts has to work when it is copied out on its own. This copies each one into an empty
# directory, runs the help of its scripts there and looks for anything that points outside the folder.
# The test named beside each folder then uses its scripts for real, also from such a copy.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
area=$(mktemp -d)
trap 'rm -rf -- "$area"' EXIT
declare -A tests=(
  [certificates]=certificates.ps1
  [disk]=wsl-disk-tool.ps1
  [git]=git.sh
  [idle]=idle.ps1
  [linux/centos]=setup.ps1
  [linux/debian]=setup.ps1
  [linux/ubuntu]=setup.ps1
  [recovery]=recovery.ps1
  [ssh]=ssh.sh
  [tooling]=tooling.sh
)
fail() { echo "[sandbox][FAIL] $*" >&2; exit 1; }

# A folder without a test, a test without a folder, and loose files in scripts all fail here.
diff -u <(printf '%s\n' "${!tests[@]}" | LC_ALL=C sort) \
  <(cd "$root/scripts" && find . -type f -printf '%h\n' | sed 's|^\./||' | LC_ALL=C sort -u) ||
  fail 'Each folder in scripts needs a line in tests/sandbox.sh and a test that runs it alone'
for folder in "${!tests[@]}"; do
  [[ -f $root/tests/${tests[$folder]} ]] || fail "Missing test for $folder"
  alone=$area/alone
  mkdir "$alone"
  cp -r "$root/scripts/$folder/." "$alone"
  # ShellCheck needs its own hints with a full path. Everything else that leaves the folder is a mistake.
  if grep -rnE '\.\.[/\\]|\$\{?(root|ROOT|SCRIPT_DIR|PSScriptRoot)\}?[/\\]+scripts|Split-Path[^|]*PSScriptRoot|workspace-assets' "$alone" |
      grep -vE '\*/\.\./\*'; then
    fail "scripts/$folder points outside its own folder"
  fi
  for file in "$alone"/*; do
    name=${file##*/}
    case $name in
      *-lib.sh|*-lib.ps1|system.sh|*.psd1|*.py) continue ;;  # Loaded by the scripts beside them
      microsoft.asc|claude-code.asc) continue ;;  # The keys for the packages of Microsoft and Anthropic
      npm-guard.sh) continue ;;  # Answers as npm itself. tests/linux.sh runs it.
      *.sh) help=$(cd / && env -i HOME="$area" PATH="$PATH" bash "$file" --help) || fail "Help of $folder/$name" ;;
      *.ps1) help=$(cd / && env -i HOME="$area" PATH="$PATH" pwsh -NoProfile -NonInteractive -File "$file" -Help) || fail "Help of $folder/$name" ;;
      *) fail "Unexpected file $folder/$name" ;;
    esac
    [[ -n $help ]] || fail "$folder/$name has no help"
  done
  [[ $(find "$alone" -type f | wc -l) == $(find "$root/scripts/$folder" -type f | wc -l) ]] || fail "Help of $folder wrote a file"
  rm -r "$alone"
done
echo "[sandbox][OK] ${#tests[@]} folders in scripts work without anything outside them"
