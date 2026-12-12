# Changelog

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
