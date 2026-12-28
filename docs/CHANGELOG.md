# Changelog

## V9.1.0 (reference-lookup task template, build progress, verified provisioning SQL)
* **New: a task template, "Authorised assessment + CVE/Exploit-DB lookups", is installed automatically.**
  `artex-ctl provision` (so `install`/`update`) inserts it into ARTEX's `task_templates` table with four
  enabled `allow`/`domain_suffix` rules: `cve.mitre.org`, `nvd.nist.gov`, `exploit-db.com`,
  `raw.githubusercontent.com`. You pick it under Tasks -> New task and edit its goal. Installed once
  (a marker file respects a template you rename or delete); `artex-ctl template` reinstalls it;
  `REF_TEMPLATE=0` / `WSM_ARTEX_REF_TEMPLATE=0` disables it; `REF_DOMAINS` (config file) changes the list.
  A template failure is isolated: it warns, and never undoes or blocks skill/MCP provisioning.
* **New: `artex-ctl verify` checks the template** (WARN, not FAIL, if it is missing).
* **New: `artex-allow-reference-domains`** is installed to `~/.local/bin`. It adds the same rules to an
  existing task through ARTEX's API (`--template` creates a template by API instead, `--list` prints the
  domains). It asks for your ARTEX login in a hidden prompt or reads `ARTEX_API_TOKEN`; nothing is stored
  or echoed.
* **Fixed (UX): the 30-minute `worker-ext` build looked hung.** `run_logged` now prints a heartbeat every
  30 s (`ARTEX_PROGRESS_INTERVAL`) with elapsed time and the latest build-log line, reports total time on
  completion, and kills the child cleanly on Ctrl-C.
* **Changed: one source of truth for worker tool lists** (`WORKER_TOOLS_BASE` / `WORKER_TOOLS_EXT`).
  Extended-only tools WARN on the base image; base tools FAIL. The old duplicated regex is gone.
* **Changed:** `artex-ctl worker-ext` prints which Dockerfile it is using and its checksum (the file is
  read from `~/.local/share/artex-ctl/`, not from next to the script).
* **Docs:** corrected the status of the V9.0.4/V9.0.5 tools (live-built, verify all OK, not yet used in a
  task), and added documentation of limits observed live: the worker's `nmap` is ARTEX's connect-scan
  stand-in and refuses `-sV`/NSE/raw modes; egress is per task with no global allow; masscan is expected
  not to work without `CAP_NET_RAW`.
* **Correction:** an earlier answer in the project's history said a rule added to a *running* task takes
  effect immediately. That was not verified and the source suggests rules are read when the task sandbox
  is built. The docs now say so; rules supplied at task creation (the template route) are the supported
  path. Check with `GET /api/tasks/<id>/egress`.
* **Verification, labelled honestly:**
  * *Run against a real PostgreSQL 16 loaded with ARTEX's real `db/schema.sql`:* the template SQL
    (idempotent, rows and JSON shape as expected, accepted by the table CHECK constraints) and the
    existing skills/MCP provisioning SQL (15 skills x 4 seeded agents; second run adds nothing). ARTEX
    itself was not running and the agents were seeded rows.
  * *Mock-tested:* everything else in `artex-ctl`, the helper script (mock HTTP API that enforces
    ARTEX's validation rules), the installer option, the heartbeat; mutation-checked (7 of 8 mutants
    caught, the 8th is equivalent code).
  * *Not live-tested:* template install on your VM, template use in the web UI, rules appearing in a
    task's egress list, the helper against the real API, the heartbeat in a real build.

## V9.0.5 (live-build fix for V9.0.4)
* **Fixed: `artex-ctl worker-ext --force` failed with `IMPACKET_VERSION: parameter not set`.**
  `ARG IMPACKET_VERSION`/`ARJUN_VERSION`/`SCOUTSUITE_VERSION` were declared only in the Dockerfile's
  first build stage; `ARG`s do not cross a `FROM`, so the second stage's `pip install` saw them as
  empty. Redeclared in the second stage. This is the first time this part of the Dockerfile was
  actually built — exactly the gap the "mock/fixture-tested only" label on V9.0.4 was flagging.
  Confirmed from the live build log: apt (masscan, sslscan, hydra, medusa, hashcat, john, john-data,
  the ruby/libxml2/libcurl stack) and `gem install wpscan` (wpscan 3.8.28, with its native
  `nokogiri` extension) both completed; only the pip step that follows them failed.

