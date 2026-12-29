# Debian 13 XFCE/GNOME Workstation Manager — V9.1.0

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

## V9: ARTEX platform, VM sharing, Dolphin places, opt-in dark mode

Three new modules (all on in **Complete**; pick them individually with `--only` / `--skip` or in the wizard):

| Module | What it gives you | Docs |
|---|---|---|
| `artex` | Docker (Debian packages) + self-hosted **ARTEX** built from source with an extended tool image (nuclei, httpx, subfinder, katana, dalfox, sqlmap, zip/unzip ...), **Ghidra** sidecar, shared **browser**, REA **MCP** server, **skills** enabled for every agent, and `artex-ctl` to manage it | `docs/ARTEX.md` |
| `vm-integration` | SPICE/QEMU guest agents, host-folder (virtiofs/9p) detection, mounting and a `nofail` fstab block, `~/HostShare` | `docs/VM-SHARING.md` |
| `desktop-prefs` | Dolphin + Documents/Downloads/... in its Places panel; **`--dark-mode`** is an explicit opt-in | below |

```bash
bash setup.sh --plan                         # preview everything, incl. the new modules
bash setup.sh --skip artex                   # full workstation without the ~20 GB ARTEX build
bash setup.sh --only artex                   # just ARTEX;  then: artex-ctl verify
bash setup.sh --only vm-integration          # after attaching a share in virt-manager
bash setup.sh --only desktop-prefs --dark-mode
```

**Appearance policy (changed deliberately in V9).** Default runs still never touch themes, icons, wallpaper or terminal colours. Dark mode exists only behind `--dark-mode` (wizard checkbox / profile key `dark_mode`), lives in one file (`engine/desktop-prefs.sh`), and the test suite enforces both that confinement and that wallpaper/icon/terminal code stays absent everywhere. "Stop the screen going black" is the V8 `power` module (unchanged).

**Honest status.** Implemented and tested with mocks/fixtures in a sandbox (fake `docker`, fixture sysfs, fixture Dolphin file, stubbed engine helpers): configuration logic, SQL generation and gating, safety checks, merges, profile plumbing; the pre-existing V8 suite still passes. **Not live-tested:** real Docker image builds, the running ARTEX stack and its database accepting the provisioning SQL, virtiofs mounts, the GTK wizard, Dolphin and dark mode in a real session. See `docs/VM-TEST-PLAN.md` (V9 additions) and `tests/results/V9-SUITE-OUTPUT.txt`.

## V8: Kali container authorization, rebuilt and verified

**One command repairs an existing installation in place (no container rebuild):**

    bash setup.sh --repair-kali-auth

It backs up, repairs the account without destroying the credential, tests the password
with **real PAM**, runs a **real `pkexec /usr/bin/id -u`** (accepted only with exit 0
and output `0`), picks the Polkit helper arrangement that actually passes, installs a
graphical authentication agent bound to each application's session, proves the result
survives a container restart, refreshes the Kali menu and writes a report.
Read-only helpers: `--diagnose-kali-auth`, `--verify-kali-auth`; undo:
`--rollback-kali-auth latest`; compatibility report: `--audit-kali`.

* Root cause analysis and evidence: `docs/AUTH-ARCHITECTURE.md`
* Upgrade / fresh install: `docs/UPGRADE.md`; problems: `docs/TROUBLESHOOTING.md`
* What was and was not tested: `docs/TEST-REPORT.md`; remaining acceptance steps: `docs/VM-TEST-PLAN.md`
* Changes: `docs/CHANGELOG.md`

**Honest status:** the pieces were tested live against real PAM and real polkit 124/128
in a sandbox, but not in your Kali/Podman/systemd environment, and not the graphical
dialog. A fresh VM test remains necessary.

## Appearance policy

**V6 does not select, install or apply desktop themes, icon themes, wallpapers, panel colours or XFCE Terminal colour palettes.** The former `appearance` module, theme CLI option, custom theme asset and login-time reapplication script have been removed. Existing V3 profiles ignore their obsolete `appearance` selection and `theme` value when loaded. Existing V3 theme files and autostart entries already on a user's workstation are **not deleted automatically**; inspect and disable those specific legacy entries manually if they exist. A future opt-in migration utility may offer narrowly targeted cleanup with backups.

The temporary installer window has its own visual styling, which does not change the desktop. The Zsh/Starship module still installs a functional prompt with current time and previous-command duration; it does not change the terminal colour palette.

## Profiles

