#!/usr/bin/env bash
# Shared by the scripts in this folder. Load it, don't run it.
# Finds out which Linux this is and installs packages with its own package manager.

# Sets SYSTEM to centos, ubuntu or debian. Prints the reason and fails for anything else.
tooling_system() {
  local id version
  grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null || { echo 'Run this inside WSL.' >&2; return 1; }
  # shellcheck disable=SC1091
  read -r id version < <(. /etc/os-release && printf '%s %s\n' "${ID:-unknown}" "${VERSION_ID:-0}")
  case "$id:${version%%.*}" in
    centos:1[0-9]|ubuntu:2[4-9]|debian:1[3-9]) SYSTEM=$id ;;
    *) echo "Supported here: CentOS Stream 10, Ubuntu 24.04 and Debian 13 or newer. Found $id $version." >&2; return 1 ;;
  esac
}

# It asks nothing, so it gets no input. With a terminal as its input, apt reads that terminal. The sudo of Ubuntu 26.04
# (sudo-rs 0.2.13) can then leave it stopped for good if a pipe or another program reads the output.
tooling_install() {
  if [[ $SYSTEM == centos ]]; then
    dnf install -y "$@"
  else
    apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
  fi
} </dev/null
