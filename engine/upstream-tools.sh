#!/usr/bin/env bash
# Upstream fallbacks for security tools that Debian 13 does not package.
# Sourced from workstation.sh. Order of preference, per tool:
#   1. official Debian package (handled by install_packages before this runs)
#   2. verified upstream release (SHA-256 published by the project; fail closed)
#   3. an explicit explanation in the installation results (never a silent skip,
#      never curl|sh, never an unverified download)
# Nothing here touches APT sources; Kali repositories are never added.

UPSTREAM_HELPER="${ENGINE_DIR:-$(dirname "${BASH_SOURCE[0]}")}/assets/github-release.py"

upstream_wanted() {  # name -> 0 when a fallback is needed and allowed
  local pkg="$1"
  if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -qx 'install ok installed'; then return 1; fi
  if package_candidate "$pkg"; then return 1; fi  # Debian provides it; install_packages handles it
  if ((!ALLOW_EXTERNAL)); then
    manual "$pkg is not packaged in Debian 13 and external sources are disabled (--no-external); not installed."
    return 1
  fi
  return 0
}

# fetch_release OWNER/REPO ASSET_REGEX -> sets REL_FILE REL_TAG (verified), returns 1 with a reason otherwise
fetch_release() {
  local repo="$1" regex="$2" info
  REL_FILE=''; REL_TAG=''
  REL_TMP=$(mktemp -d "${TMPDIR:-/tmp}/ws-upstream.XXXXXXXX") || return 1
  if ! info=$(python3 "$UPSTREAM_HELPER" fetch --repo "$repo" --asset-regex "$regex" --dest "$REL_TMP" 2>"$REL_TMP/err"); then
    REL_ERR=$(tr '\n' ' ' < "$REL_TMP/err")
    return 1
  fi
  REL_FILE=$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["path"])' <<< "$info")
  REL_TAG=$(python3 -c 'import json,sys; print(json.loads(sys.stdin.read())["tag"])' <<< "$info")
}

install_upstream_archive() {  # pkg repo regex opt-name binary-relative-path link-name
  local pkg="$1" repo="$2" regex="$3" opt="$4" binpath="$5" link="$6" stage
  upstream_wanted "$pkg" || return 0
  if ((DRY_RUN)); then say "Would fetch $repo release asset /$regex/, verify SHA-256, install to /opt/$opt"; return 0; fi
  if [[ -x /usr/local/bin/$link ]]; then skip "Already installed: $link"; return 0; fi
  need_sudo || return 1
  if ! fetch_release "$repo" "$regex"; then
    manual "$pkg: not in Debian 13 and no verifiable upstream release ($repo): ${REL_ERR:-unknown}. Not installed."
    rm -rf "$REL_TMP"; return 0
  fi
  stage="$REL_TMP/extract"
  if ! python3 "$UPSTREAM_HELPER" extract "$REL_FILE" "$stage"; then
    fail "$pkg: archive from $repo $REL_TAG failed safe extraction; not installed"; rm -rf "$REL_TMP"; return 0
  fi
  local top; top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -1); [[ -n $top && $(find "$stage" -mindepth 1 -maxdepth 1 | wc -l) == 1 ]] || top="$stage"
  if [[ ! -e $top/$binpath ]]; then fail "$pkg: $binpath missing in $repo $REL_TAG"; rm -rf "$REL_TMP"; return 0; fi
  sudo_run install -d -m 0755 "/opt/$opt-$REL_TAG" && sudo_run cp -a "$top/." "/opt/$opt-$REL_TAG/" \
    && sudo_run chown -R root:root "/opt/$opt-$REL_TAG" \
    && sudo_run ln -sfn "/opt/$opt-$REL_TAG/$binpath" "/usr/local/bin/$link" || { fail "$pkg: installation into /opt failed"; rm -rf "$REL_TMP"; return 0; }
  SUCCESS=$((SUCCESS+1)); record INSTALLED "$pkg" "upstream:$repo@$REL_TAG (sha256 verified)"
  rm -rf "$REL_TMP"
}

install_upstream_deb() {  # pkg repo regex
  local pkg="$1" repo="$2" regex="$3"
  upstream_wanted "$pkg" || return 0
  if ((DRY_RUN)); then say "Would fetch $repo .deb /$regex/, verify SHA-256, install with APT (dependency-checked)"; return 0; fi
  need_sudo || return 1
  if ! fetch_release "$repo" "$regex"; then
    manual "$pkg: not in Debian 13 and no verifiable upstream package ($repo): ${REL_ERR:-unknown}. Not installed."
    rm -rf "$REL_TMP"; return 0
  fi
  if sudo_run env DEBIAN_FRONTEND=noninteractive apt-get -o Dpkg::Use-Pty=0 install -y "$REL_FILE"; then
    SUCCESS=$((SUCCESS+1)); record INSTALLED "$pkg" "upstream-deb:$repo@$REL_TAG (sha256 verified)"
  else fail "$pkg: APT could not install the verified upstream package"; fi
  rm -rf "$REL_TMP"
}

