#!/usr/bin/env bash
# Tools Debian 13 does not package but the Kali container does (amass, theharvester, nikto, seclists).
# Fakes podman and distrobox; nothing is installed. Also checks the zsh PATH line and the summary filter.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
fix="$(mktemp -d)"; trap 'rm -rf -- "$fix"' EXIT
export HOME="$fix/home"; mkdir -p "$HOME"
ENGINE_DIR="$ROOT/engine"; DRY_RUN=0; ALLOW_EXTERNAL=1; SECURITY_CATEGORIES='reconnaissance,web,passwords'
KALI_BOX_NAME=fake-kali; SUCCESS=0; FAILED=0
CALLS="$fix/calls"; : > "$CALLS"; KALI_HAS="$fix/kali-has"; : > "$KALI_HAS"
# shellcheck source=/dev/null
source "$ROOT/engine/upstream-tools.sh"
say() { echo "say $*" >> "$CALLS"; }; skip() { echo "skip $*" >> "$CALLS"; }
manual() { echo "manual $*" >> "$CALLS"; }; fail() { FAILED=$((FAILED+1)); echo "fail $*" >> "$CALLS"; }
record() { echo "record $*" >> "$CALLS"; }
package_candidate() { return 1; }                       # Debian has none of them
dpkg-query() { return 1; }                              # nothing installed on the host
podman() { [[ ${KALI_PRESENT:-1} == 1 ]]; }            # `podman container exists fake-kali`
in_kali() { [[ $1 == dpkg-query ]] && grep -qx "${*: -1}" "$KALI_HAS" && printf 'install ok installed'; }
kali_apt() { echo "kali_apt $*" >> "$CALLS"; [[ " $* " == *" seclists "* ]] && echo seclists >> "$KALI_HAS"; return 0; }
install_upstream_archive() { echo "UPSTREAM-ARCHIVE $1" >> "$CALLS"; }
install_upstream_data() { echo "UPSTREAM-DATA $1" >> "$CALLS"; }
explain_unpackaged() { echo "EXPLAIN $1" >> "$CALLS"; }
install_upstream_deb() { :; }
die() { echo "[FAIL] $*" >&2; exit 1; }
calls_have() { grep -Eq -- "$1" "$CALLS"; }
reset() { : > "$CALLS"; FAILED=0; }

printf 'amass\ntheharvester\nnikto\n' > "$KALI_HAS"
reset; install_security_fallbacks
for t in amass theharvester nikto; do calls_have "^record AVAILABLE $t kali-container:fake-kali" || die "$t not recognised as provided by Kali"; done
! calls_have "UPSTREAM|EXPLAIN|^manual" || { cat "$CALLS" >&2; die "scary note remained"; }
calls_have '^kali_apt install -y seclists' || die 'seclists not installed into the Kali container'
calls_have '^record INSTALLED seclists kali-container:fake-kali' || die 'seclists install not recorded'
echo '[PASS] amass/theharvester/nikto recognised in the Kali container; seclists installed there; no false "not installed" notes'

reset; install_security_fallbacks   # second run: everything already there, nothing reinstalled
! calls_have '^kali_apt' || die 'seclists reinstalled on a rerun'
calls_have '^record AVAILABLE seclists' || die 'rerun did not recognise seclists'
echo '[PASS] rerun is idempotent'

: > "$KALI_HAS"; reset; KALI_PRESENT=0 install_security_fallbacks
calls_have '^UPSTREAM-ARCHIVE amass' && calls_have '^EXPLAIN theharvester' && calls_have '^EXPLAIN nikto' && calls_have '^UPSTREAM-DATA seclists' || die 'no Kali container: old behaviour lost'
! calls_have '^kali_apt' || die 'tried to use a Kali container that does not exist'
echo '[PASS] without a Kali container the previous behaviour is unchanged'

DRY_RUN=1; reset; install_security_fallbacks; DRY_RUN=0
! calls_have '^(record|kali_apt)' || die 'dry run changed something'
echo '[PASS] dry run changes nothing'

# summary filter (the awk in workstation.sh) hides "unavailable" notes for tools provided another way
manifest="$fix/manifest.tsv"
printf 'SKIPPED\tUnavailable from configured APT sources: volatility3\t\nINSTALLED\tvolatility3\tpipx\nSKIPPED\tUnavailable from configured APT sources: nikto\t\nAVAILABLE\tnikto\tkali-container:x\nSKIPPED\tUnavailable from configured APT sources: realmissing\t\nMANUAL\tsome manual step\t\n' > "$manifest"
filter=$(sed -n "/An \"unavailable from APT\" note is dropped/,/\"\$MANIFEST\" \"\$MANIFEST\"/p" "$ROOT/engine/workstation.sh" | sed -n '/awk -F/,$p' | sed "s#\"\$MANIFEST\" \"\$MANIFEST\"#\"$manifest\" \"$manifest\"#")
out=$(bash -c "$filter")
grep -q realmissing <<<"$out" && grep -q 'some manual step' <<<"$out" || die "summary filter dropped a genuine item: $out"
! grep -qE 'volatility3|nikto' <<<"$out" || die "summary filter kept a tool that was provided another way: $out"
echo '[PASS] final summary no longer lists tools that were provided another way'

# zsh: ~/.local/bin is put on PATH (once, first) by the managed config
grep -qF 'path=(\$HOME/.local/bin' "$ROOT/engine/modules/05-zsh.sh" || die 'zsh PATH line missing'
if command -v zsh >/dev/null 2>&1; then
  mkdir -p "$HOME/.local/bin"
  line=$(grep -mF1 'path=(\$HOME/.local/bin' "$ROOT/engine/modules/05-zsh.sh" | sed 's/\\\$/$/g')
  res=$(HOME="$HOME" zsh -fc "path=(/usr/bin $HOME/.local/bin /bin); $line; print -l \$path" | head -3 | tr '\n' ' ')
  [[ $res == "$HOME/.local/bin /usr/bin /bin " ]] || die "zsh PATH result wrong: $res"
  echo '[PASS] zsh PATH line: ~/.local/bin first, no duplicate (real zsh)'
else echo '[SKIP] zsh not installed; PATH line only checked textually'; fi
echo 'FAKED: podman, distrobox and apt. The real Kali container, package names inside it and the large seclists download were not exercised.'
