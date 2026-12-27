#!/usr/bin/env bash
# Copies scripts/tooling alone into an empty folder and checks it there.
# Extracted functions call the local stand-ins and read their variables.
# shellcheck disable=SC2317,SC2329
set -euo pipefail
area=$(mktemp -d)
trap 'rm -rf -- "$area"' EXIT
cp -r "$(dirname -- "$0")/../scripts/tooling" "$area/tooling"
tools=$area/tooling
# A made-up kernel and system, so the test gives the same answer on every Linux, also outside WSL.
sed -i "s|/etc/os-release|$area/os-release|; s|/proc/sys/kernel/osrelease|$area/kernel|" "$tools"/*.sh
echo '6.6-microsoft-standard-WSL2' > "$area/kernel"
printf 'ID=centos\nVERSION_ID="10"\n' > "$area/os-release"
export HOME=$area
cd "$area"
reject() {
  local error=$1
  shift
  if "$@" > "$area/result" 2>&1 || ! grep -Fq -- "$error" "$area/result"; then
    cat "$area/result" >&2
    echo "Expected refusal: $error" >&2
    exit 1
  fi
}
for tool in wsl-test-tooling wsl-android-sdk codex-wsl-doctor; do
  bash "$tools/$tool.sh" --help >/dev/null
  reject 'single operation' bash "$tools/$tool.sh" --status --verify
done
reject 'not both' bash "$tools/codex-sandbox-prereqs.sh" --install --verify
bash "$tools/wsl-android-sdk.sh" --dry-run --sdk-root="$area/sdk" >/dev/null
mkdir "$area/real"
ln -s "$area/real" "$area/linked"
reject 'canonical SDK path' bash "$tools/wsl-android-sdk.sh" --dry-run --sdk-root="$area/linked/sdk"
reject 'canonical SDK path' bash "$tools/wsl-android-sdk.sh" --dry-run --sdk-root=/opt//
reject 'not a Windows mount' bash "$tools/wsl-android-sdk.sh" --dry-run --sdk-root=/mnt/c/sdk
bash "$tools/wsl-test-tooling.sh" --dry-run --project-dir="$area" >/dev/null
reject 'Project directory not found' bash "$tools/wsl-test-tooling.sh" --dry-run --project-dir="$area/missing"

# Each system gets its own packages through its own package manager. Others are refused.
packages() {
  printf 'ID=%s\nVERSION_ID="%s"\n' "$1" "$2" > "$area/os-release"
  bash "$tools/wsl-test-tooling.sh" --dry-run | grep '^system_packages:'
}
packages centos 10 | grep -Fq ' chromium alsa-lib '
packages ubuntu 26.04 | grep -Fq ' google-chrome-stable libasound2t64 '
packages debian 13 | grep -Fq ' chromium libasound2t64 '
for old in 'centos 9' 'ubuntu 22.04' 'debian 12' 'fedora 43'; do
  # shellcheck disable=SC2086
  if packages $old 2>"$area/result"; then exit 1; fi
  grep -Fq 'Supported here' "$area/result"
done
installs() {
  # shellcheck source=/dev/null
  source "$tools/tooling-lib.sh"
  dnf() { echo "dnf $*"; cat; }
  apt-get() { echo "apt-get $*"; cat; }
  # What the caller has as its input, a terminal for example, never reaches the package manager.
  SYSTEM=$1 tooling_install one two <<< 'input of the caller' | tr '\n' ';'
}
[[ $(installs centos) == 'dnf install -y one two;' ]]
[[ $(installs debian) == 'apt-get update;apt-get install -y one two;' ]]
# Install the browser packages as --install does, in a shell that stops at the first failure.
{
  sed -n '/^browser_packages() {/,/^}/p; /^install_system_prereqs() {/,/^}/p' "$tools/wsl-test-tooling.sh"
  cat <<'STUBS'
set -euo pipefail
SYSTEM=$1 known=$2
is_root() { :; }
log() { :; }
apt-cache() { [[ $known == yes ]]; }
curl() { echo "download ${*: -1}"; }
tooling_install() { printf 'install'; printf ' [%s]' "$@"; echo; }
install_system_prereqs
STUBS
} > "$area/install.sh"
browser() {
  bash "$area/install.sh" "$1" "$2" > "$area/result" || { cat "$area/result"; echo "The browser step stopped on $1" >&2; exit 1; }
  shift 2
  for line; do grep -Fq -- "$line" "$area/result" || { cat "$area/result"; echo "Missing: $line" >&2; exit 1; }; done
}
browser centos no 'install [epel-release]' 'install [chromium] [alsa-lib] ' ' [fontconfig]' 'install [xorg-x11-server-Xvfb]'
browser debian no 'install [chromium] [libasound2t64] ' ' [fontconfig]' 'install [xvfb]'
browser ubuntu yes 'install [google-chrome-stable] [libasound2t64] '
browser ubuntu no 'download https://dl.google.com/linux/direct/google-chrome-stable_current_amd64.deb' \
  'install [/var/cache/apt/archives/google-chrome-stable_current_amd64.deb] [libasound2t64] '
echo '6.6-generic' > "$area/kernel"
reject 'Run this inside WSL' bash "$tools/wsl-test-tooling.sh" --dry-run
echo '6.6-microsoft-standard-WSL2' > "$area/kernel"

# Publish the browser setting without an installation.
(
  die() { echo "$*" >&2; exit 1; }
  log() { :; }
  # shellcheck disable=SC1090
  source <(sed -n '/^configure_browser_profile() {/,/^}/p' "$tools/wsl-test-tooling.sh")
  PROFILE_FILE="$area/profile"
  resolve_chromium_cmd() { echo /bin/true; }
  configure_browser_profile
  grep -Fxq 'export CHROME_BIN=/bin/true' "$PROFILE_FILE"
  ln -s "$PROFILE_FILE" "$area/profile-link"
  if ( PROFILE_FILE="$area/profile-link"; configure_browser_profile ) 2>/dev/null; then exit 1; fi
)
# The pnpm store belongs on Linux and outside the project.
(
  die() { echo "$*" >&2; exit 1; }
  log() { :; }
  # shellcheck disable=SC1090
  source <(sed -n '/^verify_pnpm_store() {/,/^}/p' "$tools/wsl-test-tooling.sh")
  store=$area/store PROJECT_DIR=$area/project
  pnpm() { echo "$store"; }
  mkdir "$store"
  verify_pnpm_store
  store=/mnt/c/store
  if ( verify_pnpm_store ) 2>/dev/null; then exit 1; fi
  store=$PROJECT_DIR/.pnpm-store
  if ( verify_pnpm_store ) 2>/dev/null; then exit 1; fi
)
# Exercise the exact ADB launcher publication and recognition code in a
# disposable bin directory. The fixtures do not need root or an Android SDK.
test_adb_launcher() {
  die() { echo "$*" >&2; exit 1; }
  local box=$area/adb
  mkdir -p "$box/bin" "$box/sdk/platform-tools"
  local ANDROID_SDK_ROOT=$box/sdk
  # Simulate root ownership only. Keep the actual file modes and link counts.
  stat() { command stat "$@" | sed "s/^$(id -u):/0:/"; }
  # shellcheck disable=SC1090
  source <(sed -n '/^render_adb_wrapper() {/,/^configure_tool_links() {/ {
    /^configure_tool_links() {/d
    s|/usr/local/bin/|'"$box"'/bin/|g
    p
  }' "$tools/wsl-android-sdk.sh")
  adb=$box/bin/adb
  [[ $(adb_launcher_status "$adb") == missing ]]
  install_adb_wrapper
  [[ $(adb_launcher_status "$adb") == current ]]
  [[ $(sed -n '2p' "$adb") == '# Managed by wsl-android-sdk' ]]
  printf '%s\n' '#!/usr/bin/env bash' 'printf "%s\n" "$@"' > "$box/sdk/platform-tools/adb"
  chmod 755 "$box/sdk/platform-tools/adb"
  [[ $(ANDROID_ADB_BACKEND=linux "$adb" 'two words' version) == $'two words\nversion' ]]
  cp "$adb" "$box/original"
  [[ $(ANDROID_SDK_ROOT="$box/other" adb_launcher_status "$adb") == unmanaged ]]
  echo '# local edit' >> "$adb"
  [[ $(adb_launcher_status "$adb") == unmanaged ]]
  install_adb_wrapper
  install_adb_wrapper
  cmp "$box/original" "$adb"
  [[ $(adb_launcher_status "$adb") == current ]]
  ln "$adb" "$box/alias"
  [[ $(adb_launcher_status "$adb") == unmanaged ]]
  unlink "$box/alias"
  chmod 777 "$adb"
  [[ $(adb_launcher_status "$adb") == unmanaged ]]
  chmod 755 "$adb"
  ln -s "$adb" "$box/link"
  [[ $(adb_launcher_status "$box/link") == unmanaged ]]
  echo '# local edit' >> "$adb"
  [[ $(adb_launcher_status "$adb") == unmanaged ]]
  grep -Fxq '# local edit' "$adb"
}
(test_adb_launcher)

# Test the conditional download path even when a failed unzip left a runnable file.
(
  # shellcheck disable=SC1090
  source <(sed -n '/^download_cmdline_tools() {/,/^}/p' "$tools/wsl-android-sdk.sh")
  die() { echo "$*" >&2; exit 1; }
  log() { :; }
  export ANDROID_SDK_ROOT=$area/sdk
  export ANDROID_CMDLINE_TOOLS_ZIP_SHA256 ANDROID_CMDLINE_TOOLS_SHA1
  export TMPDIR=$area
  curl() { : > commandlinetools.zip; }
  unzip() { mkdir -p cmdline-tools/bin; touch cmdline-tools/bin/sdkmanager; chmod +x cmdline-tools/bin/sdkmanager; return 1; }
  ANDROID_CMDLINE_TOOLS_ZIP_SHA256=$(sha256sum /dev/null | awk '{print $1}')
  ANDROID_CMDLINE_TOOLS_SHA1=$(sha1sum /dev/null | awk '{print $1}')
  if ( download_cmdline_tools ) 2>"$area/unzip"; then exit 1; fi
  grep -Fq 'install failed' "$area/unzip"
  [[ ! -e $area/sdk/cmdline-tools/latest ]]
)
(
  export PATH="$area:/usr/bin:/bin"
  cat > "$area/codex" <<'STUB'
#!/usr/bin/env bash
case "$1" in
  --version) echo 'codex-cli 1.0.0' ;;
  doctor) [[ -z ${nobody:-} ]] || { echo 'no Codex credentials were found'; exit 1; } ;;
  *) exit 99 ;;
esac
STUB
  cat > "$area/bwrap" <<'STUB'
#!/usr/bin/env bash
if [[ $1 == --version ]]; then echo 'bubblewrap 0.10.0'; exit 0; fi
[[ $* == *--unshare-user* && $* == *'/bin/true' && -z ${broken:-} ]]
STUB
  chmod +x "$area/codex" "$area/bwrap"
  bash "$tools/codex-wsl-doctor.sh" --verify >/dev/null
  broken=1 reject 'sandbox smoke failed' bash "$tools/codex-wsl-doctor.sh" --verify
  # Without an account Codex ends with an error. The sandbox has its result all the same.
  if nobody=1 bash "$tools/codex-wsl-doctor.sh" --verify >"$area/said"; then exit 1; fi
  grep -q 'bwrap_smoke *passed' "$area/said" && grep -q 'no Codex credentials' "$area/said"
)
echo '[fixtures][OK] scripts/tooling alone: packages per system, SDK extraction, ADB launcher, browser setting and sandbox errors'
