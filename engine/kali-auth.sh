#!/usr/bin/env bash
# V8 in-place Kali authorization repair / upgrade. Thin wrapper: all logic is in
# assets/kali-auth-repair.py (tested) and the root-owned in-container helpers.
set -Eeuo pipefail
[[ $EUID != 0 ]] || { echo 'Run as your normal user, not root.' >&2; exit 1; }
ENGINE_DIR=$(cd -- "$(dirname -- "$0")" && pwd)
exec /usr/bin/python3 "$ENGINE_DIR/assets/kali-auth-repair.py" "$@"
