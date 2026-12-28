# shellcheck shell=bash
# sourced from workstation.sh — ARTEX platform support (V9).
# All Docker/ARTEX logic lives in assets/artex/artex-ctl, which is installed to
# ~/.local/bin and is also the tool you use afterwards (update, verify, logs).
# This file only prepares the host (Docker engine, files, config) and calls it.
#
# Environment overrides read at install time (all optional):
#   WSM_ARTEX_DIR           checkout location        (default ~/Security-Research/Frameworks/ARTEX)
#   WSM_ARTEX_REF           pin a branch/tag/commit  (default: upstream default branch; `artex-ctl update` is then refused)
#   WSM_ARTEX_GHIDRA        1|0  Ghidra sidecar overlay (amd64 only)             default 1
#   WSM_ARTEX_WORKER_EXT    1|0  extended worker image (nuclei, httpx, zip ...)  default 1
#   WSM_ARTEX_SHARED_BROWSER 1|0 opt-in shared browser for all agents            default 1
#   WSM_ARTEX_MCP_REA       1|0  REA reverse-engineering MCP server (large)      default 1
#   WSM_ARTEX_SKILLS        ready|all  which built-in skills to enable            default ready
#   WSM_ARTEX_REF_TEMPLATE  1|0  install the CVE/NVD/Exploit-DB task template     default 1
#   WSM_ARTEX_DOCKER_GROUP  1 adds you to the docker group (ROOT-EQUIVALENT; default 0)
readonly ARTEX_MIN_FREE_KIB=$((20 * 1024 * 1024))

artex_option() { # name default -> validated 0|1 value
  local value="${!1:-$2}"
  [[ $value == 0 || $value == 1 ]] || { echo "$1 must be 0 or 1" >&2; return 2; }
  printf '%s' "$value"
}