- Complete: all twelve modules (adds vm-integration, desktop-prefs and artex).
- Essential: base, desktop, power, zsh, applications, backups and desktop-prefs.
- Developer: Essential plus development.
- Security: base, desktop, power, zsh, security, Kali Default, backups, vm-integration, desktop-prefs and artex.
- Custom: starts with base, desktop and backups; selections can be changed.

Security categories: reconnaissance, web, passwords, forensics, reverse-engineering and auditing.

Desktop detection uses the active graphical session. If two desktops are installed and no session can be identified (for example in a headless shell), pass `--desktop gnome` or `--desktop xfce` explicitly. The desktop module installs GNOME-specific packages for GNOME and XFCE-specific packages for XFCE. GNOME power settings use `gsettings`; XFCE continues to use `xfconf-query`. Both paths deliberately leave themes, icons and wallpapers alone. GNOME power changes need an active GNOME user session. The GNOME app-grid Kali folder is attempted only in that session.

## Kali

The official `kali-linux-default` metapackage is requested inside a rootless Podman/Distrobox Kali container. No Kali APT repository is added to the Debian host. If Kali is selected, **at least 18 GiB free** on the home filesystem is required by this conservative preflight before any installation starts. This threshold is not a guarantee that enough space remains for every package or an alternate Podman storage directory. Expand storage, or select a profile without Kali.

### Kali categorized menu (new)

After successful installation, the installer reads official Kali desktop metadata, filters hidden or missing executable entries and deduplicates application names. It retains the category submenus and original `Terminal` requirements. This avoids the thousands of dependency executables exposed by V4. CLI tools without official metadata may still be missing; coverage is not guaranteed.

XFCE receives a hierarchical **Kali** application menu. GNOME Shell receives top-level **Kali - category** app folders, not nested XFCE menus. GUI applications now execute the original desktop entry's `Exec` command using Distrobox's non-interactive `--no-tty` mode instead of `gio launch`. Arguments are parsed without a new shell and ordinary file/URL placeholders are removed when there is no selected file. Terminal entries use a terminal. Per-launch diagnostics are written to `~/.local/state/debian-workstation/launcher-logs/` (or `$XDG_STATE_HOME` when set). No automatic root execution or capture-privilege changes are made.

For an existing working Kali container, extract V6 and run `bash setup.sh --refresh-kali-menu` as the desktop user. This regenerates managed launchers and creates configuration backups without reinstalling packages or modifying the latest installation checkpoint. Do not run concurrently with the installer. Try a graphical launcher, and inspect the latest log if it fails. The existing container is not deleted. GNOME folder changes are not covered by the file backup.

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

## V5.2 launcher-focused changes

- Direct execution of official desktop `Exec` commands; explicit non-interactive Distrobox mode; preserve terminal metadata and working directory.
- Per-launch diagnostic logs and desktop failure notifications when `notify-send` is available.
- Menu-only refresh command for existing installations; no package installation or root elevation.
- No changes to Wireshark capture capabilities or browser profiles. Browser-specific launchers, unusual desktop syntax, full CLI coverage, unavailable native packages and actual XFCE/GNOME integration remain unverified or outstanding.

## V5.3 targeted launcher compatibility

- Known Wireshark helper invocation is replaced with direct, unprivileged Wireshark (the direct command was successful on the test VM). Packet capture permissions are not modified; rootless network visibility may differ from the host.
- The Exploit Database website entry opens in the host default browser instead of container Firefox. Offline tools remain separate. No browser profiles are created, removed or modified. Other local/browser-dependent applications retain their original commands and may still need application-specific integration.
- Optional startup notifications for graphical entries, plus the actual effective command and launch policy in the existing diagnostic logs. A notification means launch was requested, not that a window has opened.
- Other helper scripts retain their original behaviour; the launcher does not grant extra privileges or bypass policy checks.
- Apply with `bash setup.sh --refresh-kali-menu` as the ordinary desktop user. No new packages are installed by this refresh. Deduplication and filtering are unchanged.
- Live GUI validation, container-local Firefox profiles, exhaustive CLI coverage, unavailable native packages and hardware/capture permissions remain outstanding.

## V5.4 shared GUI shell-context correction

All container desktop launches (including helper scripts and explicit pkexec commands) now normalize SHELL inside the container to the current account's actual executable login shell, only if listed in /etc/shells. If invalid, the wrapper logs the mismatch and leaves authorization policy untouched. No account changes, shell-list edits, automatic root elevation or authorization bypass are made. Guymager retains its upstream authorization request; rootless containers may still lack Polkit authentication or physical device access. Wireshark and the ExploitDB website retain their V5.3 overrides. Other Firefox profile issues remain outstanding. Apply using `bash setup.sh --refresh-kali-menu`. Live GUI tests remain necessary.