## V9.0.4 (worker toolkit expansion, against cyberstrikeus/bolt's list)
* **`Dockerfile.worker-ext` gains the rest of the requested recon/exploitation/credential toolkit:**
  dnsx, alterx, shuffledns, gobuster, assetfinder, waybackurls (amd64 only), kerbrute (amd64 only),
  cero (amd64 only), commix, smuggler, masscan, sslscan, hydra, medusa, hashcat, john(+data),
  impacket, arjun, scoutsuite, wpscan, plus two original scripts (`crtsh`, `http-headers-analyze`).
  Same pinning discipline as the existing six tools: SHA-256-verified release binaries or
  commit-verified git clones; versions actually downloaded and checksummed from upstream, not
  invented. `artex-ctl`'s `WORKER_TOOLS`/`cmd_verify` updated to match.
* **Deliberately not added:** Bolt's `run_command` (unrestricted shell — workers already run Bash
  inside the existing sandbox, scoped; an unscoped shell tool adds nothing but risk) and rustscan
  (would need an unverifiable, un-digest-pinned Rust base image from this sandbox).
* **Known gaps, read before relying on these:** masscan needs `CAP_NET_RAW`, which this
  `--cap-drop ALL` worker never grants, so it is very unlikely to run as a worker tool; hashcat is
  CPU-only (no GPU in a worker container); wpscan is not version-pinned (`rubygems.org` was
  unreachable while building this). See `docs/ARTEX.md`.
* **Status:** mock/fixture-tested only, as always — the Dockerfile's pins were checked against
  real upstream releases/PyPI from the build sandbox, and every binary that could be downloaded
  there was run to confirm its version. No real `docker build` of the resulting image, and no
  `apt`/`pip`/`gem` install inside one, has happened yet.