install_upstream_data() {  # pkg repo regex destination-dir (word lists: data only, nothing executed)
  local pkg="$1" repo="$2" regex="$3" dest="$4" stage top
  upstream_wanted "$pkg" || return 0
  if ((DRY_RUN)); then say "Would fetch $repo data asset /$regex/, verify SHA-256, install to $dest"; return 0; fi
  if [[ -d $dest ]]; then skip "Already present: $dest"; return 0; fi
  need_sudo || return 1
  if ! fetch_release "$repo" "$regex"; then
    manual "$pkg: not in Debian 13 and no verifiable upstream release ($repo): ${REL_ERR:-unknown}. Not installed."
    rm -rf "$REL_TMP"; return 0
  fi
  stage="$REL_TMP/extract"
  python3 "$UPSTREAM_HELPER" extract "$REL_FILE" "$stage" || { fail "$pkg: unsafe or corrupt archive; not installed"; rm -rf "$REL_TMP"; return 0; }
  top=$(find "$stage" -mindepth 1 -maxdepth 1 -type d | head -1)
  [[ -n $top ]] || top="$stage"
  if sudo_run install -d -m 0755 "$dest" && sudo_run cp -a "$top/." "$dest/" && sudo_run chown -R root:root "$dest"; then
    SUCCESS=$((SUCCESS+1)); record INSTALLED "$pkg" "upstream:$repo@$REL_TAG (sha256 verified)"
  else fail "$pkg: copy to $dest failed"; fi
  rm -rf "$REL_TMP"
}

# Tools with no verifiable upstream artifact: say why, with the vetted manual route.
explain_unpackaged() {  # pkg reason
  upstream_wanted "$1" || return 0
  manual "$1 is not in Debian 13 and was NOT installed: $2"
}

# --- tools the Kali container already provides ------------------------------------
# True when the Kali container exists (read-only check; never creates it).
kali_exists() {
  [[ -n ${KALI_BOX_NAME:-} ]] && command -v podman >/dev/null 2>&1 && podman container exists "$KALI_BOX_NAME" 2>/dev/null
}
# True when PKG is installed inside the Kali container.
kali_has() {
  ((!DRY_RUN)) && kali_exists || return 1
  in_kali dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -qx 'install ok installed'
}
# For a tool Debian 13 does not package: if the Kali container has it, say so (no scary
# "NOT installed" note) and return 0 so the caller skips the upstream fallback.
kali_provides() {
  local pkg="$1"
  dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -qx 'install ok installed' && return 1
  package_candidate "$pkg" && return 1
  kali_has "$pkg" || return 1
  say "$pkg is not packaged in Debian 13 but is installed in the Kali container: use the Kali menu entry, or: distrobox enter --name $KALI_BOX_NAME -- $pkg"
  record AVAILABLE "$pkg" "kali-container:$KALI_BOX_NAME"
  return 0
}

# SecLists is not in Debian 13 and upstream publishes no verifiable archive. Kali packages it, so
# install it into the Kali container (apt-verified, nothing added to the Debian host's APT sources).
# Falls back to the old verified-release attempt when there is no Kali container.
install_seclists() {
  if kali_provides seclists; then return 0; fi
  if ((ALLOW_EXTERNAL)) && kali_exists; then
    if ((DRY_RUN)); then say "Would install seclists (large word lists, ~1 GB) into the Kali container $KALI_BOX_NAME"; return 0; fi
    say "Installing seclists into the Kali container $KALI_BOX_NAME (large download; available there as /usr/share/seclists)"
    if kali_apt install -y seclists && kali_has seclists; then
      SUCCESS=$((SUCCESS+1)); record INSTALLED seclists "kali-container:$KALI_BOX_NAME"
    else
      manual "seclists: installation into the Kali container failed; retry with: distrobox enter --name $KALI_BOX_NAME -- sudo apt-get install seclists"
    fi
    return 0
  fi
  install_upstream_data seclists danielmiessler/SecLists '^SecLists-.*\.tar\.gz$' /usr/share/seclists
}

install_security_fallbacks() {
  local cats=",$SECURITY_CATEGORIES,"
  if [[ $cats == *',reconnaissance,'* ]]; then
    kali_provides amass || install_upstream_archive amass owasp-amass/amass '^amass_Linux_amd64\.(tar\.gz|zip)$' amass amass amass
    kali_provides theharvester || explain_unpackaged theharvester 'upstream publishes no release artifacts with checksums (source via git only). Review https://github.com/laramies/theHarvester and install it yourself in a pipx/uv environment if you accept an unsigned git source.'
  fi
  if [[ $cats == *',web,'* ]]; then
    kali_provides nikto || explain_unpackaged nikto 'sullo/nikto publishes releases without downloadable assets or checksums (verified against the GitHub API); Debian removed the package. Clone a tagged release into a directory you own and review it.'
  fi
  if [[ $cats == *',passwords,'* ]]; then
    install_seclists
  fi
  if [[ $cats == *',reverse-engineering,'* ]]; then
    install_upstream_deb radare2 radareorg/radare2 '^radare2_[0-9.]+_amd64\.deb$'
    install_upstream_archive ghidra NationalSecurityAgency/ghidra '^ghidra_[0-9.]+_PUBLIC_[0-9]+\.zip$' ghidra ghidraRun ghidraRun
  fi
}