## V6 release candidate — service architecture and compatibility audit

Fresh Kali installations use Distrobox `--init` with systemd, libpam-systemd, D-Bus, polkitd and pkexec. Existing legacy containers are not replaced or silently converted. Distrobox init support: https://distrobox.it/useful_tips/ . The existing menu deduplication and category rules are unchanged. No new host privileges, host system-bus socket mounts, rootful container, device passthrough or theme changes are requested.

### Existing V5 installation: side-by-side migration

1. Back up important data and close Kali applications. Run these commands as the regular desktop user, not root. Allow at least 18 GiB of free space for a second installation (check the actual Podman graph-root filesystem as well); the old container remains intact.
2. `bash setup.sh --prepare-kali-v6` creates or resumes `workstation-kali-v6` and installs the real Kali Default metapackage, starts D-Bus and Polkit, and verifies systemd PID 1, service states, D-Bus authority and package status. This downloads packages again. It does not activate the new box.
3. Optional manual candidate inspection: `distrobox enter --name workstation-kali-v6` then `exit`. The candidate uses its own home under `~/.local/share/debian-workstation/kali-home-v6`. Original home, installed software and custom data are not copied; they remain in the old container. Move personal files selectively after reviewing them. No automatic migration of browser profiles, credentials, service data or package customisations is performed.
4. `bash setup.sh --activate-kali-v6` checks service readiness again and refreshes the menu using the new candidate. On refresh error it restores the previous selector and attempts menu regeneration. If regeneration also fails, inspect the printed backup and rerun refresh. Do not run migrations, menu refresh or installers concurrently.
5. `bash setup.sh --check-kali-services` checks the selected container. `bash setup.sh --audit-kali > kali-compatibility.tsv` statically inspects desktop entries for missing commands, duplicate names and indicators of authorization, browser and service requirements. It does not launch applications or guarantee device access. The audit includes non-Kali desktop entries for visibility; it is not identical to the exported inventory.
6. Test ordinary GUI apps, the public website launcher, then privileged applications using their normal upstream authentication path. A healthy authority service alone does not prove that graphical authentication agents or hardware access work.
7. `bash setup.sh --rollback-kali-v6` switches menus back to the original `workstation-kali` without removing either container. No automatic cleanup is performed. A menu-only refresh does not migrate a legacy container.

### Browser changes

Direct browser commands with a single DNS-style HTTP(S) URL may route through the host default browser. This is a heuristic, not a DNS/public-address verification: review the URL and note that some internal DNS names can be routed to the host. IP literals, localhost and common local suffixes are excluded from this routing. Simple direct Firefox/Firefox ESR commands use a dedicated profile in the container home; explicit option-bearing commands and indirect browser helper scripts are preserved. Concurrent Firefox invocations may encounter profile locks. Local web services are not automatically started or exposed. Existing browser profiles are not edited or removed.

### Known limits / validation

This is a release candidate, not a confirmed fix for every Kali GUI. Rootless Podman may not provide the privileges, device access or authentication session required by Guymager, Armitage, Ettercap or other tools. Use a suitable native package or a dedicated VM where needed; do not relax host authentication or mount unrestricted devices. No live Podman/Distrobox, systemd, Polkit or GUI test was performed in the build environment. Static/unit/mocked tests are included. Native fallback installers for unavailable packages and exhaustive non-desktop CLI inventory remain outstanding; the existing catalogue and unavailable-package reporting are retained. ShellCheck and shfmt were unavailable.

## V7 / V7.1 (superseded)

V7's `pwconv` repair and V7.1's hash-comparison "verification" are replaced by V8 (see
`docs/AUTH-ARCHITECTURE.md` for why). `--repair-kali-auth` now runs the V8 procedure.

The V7 terminal-retry fallback in the launcher (offered only on the specific
"No authentication agent found" error) is kept as a last resort; with V8's session
agent it should rarely trigger.

## Project history

This project began as a single setup script and grew into the version here.
The early versions were kept as separate archives, so this repository's history
was rebuilt from them in December 2026: one commit and one tag per archived
version, from `v1` to `v9.1.0`. Commit dates come from the newest file in each
archive. Some versions were not kept, so the numbers skip.

## Licence

MIT. See [LICENSE](LICENSE).