## V9.0.3 (third live-test round)
* **Fixed `artex-ctl setup-token`:** it printed ARTEX's later "not kept in this log" notice instead of the line holding the token (case-insensitive grep + `tail -n1`). Now matches `Setup token` exactly; regression test added (fails against the old code).
* **New `artex-ctl diagnose`:** read-only snapshot for troubleshooting (container states, exit codes, OOM, restarts, runner and panel log lines, runner mounts and non-secret env, MCP profile file validity, image presence, Docker/cgroup/disk/RAM). Output is redacted (long hex strings, token/password/key assignments) and saved under `~/.local/state/artex-ctl/`. Test proves a fake token, hex string, password and API key never appear.
* **Docs:** `docs/ARTEX.md` now explains what you will see before the first task and why (REA "no tools found" until the first task run; aimlapi/scopesentry/browser presets off by design; the Browser page's Start needs a task under `ARTEX_SANDBOX=required`; headless notice). Nothing was changed in behaviour for these: they are ARTEX's design, verified from its source.
* Worker note documented: ARTEX's `nmap` is a TCP connect scanner through the task proxy (no `-sV`/`-sC`, no SYN/UDP/ICMP, 1024 connections / 5 minutes).

## V9.0.2 (second live-test round)
From the same fresh-VM log:
* **amass, theHarvester, nikto** were reported "NOT installed", but the log shows `kali-linux-default` already installed them in the Kali container. The installer now checks the container first and records them as available there (`distrobox enter --name <box> -- amass`, or the Kali menu) instead of printing a false warning.
* **SecLists** is not in Debian 13 and upstream publishes no verifiable archive. When the Kali container exists it is now installed there with Kali's APT (`/usr/share/seclists` inside the container); without a container the earlier verified-release attempt is unchanged. It is a large download.
* **volatility3** was in fact installed (pipx, 2.28.2), but the summary still listed it as "unavailable from APT". The final summary now hides such a note when the tool was provided another way.
* **PATH:** `~/.local/bin` (pipx apps such as `vol`, `artex-ctl`, `workstation-dolphin-places`) was not on PATH in the log. The managed zsh config now puts it first, once.
* **Not changed:** the host-side amass release download still uses an asset pattern I could not verify (it only runs when there is no Kali container). Dolphin Places and the host share remain the two manual steps: open Dolphin once, then `workstation-dolphin-places`; attach the virtiofs share in virt-manager.
* New test `tests/test_kali_tools.sh` (fake podman/distrobox/apt). Not exercised: the real container, Kali's package names for seclists, the large download.

## V9.0.1 (live-test fix)
First real run on a fresh Debian 13 VM: every module completed except `artex`, which stopped with "'docker compose' is not available after installing docker-compose".
* **Root cause:** since docker.io 26.1.4 Debian ships the `docker` client in a separate `docker-cli` package, which `docker.io` and `docker-compose` only *Recommend*. The engine installs with `--no-install-recommends`, so no `docker` command existed and the Compose/buildx CLI plugins (installed under `/usr/libexec/docker/cli-plugins/`) could not be loaded. My V9.0 mock test did not model this split, so it passed while the real install failed.
* **Fix:** `artex_install_docker` now installs `docker-cli`, checks that `docker` exists, that the daemon answers, then Compose and buildx, with a specific message for each failure. Regression test added (it fails against the V9.0 code).
* Recovery on an affected machine: `sudo apt install docker-cli`, then `bash setup.sh --only artex`.
* Not changed (pre-existing, unrelated to ARTEX): amass, theHarvester, nikto, SecLists and volatility3 are still reported as unavailable because no verifiable download exists.

## V9.0
Requested: update the program so a fresh Debian build also provides ARTEX with tools, browser, skills and MCP, a host share, Dolphin places, no screen blanking, and a dark theme.
* **New module `artex`** (+ `engine/artex.sh`, `engine/assets/artex/artex-ctl`, `Dockerfile.worker-ext`): Docker from Debian's archive, ARTEX clone/build, extended worker image (nuclei, httpx, subfinder, katana, dalfox, sqlmap, zip/unzip, 7z, file, xxd, binutils ...), Ghidra sidecar overlay, shared browser, REA MCP profile + registration, skills visible to every agent (prerequisite-gated, additive), verification. Does **not** bypass ARTEX's Task Scope gate. See `docs/ARTEX.md`.
* **New tool `artex-ctl`** installed to `~/.local/bin`: `install configure build worker-ext up down logs status wait provision verify update setup-token`. One implementation used by both the installer and you. Never sources `.env`, never prints secrets, no docker-group membership required.
* **New module `vm-integration`**: spice-vdagent, qemu-guest-agent, detection and mounting of virtiofs/9p host shares, managed `nofail` fstab block, `~/HostShare`. Host-side attachment is documented in `docs/VM-SHARING.md`.
* **New module `desktop-prefs`**: installs Dolphin, creates the XDG folders, additively merges Documents/Downloads/Music/Pictures/Videos/Desktop (and `~/HostShare`) into Dolphin's Places (`workstation-dolphin-places` to rerun). **Opt-in `--dark-mode`** (GUI checkbox, profile key `dark_mode`): Greybird-dark GTK + xfwm4, GTK3/4 prefer-dark, Qt via `QT_QPA_PLATFORMTHEME=gtk3`, or GNOME `color-scheme`. Off by default.
* **Policy change, deliberate:** the V6 "installer never touches appearance" test now allows exactly one file (`engine/desktop-prefs.sh`) to contain theme settings, requires them to be gated behind `DARK_MODE`, and still forbids any wallpaper, icon-theme or terminal-colour code anywhere. The default behaviour is unchanged.
* "Stop the screen going black" needed no new code: the V8 `power` module already disables XFCE blanking/DPMS/screensaver and sets `xset s off -dpms` at login.
* Profiles: new modules in `MODULES`, `Complete` and `Security` presets include `artex`; `dark_mode` key; `artex` requires external sources; V8 profiles still load. Disk preflight (~20 GiB under /var/lib) before an ARTEX install.
* Tests: `test_artex_ctl.sh` (fake docker/curl; 10 checks), `test_vm_integration.sh`, `test_v9_engine.sh`, `test_v9_modules.py` (14), guard test rewritten. Mutation-checked: four deliberate bugs injected into `artex-ctl` were each caught by the tests (a fifth mutation turned out to be behaviour-equivalent).
* **Not live-tested** (needs your VM): real Docker builds, the compose stack, the real ARTEX database accepting the provisioning SQL, virtiofs mounts, the GTK wizard, Dolphin and dark mode in a real session.

## V8.3
* **New** `--diagnose-kali-menu` (`engine/kali-menu-diag.sh`): one read-only report on why the Kali submenu is missing (managed files, menu XML well-formedness, shadowing menu files, XDG overrides, TryExec-hidden launchers, evidence of a --restore deleting files, last refresh failures, container presence) with a verdict. Fixture-tested only (empty and generated home); not yet run on your VM. No other behaviour changed.

## V8.2
* **New** `--diagnose-kali-apps [names] [--probe]` (`kali-app-diag.py`): one read-only, secret-filtered report for GUI apps that fail to start: launcher logs, whether the installed launcher has V8 support, container auth/service state, agent registrations, per-app desktop entry/wrapper facts and a verdict (display, no-agent, credential-or-helper, database-service, java, missing-command...). Verdict logic tested on fixture logs; not yet run against your container.

## V8.1 (hotfix)
* **Fixed** crash on the first container call of `--repair-kali-auth`
  (`TypeError: memoryview: a bytes-like object is required, not 'int'`): `run()` was
  handed `subprocess.DEVNULL` as `input`. The V8 tests used a fake container object
  that skipped this code, so it shipped. New tests (`RealSubprocessPaths`) drive the
  real `Box`/`run()`/`main()` paths (`--diagnose-only`, `--install-assets-only`, clean
  refusal) through a fake `podman`/`distrobox` on PATH and were verified to fail on
  the old code. Still simulated, not a real container: see `docs/TEST-REPORT.md`.

## V8 (this release)

### Authorization (the confirmed failure)
* **New** `engine/assets/kali-auth-repair.py` (host orchestrator, `setup.sh --repair-kali-auth`): preflight, backup, account repair, real-PAM credential test, real `pkexec /usr/bin/id -u` test on a pty (exit status **and** output `0` required), helper-arrangement sweep (current → setuid → socket + separate agent), persistence check across a container restart, final re-test, menu refresh, report. Rollback: `--rollback`.
* **Fixed** V7's blind `pwconv`, which overwrites a good shadow hash with `*` or empty (reproduced live). New `kali-account-state.py` changes only the passwd field, edits in place under the shadow lock (bind-mount safe), refuses system accounts, never prints hashes.
* **Replaced** V7.1's hash-equality "verification" with `kali-pam-check.py`, a real libpam conversation (service `polkit-1`, null passwords disallowed).
* **New** `kali-helper-mode.sh`: setuid / socket / rollback of Polkit's helper arrangement inside the container, recorded with `dpkg-statoverride`, reversible.
* **New** `kali-session-launch.sh` + `policykit-1-gnome`: a graphical Polkit agent registered for the application's logind session, lifetime tied to the application. The launcher uses it automatically after repair; without repair it falls back to the old behaviour.
* **New** `kali-auth-diag.sh`: one consolidated, secret-free diagnostic collector (`--diagnose-kali-auth`).
* **New** `--verify-kali-auth`, `--diagnose-kali-auth`, `--rollback-kali-auth`.
* Driver details found by live testing: waits for echo-off before typing (polkit flushes earlier input), answers the multi-identity chooser, types the password at most once, classifies failures.

### Launcher and browser
* Launcher: runs applications via the session launcher; keeps shell-context fix; better hints for authorization failures.
* **New** `kali-browser.sh` exported as `$BROWSER`: public http(s) → host default browser; localhost/private/IP → container Firefox with the isolated persistent profile (existing profile dir reused, never your Debian profiles); everything else refused. No `eval`; credentials-in-URL and unsafe characters refused.

### Audit
* `kali-audit.py` rewritten: static only (never executes anything). Detects invalid entries, missing executables/TryExec, duplicates, terminal mismatches, direct/indirect Polkit use and `--disable-internal-agent`, missing auth components, browser dependency kinds, required services, hardware/capability limits, unsupported elevation. `kali-audit-report.py` merges launcher logs so **confirmed-working** means a real launch ended with exit code 0.

### Native security tools
* `upstream-tools.sh` + `github-release.py`: Debian package → upstream release with published SHA-256 (fails closed, GitHub hosts only, safe extraction) → explicit explanation. Amass, Radare2 (.deb through APT), Ghidra, SecLists attempted; Nikto and theHarvester explained (no verifiable upstream artifact). Volatility 3 unchanged (pipx) with a PATH note.

### Tests
* 91 Python unit tests (was 37) + live polkit tests (`tests/live`, gated). Old password test removed with the code it tested.
* Fixed a V7.1 false pass: the appearance-guard test used `rg` in an `if`, passing silently when `rg` was missing.

### Unchanged on purpose
Module architecture, profiles, checkpoints, APT retry/IPv4 fallback, the categorised Kali menu and duplicate filtering, appearance policy (no theme/wallpaper/icon changes), rootless container, no Kali repositories on Debian.
