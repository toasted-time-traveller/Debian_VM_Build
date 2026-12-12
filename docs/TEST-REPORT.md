# What was and was not tested (V8)

Raw output: `tests/results/V8-SUITE-OUTPUT.txt` and `tests/results/V8-LIVE-RESULTS.txt`.
Run as an unprivileged user in an Ubuntu 24.04 sandbox with `/etc/os-release` bind-mounted
as Debian 13 and `XDG_CURRENT_DESKTOP=XFCE` so the Debian-only engine self-test could run.

## Genuine live integration (real components, disposable sandbox)

| What | Result |
|---|---|
| Real libpam + real `/etc/shadow`: account tool provisions a hash, PAM checker accepts the right password, rejects a wrong one, rejects a locked account | pass |
| Real `pwconv` overwrites a good shadow hash with `*`/empty (design motivation) | confirmed |
| polkit **124** (Ubuntu package): real polkitd/pkexec/PAM driven through a pty. Wrong password → `pam_authenticate failed` classified; correct password with built-in agent → **fails with `No session for cookie`** (classified); separate unprivileged `pkttyagent` → exit 0, output `0` | observed |
| polkit **128** built from upstream tag 128, setuid helper, no socket: built-in agent, correct password → exit 0, output `0`; wrong password rejected; separate agent → exit 0 | pass |
| pty driver: waits for echo-off, selects identity from the multi-admin chooser, types the password once | pass (found 2 real bugs this way) |

## Simulated or mocked (proves logic and plumbing, **not** that polkit works)

* Real `Box`/`run()`/`main()` subprocess paths against a fake `podman`/`distrobox` (diagnose-only, install-assets-only, missing container). The fake executes nothing and answers canned output, so later stages (password, pty test, sweep against a real container) remain untested until your run.
* Orchestrator decision logic with a scripted fake container (existing password kept, stdin-only secrets, normalise-before-set, sweep order setuid → socket + separate agent, "everything failed").
* Helper-mode script with fake `systemctl`/`dpkg-statoverride` (the real units were not exercised).
* Session launcher with a fake agent binary; browser router with fake `xdg-open`/`firefox`; static audit on fixture desktop files; release resolver on JSON fixtures; the old V7.1 mocked Kali/menu/launcher tests (still pass).

## NOT tested at all

* **Your actual environment:** Debian 13 host, Distrobox 1.8.1.2, rootless Podman, Kali Rolling container with systemd, Polkit 128 as packaged by Kali. I have no access to it. Whether your failure is the account layer, #686 or #695 will be decided by the repair's own real tests on your machine.
* Socket-activated helper under **real systemd** (my `systemd-socket-activate` emulation did not reproduce #686 end to end, so the socket arrangement and #695 are untested); `NoNewPrivileges`/unit sandboxing in a container.
* The graphical agent (`policykit-1-gnome`) and dialog: needs a display and a human; the repair offers a live test.
* GNOME on Wayland vs XFCE on X11 behaviour of the dialog.
* Live GitHub downloads (Amass, Radare2, Ghidra, SecLists): the API rate-limited the sandbox (HTTP 403). Only the resolver logic with fixtures was tested. `nikto` was queried live: its releases publish no assets, hence no automatic install.
* ShellCheck/shfmt (not installed); the unmodified V7.1 engine paths needing real APT, GTK wizard rendering, restart-persistence of `/etc/passwd` under Podman.
* The `distrobox enter` pty path against the real container (the driver was tested against real pkexec directly, not through `distrobox enter`).

See `docs/VM-TEST-PLAN.md` for the checklist to close these gaps.
