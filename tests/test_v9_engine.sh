#!/usr/bin/env bash
# Function-level tests of the V9 engine pieces with the engine's helpers stubbed.
# Nothing is installed, no sudo, no Docker, no desktop session.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
fix="$(mktemp -d)"; trap 'rm -rf -- "$fix"' EXIT
export HOME="$fix/home"; mkdir -p "$HOME"
ENGINE_DIR="$ROOT/engine"; DRY_RUN=0; ALLOW_EXTERNAL=1; DARK_MODE=0; TARGET_DESKTOP=xfce
CALLS="$fix/calls"; : > "$CALLS"
source "$ROOT/engine/artex.sh"; source "$ROOT/engine/vm-integration.sh"; source "$ROOT/engine/desktop-prefs.sh"
FAILED=0; SUCCESS=0
say() { :; }; warn() { :; }; skip() { echo "skip $*" >> "$CALLS"; }
manual() { echo "manual $*" >> "$CALLS"; }
fail() { FAILED=$((FAILED+1)); echo "fail $*" >> "$CALLS"; }
record() { :; }; backup() { :; }
install_packages() { echo "pkg $*" >> "$CALLS"; }
xfset() { echo "xfset $*" >> "$CALLS"; }
ini_set() { echo "ini $*" >> "$CALLS"; }
put() { local dest="$1" mode="$2"; mkdir -p "$(dirname "$dest")"; cat > "$dest"; chmod "$mode" "$dest"; echo "put $dest" >> "$CALLS"; }
sudo_run() { echo "sudo $*" >> "$CALLS"; }
package_candidate() { return 1; }
run() { echo "run $*" >> "$CALLS"; }
die() { echo "[FAIL] $*" >&2; exit 1; }
calls_have() { grep -Eq -- "$1" "$CALLS"; }
reset() { : > "$CALLS"; FAILED=0; }

# --- artex config -----------------------------------------------------------
reset; (unset WSM_ARTEX_DIR; artex_write_config)
cfg="$HOME/.config/artex-ctl/config"
grep -qx "ARTEX_DIR=$HOME/Security-Research/Frameworks/ARTEX" "$cfg" || die 'default ARTEX_DIR'
for k in GHIDRA WORKER_EXT SHARED_BROWSER MCP_REA REF_TEMPLATE; do grep -qx "$k=1" "$cfg" || die "default $k"; done
[[ $(stat -c %a "$cfg") == 600 ]] || die 'config mode'
echo 'SKILLS=all' >> "$cfg"                        # user edit
reset; artex_write_config
grep -qx 'SKILLS=all' "$cfg" || die 'user edits must survive a rerun without overrides'
reset; WSM_ARTEX_GHIDRA=0 artex_write_config
grep -qx 'GHIDRA=0' "$cfg" || die 'explicit override must rewrite'
reset; WSM_ARTEX_DIR='/tmp/a b;rm' artex_write_config || true
((FAILED == 1)) || die 'unsafe WSM_ARTEX_DIR accepted'
reset; WSM_ARTEX_GHIDRA=maybe artex_write_config || true
((FAILED >= 1)) || die 'non-boolean option accepted'
reset; WSM_ARTEX_REF_TEMPLATE=0 artex_write_config
grep -qx 'REF_TEMPLATE=0' "$cfg" || die 'WSM_ARTEX_REF_TEMPLATE=0 not written'
reset; WSM_ARTEX_REF_TEMPLATE=yes artex_write_config || true
((FAILED >= 1)) || die 'non-boolean WSM_ARTEX_REF_TEMPLATE accepted'
echo '[PASS] artex config: defaults, user edits preserved, overrides applied, unsafe values refused'

