#!/usr/bin/env bash
# Fixture tests for host<->guest share detection and the managed fstab block.
# Real mounts, virt-manager and a real guest kernel are NOT involved.
set -Eeuo pipefail
ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd -P)"
fix="$(mktemp -d)"; trap 'rm -rf -- "$fix"' EXIT
source "$ROOT/engine/vm-integration.sh"
fail() { echo "[FAIL] $*" >&2; exit 1; }

# sysfs fixture: two virtiofs shares (one with a NUL-padded tag), one 9p share, one hostile tag
mkdir -p "$fix/fs/virtiofs/0" "$fix/fs/virtiofs/1" "$fix/fs/virtiofs/2" "$fix/bus/virtio/drivers/9pnet_virtio/virtio3" "$fix/bus/virtio/drivers/9pnet_virtio/virtio4"
printf 'hostshare\n' > "$fix/fs/virtiofs/0/tag"
printf 'docs\0\0\0' > "$fix/fs/virtiofs/1/tag"
printf 'bad tag; rm -rf /\n' > "$fix/fs/virtiofs/2/tag"
printf 'plan9\0' > "$fix/bus/virtio/drivers/9pnet_virtio/virtio3/mount_tag"
printf '$(touch pwned)' > "$fix/bus/virtio/drivers/9pnet_virtio/virtio4/mount_tag"
export WSM_SYSFS_ROOT="$fix"
detected="$(vm_detect_shares)"
[[ $detected == $'virtiofs\thostshare\nvirtiofs\tdocs\n9p\tplan9' ]] || fail "detection: $(printf '%q' "$detected")"
echo '[PASS] share detection: NUL padding stripped, hostile tags ignored'

lines="$(vm_fstab_lines <<< "$detected")"
grep -Fq $'hostshare\t/mnt/host-shares/hostshare\tvirtiofs\tdefaults,nofail,x-systemd.device-timeout=5s\t0\t0' <<<"$lines" || fail 'virtiofs line'
grep -Fq '9p	trans=virtio,version=9p2000.L,msize=1048576,nofail,x-systemd.device-timeout=5s' <<<"$lines" || fail '9p line'
[[ $(grep -c nofail <<<"$lines") == 3 ]] || fail 'every entry must be nofail'
echo '[PASS] fstab lines: nofail + short device timeout on every entry'

cat > "$fix/fstab" <<'FSTAB'
# /etc/fstab: static file system information.
UUID=1111-2222 /               ext4    errors=remount-ro 0       1
UUID=3333-4444 none            swap    sw              0       0
FSTAB
cp "$fix/fstab" "$fix/fstab.orig"
merged="$(vm_fstab_merge "$fix/fstab" "$lines")"
head -n 3 <<<"$merged" | cmp -s - <(head -n 3 "$fix/fstab.orig") || fail 'existing fstab content changed'
printf '%s\n' "$merged" > "$fix/fstab"
again="$(vm_fstab_merge "$fix/fstab" "$lines")"
[[ $again == "$merged" ]] || fail 'merge is not idempotent'
[[ $(grep -c 'BEGIN WORKSTATION VM SHARES' <<<"$again") == 1 ]] || fail 'duplicate block'
removed="$(vm_fstab_merge "$fix/fstab" '')"
[[ $removed == "$(cat "$fix/fstab.orig")" ]] || fail 'empty block must remove ours and leave the rest byte-identical'
echo '[PASS] fstab merge: preserves foreign lines, idempotent, removable'

# none attached -> no output, success
export WSM_SYSFS_ROOT="$fix/empty"; mkdir -p "$fix/empty"
[[ -z $(vm_detect_shares) ]] || fail 'phantom share'
[[ ! -e $fix/pwned && ! -e pwned ]] || fail 'tag content executed'
echo '[PASS] no shares attached -> nothing detected'
echo 'FIXTURE-ONLY: no real virtiofs/9p mount, fstab, or VM was involved.'