artex_write_config() {
  local dir ref skills ghidra ext browser rea reft cfg="$HOME/.config/artex-ctl/config"
  dir="${WSM_ARTEX_DIR:-$HOME/Security-Research/Frameworks/ARTEX}"
  ref="${WSM_ARTEX_REF:-}"; skills="${WSM_ARTEX_SKILLS:-ready}"
  [[ $dir == /* && $dir != *$'\n'* && $dir != *..* && $dir =~ ^[A-Za-z0-9._/-]+$ ]] || { fail "WSM_ARTEX_DIR must be a plain absolute path (letters, digits . _ - /): $dir"; return 1; }
  [[ -z $ref || $ref =~ ^[A-Za-z0-9._/-]+$ ]] || { fail "WSM_ARTEX_REF has unsafe characters"; return 1; }
  [[ $skills == ready || $skills == all ]] || { fail 'WSM_ARTEX_SKILLS must be ready or all'; return 1; }
  ghidra="$(artex_option WSM_ARTEX_GHIDRA 1)" && ext="$(artex_option WSM_ARTEX_WORKER_EXT 1)" &&
    browser="$(artex_option WSM_ARTEX_SHARED_BROWSER 1)" && rea="$(artex_option WSM_ARTEX_MCP_REA 1)" &&
    reft="$(artex_option WSM_ARTEX_REF_TEMPLATE 1)" || { fail 'Invalid WSM_ARTEX_* option'; return 1; }
  # Keep the user's own edits on a re-run unless they explicitly set WSM_ARTEX_* now.
  local override=0 name
  for name in DIR REF GHIDRA WORKER_EXT SHARED_BROWSER MCP_REA SKILLS REF_TEMPLATE; do [[ -v WSM_ARTEX_$name ]] && override=1; done
  if [[ -f $cfg ]] && ((!override)); then
    skip "Unchanged: $cfg (no WSM_ARTEX_* overrides given)"; return 0
  fi
  put "$cfg" 600 <<EOF
# Written by the Workstation Manager artex module. Read by artex-ctl.
ARTEX_DIR=$dir
ARTEX_REF=$ref
GHIDRA=$ghidra
WORKER_EXT=$ext
SHARED_BROWSER=$browser
MCP_REA=$rea
SKILLS=$skills
REF_TEMPLATE=$reft
# Reference sites the task template allows (space separated). Uncomment to change; default in artex-ctl.
# REF_DOMAINS=cve.mitre.org nvd.nist.gov exploit-db.com raw.githubusercontent.com
ASSETS_DIR=$HOME/.local/share/artex-ctl
EOF
}

artex_install_files() {
  local src="$ENGINE_DIR/assets/artex"
  put "$HOME/.local/bin/artex-ctl" 755 < "$src/artex-ctl"
  put "$HOME/.local/bin/artex-allow-reference-domains" 755 < "$src/artex-allow-reference-domains"
  put "$HOME/.local/share/artex-ctl/Dockerfile.worker-ext" 644 < "$src/Dockerfile.worker-ext"
  artex_write_config || return 1
  put "$HOME/.local/share/applications/artex.desktop" 644 <<'EOF'
[Desktop Entry]
Type=Application
Name=ARTEX
Comment=Open the self-hosted ARTEX console (http://127.0.0.1:8787)
Exec=xdg-open http://127.0.0.1:8787
Icon=utilities-terminal
Categories=Development;Security;
Terminal=false
EOF
}

# Docker from Debian's own archive (no third-party apt source, no `curl | sh`).
# Compose v2 and buildx package names differ between Debian/Ubuntu generations,
# so take the first candidate that exists — the same approach ARTEX's own
# install.sh uses for distros get.docker.com does not cover.
artex_install_docker() {
  local compose_pkg='' buildx_pkg='' pkg
  install_packages ca-certificates curl git iptables docker.io
  # Debian 13 split the `docker` client out of docker.io into docker-cli, which docker.io and
  # docker-compose only *recommend*. The engine installs with --no-install-recommends, so ask for it.
  # Without it the Compose/buildx CLI plugins exist but there is no `docker` command to load them.
  if package_candidate docker-cli || { ((!DRY_RUN)) && dpkg-query -W -f='${Status}' docker-cli 2>/dev/null | grep -qx 'install ok installed'; }; then
    install_packages docker-cli
  elif ((!DRY_RUN)) && ! command -v docker >/dev/null 2>&1; then
    fail 'No docker client: docker-cli is not available from APT and docker.io did not provide /usr/bin/docker.'; return 1
  fi
  for pkg in docker-compose-plugin docker-compose-v2 docker-compose; do
    if package_candidate "$pkg" || { ((!DRY_RUN)) && dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -qx 'install ok installed'; }; then compose_pkg="$pkg"; break; fi
  done
  for pkg in docker-buildx-plugin docker-buildx; do
    if package_candidate "$pkg" || { ((!DRY_RUN)) && dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -qx 'install ok installed'; }; then buildx_pkg="$pkg"; break; fi
  done
  if [[ -z $compose_pkg ]]; then
    if ((DRY_RUN)); then say 'Would install a Docker Compose v2 package (none visible in the current APT cache)'
    else fail 'No Docker Compose v2 package is available from APT (tried docker-compose-plugin, docker-compose-v2, docker-compose).'; return 1; fi
  else install_packages "$compose_pkg"; fi
  if [[ -z $buildx_pkg ]]; then
    if ((DRY_RUN)); then say 'Would install a Docker buildx package (none visible in the current APT cache)'
    else fail 'No Docker buildx package is available from APT (tried docker-buildx-plugin, docker-buildx); ARTEX images need BuildKit.'; return 1; fi
  else install_packages "$buildx_pkg"; fi
  if ((DRY_RUN)); then say 'Would enable and start docker.service'; return 0; fi
  sudo_run systemctl enable --now docker || { fail 'Could not start docker.service'; return 1; }
  command -v docker >/dev/null 2>&1 || { fail "No 'docker' command after installing docker.io/docker-cli (check: dpkg -L docker-cli | grep bin/docker)"; return 1; }
  if ! sudo_run docker info >/dev/null 2>&1; then fail "The Docker daemon is not answering (check: sudo systemctl status docker; sudo journalctl -u docker -n 50)"; return 1; fi
  if ! sudo_run docker compose version >/dev/null 2>&1; then fail "'docker compose' is not available after installing ${compose_pkg:-compose}"; return 1; fi
  if ! sudo_run docker buildx version >/dev/null 2>&1; then fail "'docker buildx' is not available after installing ${buildx_pkg:-buildx}"; return 1; fi
  if [[ ${WSM_ARTEX_DOCKER_GROUP:-0} == 1 ]]; then
    sudo_run usermod -aG docker "$(id -un)" || fail 'Could not add the user to the docker group'
    manual 'You were added to the docker group at your request. That is ROOT-EQUIVALENT on this machine. Log out/in for it to apply.'
  else
    manual 'Docker is used through sudo (no docker-group membership, no passwordless root). artex-ctl prompts for your sudo password when needed.'
  fi
}

artex_preflight() {
  local free mem
  free="$(df -Pk /var/lib 2>/dev/null | awk 'NR==2 {print $4}')"
  if [[ $free =~ ^[0-9]+$ ]] && ((free < ARTEX_MIN_FREE_KIB)); then
    fail "ARTEX image builds need about 20 GiB free under /var/lib (have $((free / 1048576)) GiB). Expand the VM disk and rerun the artex module."
    return 1
  fi
  mem="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null || true)"
  if [[ $mem =~ ^[0-9]+$ ]] && ((mem < 7340032)); then
    warn "Only $((mem / 1048576)) GiB RAM: ARTEX tasks (2 GiB workers) and the Ghidra sidecar (4 GiB limit) want 8 GiB or more."
    manual 'Low RAM for ARTEX: give the VM 8 GiB+ or set WSM_ARTEX_GHIDRA=0.'
  fi
}

artex_module() {
  local ctl="$HOME/.local/bin/artex-ctl"
  if ((!ALLOW_EXTERNAL)); then
    manual 'ARTEX needs GitHub and container registries; module skipped because --no-external is set.'; return 0
  fi
  if ((DRY_RUN)); then
    say 'Would: install Docker (docker.io + compose + buildx) from Debian, enable docker.service'
    say 'Would: install artex-ctl + artex-allow-reference-domains + worker-image Dockerfile + config under your home'
    say 'Would: artex-ctl install  (clone BaaRai/ARTEX, build 4 images + extended worker (~30 min: nuclei, httpx, gobuster, hydra, hashcat, impacket ...) + REA MCP, enable Ghidra overlay, shared browser, start, provision skills/MCP for all agents, install the CVE/Exploit-DB task template, verify)'
    artex_install_docker; artex_install_files; return 0
  fi
  artex_preflight || return 0
  artex_install_docker || return 0
  artex_install_files || return 0
  say 'Running artex-ctl install (long: builds several container images)'
  if "$ctl" install; then
    SUCCESS=$((SUCCESS+1)); record INSTALLED artex-stack artex-ctl
  else
    fail "artex-ctl install did not finish cleanly; fix the cause and rerun '$ctl install' (it resumes safely)"
  fi
  manual 'ARTEX first visit: open http://127.0.0.1:8787, run `artex-ctl setup-token` in a terminal for the one-time token, then set your LLM provider/key in the UI.'
  manual 'ARTEX agents get network access only through an operator-approved Task Scope (by design); skills/MCP/browser are provisioned, authorisation is not bypassed.'
}