# --- artex files ------------------------------------------------------------
reset; rm -rf "$HOME/.local"; artex_install_files
cmp -s "$HOME/.local/bin/artex-ctl" "$ROOT/engine/assets/artex/artex-ctl" || die 'artex-ctl differs from asset'
[[ -x $HOME/.local/bin/artex-ctl ]] || die 'artex-ctl not executable'
cmp -s "$HOME/.local/bin/artex-allow-reference-domains" "$ROOT/engine/assets/artex/artex-allow-reference-domains" || die 'allow-reference-domains differs from asset'
[[ -x $HOME/.local/bin/artex-allow-reference-domains ]] || die 'artex-allow-reference-domains not executable'
cmp -s "$HOME/.local/share/artex-ctl/Dockerfile.worker-ext" "$ROOT/engine/assets/artex/Dockerfile.worker-ext" || die 'Dockerfile differs'
grep -q 'Exec=xdg-open http://127.0.0.1:8787' "$HOME/.local/share/applications/artex.desktop" || die 'launcher'
grep -q 'zip unzip' "$ROOT/engine/assets/artex/Dockerfile.worker-ext" || die 'worker image must add zip/unzip'
echo '[PASS] artex files installed byte-identical, executable'

# --- module gating ----------------------------------------------------------
reset; ALLOW_EXTERNAL=0 artex_module
calls_have '^manual ARTEX needs GitHub' && ! calls_have '^(pkg|sudo)' || die 'artex ran without external sources'
reset; WSM_FORCE_VM=0 vm_module >/dev/null 2>&1 || true; calls_have 'Not running in a virtual machine' || die 'vm module ran on bare metal'
echo '[PASS] artex needs external sources; vm module is a no-op outside a VM'

# --- docker install planning (compose/buildx package discovery) -------------
reset; DRY_RUN=1; artex_install_docker; DRY_RUN=0
calls_have '^pkg ca-certificates curl git iptables docker.io' || die 'docker.io not requested from Debian'
! calls_have 'get.docker.com|download.docker.com' || die 'third-party docker source used'
reset; package_candidate() { [[ $1 == docker-compose || $1 == docker-buildx ]]; }
DRY_RUN=1 artex_install_docker; calls_have '^pkg docker-compose$' && calls_have '^pkg docker-buildx$' || die 'compose/buildx fallback names not used'
# Regression (live failure 2026-12-28): Debian 13 ships the `docker` client in docker-cli, which
# docker.io/docker-compose only Recommend; with --no-install-recommends nothing installed it.
reset; package_candidate() { [[ $1 == docker-cli || $1 == docker-compose || $1 == docker-buildx ]]; }
DRY_RUN=1 artex_install_docker; DRY_RUN=0
calls_have '^pkg docker-cli$' || die 'docker-cli (the docker client) is never requested'
reset; package_candidate() { [[ $1 == docker-compose || $1 == docker-buildx ]]; }
nb=$(mktemp -d); ln -s "$(command -v grep)" "$nb/grep"; ( PATH=$nb; DRY_RUN=0; artex_install_docker ) || true; rm -rf "$nb"
calls_have 'No docker client' || die 'missing docker client not diagnosed'
echo '[PASS] docker comes from Debian packages; docker-cli requested (live-failure regression); compose/buildx name fallbacks'

# --- dark mode: opt-in only --------------------------------------------------
reset; DARK_MODE=0 desktop_dark_mode
! calls_have '^(xfset|ini|put|pkg)' || die 'default run touched appearance'
reset; DARK_MODE=1
printf 'export FOO=bar\n' > "$HOME/.xsessionrc"
desktop_dark_mode; desktop_dark_mode
calls_have '^xfset xsettings /Net/ThemeName string Greybird-dark' && calls_have '^xfset xfwm4 /general/theme string Greybird-dark' || die 'dark mode did not set XFCE theme'
calls_have '^ini .*gtk-3.0/settings.ini Settings gtk-application-prefer-dark-theme 1' || die 'gtk3 prefer-dark'
[[ $(grep -c 'BEGIN WORKSTATION DARK MODE' "$HOME/.xsessionrc") == 1 ]] || die 'xsessionrc block duplicated'
grep -qx 'export FOO=bar' "$HOME/.xsessionrc" || die 'user .xsessionrc content lost'
grep -qx 'export QT_QPA_PLATFORMTHEME=gtk3' "$HOME/.xsessionrc" || die 'qt platform theme'
! calls_have 'wallpaper|icon-theme|IconTheme|last-image' || die 'dark mode touched wallpaper/icons'
echo '[PASS] dark mode: no-op by default; opt-in sets GTK/xfwm4/Qt only, idempotent, preserves .xsessionrc'
echo 'STUBBED: package installs, sudo, xfconf and the desktop session were simulated.'
