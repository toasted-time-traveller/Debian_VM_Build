#!/usr/bin/env bash
# Mocks only. Never pulls a container, installs packages or changes host settings.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
fixture="$(mktemp -d)"
trap 'rm -r -- "$fixture"' EXIT
source "$ROOT/engine/kali-container.sh"
DRY_RUN=1
HOME="$fixture"
say() { :; }
run() { printf '%s\n' "$*" >> "$fixture/commands"; }
install_kali_menu_from_container() { printf 'menu preview\n' >> "$fixture/commands"; }
setup_kali_default
grep -Fq kali-linux-default "$fixture/commands"
grep -Fq 'docker.io/kalilinux/kali-rolling:latest' "$fixture/commands"
grep -Fq 'menu preview' "$fixture/commands"

DRY_RUN=0
FAILED=0
fail() { FAILED=$((FAILED+1)); }
df() { printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nmock 10000000 9000000 1000000 90%% /\n'; }
install_packages() { echo 'Unexpected install on insufficient disk' >&2; exit 1; }
setup_kali_default
((FAILED == 1))
echo '[PASS] Kali default mocked plan and insufficient disk preflight'
# Assert the fallback flags are passed to both metadata and package operations.
in_kali() { printf '%s\n' "$*" >> "$fixture/apt-args"; }
kali_apt update
kali_apt_ipv4 install -y example-package
sed -n '1p' "$fixture/apt-args" | grep -Fq 'Acquire::Retries=5'
sed -n '2p' "$fixture/apt-args" | grep -Fq 'Acquire::ForceIPv4=true install -y example-package'
echo '[PASS] APT retries and IPv4 fallback arguments'
