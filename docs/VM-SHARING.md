# Host <-> VM shared folder (virt-manager / libvirt)

The `vm-integration` module installs `spice-vdagent` (clipboard, display resize) and `qemu-guest-agent`,
detects shares the host has attached to the VM, mounts them under `/mnt/host-shares/<tag>`, links
`~/HostShare`, and adds `nofail` fstab entries so a missing share can never block boot.

It **cannot** attach the share: that is a host-side step.

## Host side (VM powered off)

1. virt-manager > the VM > *Details* > **Memory** > tick **Enable shared memory**.
2. *Add Hardware* > **Filesystem**: Driver **virtiofs**, Source path = a folder on the host,
   Target path = a tag such as `hostshare` (no spaces).
3. Boot the VM.

Equivalent libvirt XML:

```xml
<memoryBacking><source type="memfd"/><access mode="shared"/></memoryBacking>
...
<filesystem type="mount" accessmode="passthrough">
  <driver type="virtiofs"/>
  <source dir="/home/you/share"/>
  <target dir="hostshare"/>
</filesystem>
```

(Plain virtio-9p also works; the module detects both. virtiofs is faster.)

## Guest side

`bash setup.sh --only vm-integration` (safe to rerun). `bash setup.sh --verify` lists attached and mounted shares.
Then `bash setup.sh --only desktop-prefs` adds `~/HostShare` to Dolphin's Places.

## Permissions

virtiofs passthrough shows the **host** user ids. If your host user is uid 1000 and your VM user is also
1000, it just works. If writes fail, compare `id -u` on both sides, or give virtiofsd id mapping on the host.

## Undo

`bash setup.sh --list-backups` / `--restore <dir>` restores the previous `/etc/fstab` (run from a text TTY).
Or delete the block between the `BEGIN/END WORKSTATION VM SHARES` markers.
