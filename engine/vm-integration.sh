# shellcheck shell=bash
# sourced from workstation.sh — virtual-machine integration (V9): guest agents and
# host<->guest shared folders (virtiofs / virtio-9p, as offered by virt-manager).
#
# What this CAN do from inside the guest: install the SPICE/QEMU guest agents,
# discover shares the host has already attached to this VM, mount them, and make
# the mounts persistent with nofail fstab entries.
# What it CANNOT do: add the share to the VM. That is a host-side virt-manager
# step (see docs/VM-SHARING.md). Rerun `setup.sh --only vm-integration` after
# adding it; the module is idempotent.
readonly VM_SHARE_ROOT=/mnt/host-shares
readonly VM_FSTAB_BEGIN='# BEGIN WORKSTATION VM SHARES (managed; do not edit between markers)'
readonly VM_FSTAB_END='# END WORKSTATION VM SHARES'

vm_is_guest() {
  if [[ -n ${WSM_FORCE_VM:-} ]]; then [[ $WSM_FORCE_VM == 1 ]]; return; fi
  command -v systemd-detect-virt >/dev/null 2>&1 && systemd-detect-virt -q 2>/dev/null
}

# Prints "<type>\t<tag>" per share the host attached to this guest.
# WSM_SYSFS_ROOT lets tests point at a fixture tree.
vm_detect_shares() {
  local root="${WSM_SYSFS_ROOT:-/sys}" f tag
  for f in "$root"/fs/virtiofs/*/tag; do
    [[ -r $f ]] || continue
    tag="$(tr -d '\0\r\n' < "$f")"
    [[ $tag =~ ^[A-Za-z0-9._-]+$ ]] && printf 'virtiofs\t%s\n' "$tag"
  done
  for f in "$root"/bus/virtio/drivers/9pnet_virtio/virtio*/mount_tag; do
    [[ -r $f ]] || continue
    tag="$(tr -d '\0\r\n' < "$f")"
    [[ $tag =~ ^[A-Za-z0-9._-]+$ ]] && printf '9p\t%s\n' "$tag"
  done
  return 0
}

# fstab lines for the shares read from stdin (type<TAB>tag). nofail + a short
# device timeout: a missing share must never stall or break boot.
vm_fstab_lines() {
  local type tag
  while IFS=$'\t' read -r type tag; do
    [[ -n $tag ]] || continue
    case "$type" in
      virtiofs) printf '%s\t%s/%s\tvirtiofs\tdefaults,nofail,x-systemd.device-timeout=5s\t0\t0\n' "$tag" "$VM_SHARE_ROOT" "$tag";;
      9p) printf '%s\t%s/%s\t9p\ttrans=virtio,version=9p2000.L,msize=1048576,nofail,x-systemd.device-timeout=5s\t0\t0\n' "$tag" "$VM_SHARE_ROOT" "$tag";;
    esac
  done
}

# Replace (or add, or remove when $2 is empty) our managed block in an fstab text.
# Everything outside the markers is preserved byte for byte.
vm_fstab_merge() { # fstab_file block_lines
  local file="$1" block="$2"
  awk -v begin="$VM_FSTAB_BEGIN" -v end="$VM_FSTAB_END" '
    $0 == begin { skipping = 1; next }
    $0 == end   { skipping = 0; next }
    !skipping   { print }
  ' "$file" 2>/dev/null
  if [[ -n $block ]]; then printf '%s\n%s\n%s\n' "$VM_FSTAB_BEGIN" "$block" "$VM_FSTAB_END"; fi
}

vm_module() {
  if ! vm_is_guest; then
    skip 'Not running in a virtual machine: guest agents and shared folders skipped.'; return 0
  fi
  install_packages spice-vdagent qemu-guest-agent
  local shares block fstab_new tag type
  shares="$(vm_detect_shares)"
  if [[ -z $shares ]]; then
    manual 'No host share is attached to this VM yet. In virt-manager (VM shut down): Details > Memory > "Enable shared memory"; Add Hardware > Filesystem > Driver "virtiofs", Source path = a host folder, Target path = a tag (e.g. hostshare). Boot, then run: ./setup.sh --only vm-integration  (details: docs/VM-SHARING.md)'
    return 0
  fi
  block="$(vm_fstab_lines <<< "$shares")"
  if ((DRY_RUN)); then
    say "Would mount host shares under $VM_SHARE_ROOT and add nofail fstab entries:"; printf '    %s\n' "${block//$'\t'/ }"; return 0
  fi
  need_sudo || return 1
  fstab_new="$(vm_fstab_merge /etc/fstab "$block")"
  put_root /etc/fstab 644 <<< "$fstab_new"
  while IFS=$'\t' read -r type tag; do
    [[ -n $tag ]] || continue
    sudo_run install -d -m 755 "$VM_SHARE_ROOT/$tag"
    if findmnt -rn "$VM_SHARE_ROOT/$tag" >/dev/null 2>&1; then skip "Already mounted: $VM_SHARE_ROOT/$tag"; continue; fi
    if [[ $type == 9p ]]; then sudo_run modprobe 9pnet_virtio >/dev/null 2>&1 || true; fi
    sudo_run systemctl daemon-reload || true
    if sudo_run mount "$VM_SHARE_ROOT/$tag"; then
      SUCCESS=$((SUCCESS+1)); record MOUNTED "$VM_SHARE_ROOT/$tag" "$type"
    else
      fail "Could not mount host share '$tag' ($type). Check dmesg; for virtiofs the VM needs shared memory enabled."
    fi
  done <<< "$shares"
  if [[ -L $HOME/HostShare ]] || [[ ! -e $HOME/HostShare ]]; then
    ln -sfn "$VM_SHARE_ROOT" "$HOME/HostShare" && record LINK "$HOME/HostShare" "$VM_SHARE_ROOT"
  else manual "$HOME/HostShare already exists and is not a link; shares remain under $VM_SHARE_ROOT."; fi
  manual 'Shared-folder file ownership follows the HOST user ids. If you cannot write, the host user id differs from yours here (see docs/VM-SHARING.md).'
}
