# Kali container authorization: investigation and design (V8)

This document separates **what was established**, **how** (live experiment, upstream
source reading, or upstream bug report), and **what remains unknown for your machine**.

## Evidence legend

* **LIVE** – I ran it for real in a disposable Linux sandbox (real libpam, real
  `/etc/shadow`, real polkitd/pkexec, real pseudo-terminal). Not Kali, not rootless
  Podman, not systemd-in-a-container.
* **SOURCE** – read in the upstream source at the stated tag/version.
* **REPORT** – stated by an upstream issue; I read it but did not reproduce it.

## Findings

### 1. V7's `pwconv` repair destroys the credential it is meant to repair (LIVE)
`pwconv` copies a non-`x` password field in `/etc/passwd` over an existing shadow
entry. With the field `*` the shadow hash becomes `*` (account locked); with an empty
field it becomes empty (passwordless). Reproduced with the real `pwconv -R` on a
scratch root (`tests/test_v8_account_pam.py::test_documents_why_blind_pwconv_is_unsafe`).
pam_unix only consults shadow when the passwd field is exactly `x`, so a `*` field
makes **every** password fail regardless of what was typed. V8 never calls `pwconv`;
`kali-account-state.py normalise` changes only the passwd field and keeps the shadow
entry.

### 2. Distrobox 1.8.1.2 deliberately blanks the rootless user's password (SOURCE)
`distrobox-init` (lines ~2344-2372, tag 1.8.1.2): on first start (`/etc/passwd.done`
absent) it sets the user's password to empty via `chpasswd -e` (falling back to
writing `user::::::::` into shadow) and removes root's; sudo is `NOPASSWD:ALL`. That
explains `passwd -S` = `NP` and why `/etc/passwd.done` exists. Distrobox therefore
assumes **no** account password in rootless containers; Polkit is the only consumer
that insists on one here.

### 3. V7.1's "verification" was not an authentication test (SOURCE, your report)
It compared the stored hash with the hash it had just generated. That proves the
write happened, not that PAM accepts it. V8 uses `kali-pam-check.py`, a real PAM
conversation (`pam_start`/`pam_authenticate`/`pam_acct_mgmt` through libpam, service
`polkit-1`, `PAM_DISALLOW_NULL_AUTHTOK`) fed from stdin (LIVE: accepts the right
password, rejects a wrong one and a locked account).

### 4. Polkit 127/128's socket-activated helper has known regressions (REPORT + SOURCE + partial LIVE)
* Debian/Kali packaging dropped the setuid bit on `polkit-agent-helper-1` in 127 and
  rely on `polkit-agent-helper.socket`; Kali's preset leaves sockets disabled
  (Kali bug 9497) so a fresh container can have **neither** helper path.
* polkit #686: pkexec's built-in text agent runs with euid 0 (setuid pkexec); the
  socket helper identifies the peer by `SO_PEERCRED` and the authentication session
  was created for uid 1000, so after a **correct** password polkitd answers
  `No session for cookie`. In my emulation of the socket (systemd-socket-activate,
  not real systemd) the helper log showed `Connection from PID …/UID 0` for the
  built-in agent and `UID 1000` for an unprivileged agent, matching that mechanism.
  My emulated helper additionally exited immediately for reasons I did not resolve, so
  **I did not reproduce #686 end to end on 128**.
* polkit #695: `pam_unix` fails inside the sandboxed helper service even though the
  same credential works directly. Needs the real systemd unit; not reproducible here.
* LIVE on polkit 124: built-in agent + correct password → `No session for cookie`
  (the pre-126 form of the same uid-mismatch bug); a separate unprivileged
  `pkttyagent` authenticates (`0`, exit 0). LIVE on polkit **128** built from tag 128
  with the setuid helper (no socket): built-in agent authenticates (`0`, exit 0).
* The 128 NEWS shows two helper security fixes (CVE-2026-4897, CVE-2026-85498);
  V8 does not pin or downgrade packages.

### 5. "No authentication agent found" (stage 3) is explained by agent matching (SOURCE)
`polkitbackendinteractiveauthority.c` (128): polkitd looks for an agent registered for
the *requesting process*, then for one registered for its *logind session*. Many Kali
wrappers (e.g. `ettercap-pkexec`) call `pkexec --disable-internal-agent`, so nothing
registers for the process; without a session agent the request fails. Processes that
are in no logind session can only ever match a per-process agent.

### 6. pkexec asks which identity to use when several users are admins (LIVE)
With two `sudo` members pkexec prints `Choose identity to authenticate as (1-2):`
before the password prompt. V8's driver answers with the container user's number.

## What V8 does about it

1. `--repair-kali-auth` snapshots secret-free diagnostics and backs up account files.
2. It fixes only the passwd field (never the hash), asks once for the container
   password, and **tests it with real PAM**. An existing working password is kept.
3. It runs a **real `pkexec /usr/bin/id -u`** in the container on a pty, typing the
   password once at the real prompt, and accepts only exit 0 with output `0`. Failures
   are classified (`helper-session-mismatch`, `pam-rejected-inside-helper`,
   `helper-not-setuid`, …).
4. If that fails it tries, in order, and re-tests each: the current arrangement;
   upstream's long-standing **setuid helper** (socket masked, bit recorded with
   `dpkg-statoverride`); the **socket helper** plus a separate unprivileged agent.
   The first that passes is kept and recorded in `/etc/workstation-kali-auth.conf`.
5. It installs a **graphical agent** (`policykit-1-gnome`) and a root-owned
   in-container launcher (`kali-session-launch.sh`) that starts the agent inside the
   same logind session as the application and keeps it while the application runs.
   The application's own Polkit policy is untouched.
6. It restarts the container to prove the repair persists (and installs a small
   boot-time normaliser only if the account regresses), re-runs the real test, and
   refreshes the Kali menu.

## Security notes

* The setuid helper is upstream's pre-127 default and applies only inside the
  rootless container. In a rootless Distrobox the container's root is your own host
  uid and `sudo` is already `NOPASSWD`; Polkit protects against nothing the user cannot
  already do there, so this is not a host boundary.
* No Polkit rules are added, nothing is made passwordless, the host D-Bus is not
  exposed, the container stays rootless and unprivileged.
* The password is held in memory, sent over stdin/pty only, and replaced by
  `<password>` in any transcript. Hashes are never printed; diagnostics are filtered.
* Everything is reversible: `bash setup.sh --rollback-kali-auth latest`.
