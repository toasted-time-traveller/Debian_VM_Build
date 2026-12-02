# Debian 13 XFCE/GNOME Workstation Manager — V5.1 development candidate

This package installs a configurable Debian 13 XFCE or GNOME workstation with a temporary GTK3 setup wizard and a Bash command-line engine. **It is a development candidate, not a verified clean-machine production installer.**

## Start

Extract the ZIP, enter the `debian-workstation-manager` directory and, as your **normal desktop user** (not root), run:

```bash
bash setup.sh
```

The wizard needs an XFCE or GNOME graphical session and may need the root password to enable sudo on a fresh Debian installation. Keep the launching terminal open. Log out fully and rerun if sudo group membership is changed.

```bash
bash setup.sh --plan                     # Non-mutating full plan
bash setup.sh --automatic --dry-run --only power,zsh
bash setup.sh --automatic --dry-run --desktop gnome --only desktop,power
bash setup.sh --automatic                # Full, headless installation
bash setup.sh --automatic --only zsh     # Isolated module
bash setup.sh --config my-profile.ini    # Saved profile
bash setup.sh --resume                   # Resume an interrupted run
bash setup.sh --verify                   # Non-mutating checks
bash setup.sh --report                   # Recent run reports
bash tests/run-tests.sh                  # Non-destructive tests
```

## Appearance policy

**V4 does not select, install or apply desktop themes, icon themes, wallpapers, panel colours or XFCE Terminal colour palettes.** The former `appearance` module, theme CLI option, custom theme asset and login-time reapplication script have been removed. Existing V3 profiles ignore their obsolete `appearance` selection and `theme` value when loaded. Existing V3 theme files and autostart entries already on a user's workstation are **not deleted automatically**; inspect and disable those specific legacy entries manually if they exist. A future opt-in migration utility may offer narrowly targeted cleanup with backups.

The temporary installer window has its own visual styling, which does not change the desktop. The Zsh/Starship module still installs a functional prompt with current time and previous-command duration; it does not change the terminal colour palette.

## Profiles

- Complete: all nine modules.
- Essential: base, desktop, power, zsh, applications and backups.
- Developer: Essential plus development.
- Security: base, desktop, power, zsh, security, Kali Default and backups.
- Custom: starts with base, desktop and backups; selections can be changed.

Security categories: reconnaissance, web, passwords, forensics, reverse-engineering and auditing.

Desktop detection uses the active graphical session. If two desktops are installed and no session can be identified (for example in a headless shell), pass `--desktop gnome` or `--desktop xfce` explicitly. The desktop module installs GNOME-specific packages for GNOME and XFCE-specific packages for XFCE. GNOME power settings use `gsettings`; XFCE continues to use `xfconf-query`. Both paths deliberately leave themes, icons and wallpapers alone. GNOME power changes need an active GNOME user session. The GNOME app-grid Kali folder is attempted only in that session.

## Kali

The official `kali-linux-default` metapackage is requested inside a rootless Podman/Distrobox Kali container. No Kali APT repository is added to the Debian host. If Kali is selected, **at least 18 GiB free** on the home filesystem is required by this conservative preflight before any installation starts. This threshold is not a guarantee that enough space remains for every package or an alternate Podman storage directory. Expand storage, or select a profile without Kali.

### Kali categorized menu (new)

After a successful container installation, the installer discovers actual `.desktop` files and enumerates executable commands belonging to the installed `kali-linux-default` recursive dependency/recommendation graph. It creates **one application entry per discovered executable**, including terminal-only tools, and separates them into Reconnaissance, Vulnerability, Web, Passwords, Wireless, Exploitation, Sniffing, Forensics, Reverse, Reporting and Other groups. An unknown tool goes in **Other**; the categorization is heuristic, not authoritative Kali metadata. CLI launchers open a terminal, briefly show `--help` output if supported, and leave a shell available for arguments. Graphical `.desktop` launchers are launched within the container.

XFCE receives a hierarchical **Kali** application menu. GNOME Shell does not provide the same traditional nested menu; GNOME receives top-level **Kali - category** app folders in its application grid instead. These folders and the GUI forwarding behaviour require live testing. The inventory can include supporting system executables drawn in by Kali package dependencies, and might miss commands installed outside ordinary executable paths or created dynamically by package scripts. **Do not interpret a generated launcher as proof its tool was individually launch-tested.** The installer also provides a Kali Terminal and the existing searchable command browser.

## Recovery and limitations

Run logs, manifests and configuration backups are stored beneath `~/.local/state/debian-workstation/`. Resume retries unfinished modules. Configuration restore is available through the CLI and must be run outside a live XFCE session. GNOME pre-change power values are written to `gnome-power-before.tsv` but **are not yet automatically restored by the CLI restore function**. Backups do not uninstall packages or containers. Screensaver and display power behaviour are configured by the separate `power` module; the opt-in screen-unlock setting may reduce security. Some system sleep changes need a reboot. Saved shell configuration is replaced after a backup; preserving and merging custom user shell settings remains future work.

The V5 test suite covers profile handling, XFCE/GNOME dry-run planning, Bash syntax and mocked modules. It **does not** prove real package installation, graphical applications, root bootstrap, interrupted APT recovery, or a complete Kali menu. Test on disposable Debian 13 XFCE **and** GNOME VMs with enough disk space before any production deployment.

## V5 changes and limitations

Native VSCodium uses the repository documented at https://vscodium.com/install when external sources are enabled. The repository key is scoped to that source; its fingerprint is not pinned. Existing Kali launchers are pruned against the new inventory. The inventory now uses official Kali desktop metadata rather than publishing every transitive dependency executable; this reduces clutter but may omit CLI tools without official metadata. Native installation alternatives for unavailable security packages and browser-profile failures remain unresolved. No full VM install has been performed for this release.

## V5.1 test candidate (2 December 2026)

- Explicit GTK and GDK 3 version selection; final GUI results include APT errors.
- Container APT retries, HTTP/HTTPS timeouts, and a bounded IPv4 retry after refreshing metadata. Existing container and downloaded archives are not deliberately removed.
- Resume preflight ignores completed modules; progress accounts for completed stages.
- Zsh configuration validation and managed-block merging; prompt-render verification; restoration path for the VSCodium key.
- To retry an incomplete V5 installation, extract this archive separately and run `bash setup.sh --resume` as the same ordinary desktop user. Retain the existing run directory and container. Do not run concurrent installers.
- Still unverified: full VM installation, GUI launches, browser profile failures, exhaustive CLI coverage and alternative native installations for unavailable Debian security tools. This archive is a test candidate, not a certified final release.
