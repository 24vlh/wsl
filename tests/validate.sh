#!/usr/bin/env bash
# Checks the repository. The tests use temporary folders and made-up commands in place of WSL.
set -euo pipefail
root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
quick=false
case "${1:-}" in
  '') ;;
  --quick) quick=true ;;
  *) echo 'Usage: bash tests/validate.sh [--quick]    --quick skips the tests and only reads the files'; [[ $1 == --help ]]; exit ;;
esac
area=$(mktemp -d)
trap 'rm -rf -- "$area"' EXIT
failures=0
fail() { echo "[validate][FAIL] $*" >&2; failures=$((failures + 1)); }
cd "$root"
for tool in shellcheck pwsh python3; do command -v "$tool" >/dev/null || { fail "Install $tool first"; exit 1; }; done

mapfile -t shell < <(find scripts tests -name '*.sh' | LC_ALL=C sort)
if [[ -f .githooks/pre-commit ]]; then shell+=(.githooks/pre-commit); fi
shellcheck -x -P SCRIPTDIR "${shell[@]}" || fail 'ShellCheck'
for file in "${shell[@]}"; do [[ -x $file ]] || fail "Not executable: $file"; done
for file in scripts/*/*.py tests/*.py; do
  python3 -I -B -c 'import sys; compile(open(sys.argv[1], "rb").read(), sys.argv[1], "exec")' "$file" || fail "Python: $file"
done
# Every PowerShell file, and every PowerShell example in the manual and the README
# shellcheck disable=SC2016 # PowerShell expands its own variables.
pwsh -NoProfile -NonInteractive -Command '
  $failed = $false
  function Test-Code([string]$Name, [string]$Code) {
      $tokens = $errors = $null
      $null = [Management.Automation.Language.Parser]::ParseInput($Code, [ref]$tokens, [ref]$errors)
      foreach ($item in $errors) { [Console]::Error.WriteLine("${Name}: line $($item.Extent.StartLineNumber): $($item.Message)"); $script:failed = $true }
  }
  Get-ChildItem *.ps1, scripts, tests, .github -Recurse -File -Include *.ps1, *.psd1 | ForEach-Object { Test-Code $_ ([IO.File]::ReadAllText($_)) }
  foreach ($page in "README.md", "MANUAL.md") {
      $text = [IO.File]::ReadAllText((Join-Path $PWD $page))
      foreach ($block in [regex]::Matches($text, "(?ms)^``````powershell\n(.*?)^``````")) {
          Test-Code "$page example after line $($text.Substring(0, $block.Index).Split("`n").Count)" $block.Groups[1].Value
      }
  }
  if ($failed) { exit 1 }
' || fail 'PowerShell'

# The file list, the release ZIP and the guide
diff -u <(grep -v '^#' workspace-assets.manifest) \
  <({ printf '%s\n' Guide.html LICENSE MANUAL.md README.md Start.cmd setup.ps1 workspace-assets.manifest; find scripts -type f ! -name setup.json; } | LC_ALL=C sort) ||
  fail 'workspace-assets.manifest does not name the same files as the folders'
# Setup is the same for every system. What differs is in system.sh and system.psd1.
for file in bootstrap-wsl.sh claude-code.asc microsoft.asc npm-guard.sh wsl-setup.ps1 wsl-setup-lib.ps1; do
  for system in ubuntu debian; do cmp "scripts/linux/centos/$file" "scripts/linux/$system/$file" || fail "$file differs in $system"; done
done
# A download that goes silent has to end. curl alone waits for ever.
! silent=$(grep -rnE '\bcurl(\.exe)? .*(--output|-o) ' scripts | grep -vE -- '--speed-limit 1 --speed-time [0-9]+|--max-time [0-9]+') || fail "A download without a limit for a silent connection: $silent"
# The setup and the backup ask WSL with the same lines.
asking() { sed -n '/^# >>> Asking WSL/,/^# <<< Asking WSL/p' "$1"; }
if [[ -z $(asking scripts/recovery/wsl-recovery-lib.ps1) ]] || ! diff <(asking scripts/linux/centos/wsl-setup-lib.ps1) <(asking scripts/recovery/wsl-recovery-lib.ps1); then
  fail 'The part "Asking WSL" differs between the setup and the backup'
fi
python3 -I -B tests/package.py "$area/release.zip" >/dev/null || fail 'The release ZIP'
python3 -I -B tests/guide.py || fail 'The guide'

# No script installs something that starts by itself.
if grep -rniE 'Register-ScheduledTask|schtasks|New-Service|CurrentVersion.Run\b' scripts Start.cmd setup.ps1; then fail 'A task or service'; fi
# File names only. A matching line could hold the secret itself.
if grep -rlE -- '-----BEGIN ([A-Z0-9 ]+ )?PRIVATE KEY-----|A(KIA|SIA)[0-9A-Z]{16}|gh[pousr]_[A-Za-z0-9_]{30,}|github_pat_[[:alnum:]_]{30,}|xox[baprs]-[[:alnum:]-]{10,}' \
    README.md DEFERRED.md CHANGELOG.md SECURITY.md MANUAL.md Guide.html .github scripts tests Start.cmd setup.ps1; then fail 'These files look as if they hold a key or token'; fi
if grep -rniP '/mnt/[a-z]/users/(?!you/)[a-z0-9]' README.md CHANGELOG.md SECURITY.md MANUAL.md Guide.html .github scripts tests Start.cmd setup.ps1; then fail 'A path of one computer'; fi

if ! $quick; then
  # Side by side, because each test works in its own temporary folder.
  mkdir "$area/log"
  for test in tests/*; do
    name=${test##*/}
    case $name in
      validate.sh|guide.py|package.py) continue ;;
      *.sh) run=(bash) ;;
      *.py) run=(python3 -I -B) ;;
      *.ps1) run=(pwsh -NoProfile -NonInteractive -File) ;;
    esac
    { "${run[@]}" "$test" > "$area/log/$name" 2>&1 || touch "$area/log/$name.failed"; } &
  done
  wait
  for log in "$area"/log/*.failed; do
    [[ -e $log ]] || continue
    cat "${log%.failed}" >&2
    fail "tests/$(basename -- "$log" .failed)"
  done
  grep -h 'OK\]' "$area"/log/* || true
fi
(( failures == 0 )) || { echo "[validate][FAIL] $failures checks failed" >&2; exit 1; }
if $quick; then echo '[validate][OK] The files are in order. The tests were not run.'; else echo '[validate][OK] All checks and tests passed'; fi
