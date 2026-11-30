# Debian Workstation Manager — GUI V3 (Debian 13 XFCE)

A one-command Debian 13 XFCE provisioning project with a **temporary native GTK3 setup interface** and an entirely non-graphical installation option.

The GUI exists only in this downloaded project. It **does not** install a permanent setup GUI or application-menu shortcut. A small user-owned XFCE login helper *does* remain, to keep the theme applied, and a separate Kali application submenu is created when the Kali Default module is selected.

## Quick start

Extract the archive, open a terminal in the `debian-workstation-manager` directory, and run:

```bash
chmod +x setup.sh
./setup.sh
```

To install everything without launching a GUI (including the large Kali default container):

```bash
./setup.sh --automatic
```

To preview every planned action first:

```bash
./setup.sh --plan
```

To run the tests:

```bash
bash tests/run-tests.sh
```

**Do not run the launcher using sudo.** It obtains privileged access only when necessary.

## Fresh Debian installation and root password

If you set a separate root password during Debian installation, sudo might be missing and your normal account might not be in the sudo group.

The graphical launcher can ask permission to run `su --login root` to install sudo and add your account to the sudo group. Your root password is entered through the operating system's `su` command, not the GUI or the application code. You must then **log out completely, log back in, and rerun `./setup.sh`**.

For the GUI, the launcher installs Debian's `python3-gi` and `gir1.2-gtk-3.0` packages if needed. No PyPI packages are installed for the GUI.

The fully automatic installer performs its own equivalent sudo bootstrap and instructs you to resume after login:

```bash
./setup.sh --resume
```

## GUI features

- Seven-step GTK wizard: welcome, system assessment, profile, customisation, review, installation and results
- Read-only assessment: OS, CPU architecture, memory, free disk, network, APT, display session, privilege readiness, and a representative APT simulation (not an accurate total size forecast)
- Live installation module progress and readable log
- Meaningfully different presets: Essential, Developer, Security, Complete and Custom
- Select modules, six individual security-tool categories and a cinematic (Matthew Farrell-inspired), terminal or minimal theme, with a rendered terminal preview
- Preview changes before installation, without changing the system
- External-source opt-out (not compatible with a Kali Default container selection)
- Save a reusable profile to `~/.config/debian-workstation-manager/last-profile.ini`

The launching terminal should remain available for possible sudo authentication during longer installations. Closing the GUI while a task is running is deliberately prevented.

### Theme, command timing and Kali section

- The cinematic profile now creates an actual user-owned GTK3 theme called **Farrell-Console** (layered over the Debian Arc-Dark package), near-black wallpaper, charcoal panels, red accents and bright green terminal text. This is a custom **Die Hard 4.0 / Matthew Farrell-inspired** design, not an exact film screenshot or third-party theme download.
- The Starship Zsh prompt now shows **elapsed command duration in milliseconds** alongside the current clock time, on the right side of the *next prompt*. It does not append timing text to every program's stdout. Zsh must be the active login shell; open a new XFCE Terminal after installation.
- XFCE configuration is applied live when possible. Its user-level autostart helper reapplies the selected wallpaper and Farrell-Console (or Arc-Dark) / Papirus-Dark preferences at login and verifies that XFCE accepted them. It also disables the XFCE screensaver as requested.
- **Genuine Kali Default:** `kali-linux-default` is installed in a rootless Distrobox running the official Kali rolling image. It is *not* installed by mixing Kali repositories into Debian. This is a substantial install (Kali estimates around 13 GB for the default configuration). A minimum of 18 GiB free is required by our preflight before creating the container.
- The **Kali** applications submenu discovers desktop entries from the installed Kali container; a separate **Kali Linux Terminal (All Tools)** entry lets you run CLI tools without graphical launchers. Not every command-line utility has its own graphical icon.
- For a finished older workstation, reapply just the visual and power changes with `./setup.sh --automatic --repair --only appearance,power,zsh --theme cinematic`. Preview with `--dry-run` first. Install Kali separately with `./setup.sh --automatic --only kali-default` when ready for its download and disk requirements.

### Profiles and their real differences

| Profile | Installed features |
|---|---|
| Complete | All desktop, application, power, shell, developer and security modules **plus authentic Kali Default** |
| Essential | Everyday desktop and applications, without development or Kali |
| Developer | Everyday desktop plus development tools, without Kali Default |
| Security | Desktop, Debian security packages, and the complete Kali Default container |
| Custom | Starts from base/desktop/appearance/backups; select any other modules yourself |

**Important:** Distrobox is designed for convenient integration, not as a hardened security sandbox. Kali tools run within their own package environment but may still access user files and the desktop. Never run untrusted samples there without stronger isolation (such as a disposable VM).

### Screensaver and screen locking

The XFCE screensaver is explicitly disabled, including through the login helper. This may also remove automatic locking; the separate **disable idle lock** option handles the lock preference itself. For a shared or unattended machine, consider leaving locking enabled even if you do not want a screensaver animation.

## Saved profile, fully automatic

The GUI's saved profile can be reused with:

```bash
./setup.sh --config ~/.config/debian-workstation-manager/last-profile.ini
```

That command uses no GUI.

## Other commands

```bash
./setup.sh --repair
./setup.sh --verify
./setup.sh --update
./setup.sh --report
./setup.sh --list-backups
./setup.sh --automatic --dry-run --only appearance,zsh
./setup.sh --automatic --only security --security-categories web,auditing
```

Use `./setup.sh --help` for the complete backend command list.

## Architecture

| File | Purpose |
|---|---|
| `setup.sh` | One-command launcher and GUI dependency bootstrap |
| `app/gui.py` | Temporary PyGObject/GTK interface |
| `app/assessment.py` | Read-only hardware, repository and connectivity checks |
| `app/workstation_profile.py` | Profile validation, persistence and CLI argument translation |
| `engine/workstation.sh` | Existing tested Bash provisioning logic, checkpoints, restore and system configuration |
| `engine/catalogue.sh` | Modular Debian package catalogue and security categories |
| `engine/kali-menu.sh` | User-level XDG menu and installed-tool launchers |
| `engine/kali-container.sh` | Kali rolling Distrobox creation and metapackage verification |
| `engine/assets/apply-xfce.sh` | XFCE theme, wallpaper and screensaver application/verification |
| `engine/modules/01-*.sh` through `09-*.sh` | Ordered independent provisioning stages |
| `tests/` | Syntax, self-tests and profile tests |

The Bash engine shares common backup, package and checkpoint helpers while ten numbered module files provide individual stages. Package install results are recorded per package; a module that records failures no longer receives a completion checkpoint, so `--resume` retries it while previously installed packages are skipped.

## Safety and remaining validation

- The GUI is not retained or installed into the desktop.
- No Kali Linux rolling repositories are added.
- Third-party sources are optional; external applications may be unavailable.
- The script doesn't automatically reboot.
- Portable-lid safety remains explicitly considered.
- Existing configurations are backed up before the engine changes them, but the restore mechanism **does not uninstall packages**.
- Disabling the screen lock is a separate opt-in; keeping the lock enabled may still allow screen blanking.
- Full installation, sudo bootstrap, GTK graphical appearance and live restoration **have not been tested on a disposable Debian 13 XFCE virtual machine yet**. This is a development candidate, not a production-certified installer.
