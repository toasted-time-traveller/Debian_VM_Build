# Troubleshooting Kali authorization (V8)

A Kali GUI app (Armitage, Ettercap, Guymager...) does not start? One command collects the
launcher logs, container state and a per-app verdict (read-only, secrets filtered):

    bash setup.sh --diagnose-kali-apps armitage ettercap    # add --probe to launch each once and capture the live error

Common verdicts: `database-service` (Metasploit/Armitage need PostgreSQL running in the
container, unrelated to Polkit), `no-agent` / `credential-or-helper` (authorization),
`display`, `java`, `missing-command`. If it reports that the installed launcher lacks V8
support, run `bash setup.sh --refresh-kali-menu`.

Start with the read-only checks; neither changes anything:

    bash setup.sh --diagnose-kali-auth   # secret-free snapshot in ~/.local/state/debian-workstation/kali-auth/
    bash setup.sh --verify-kali-auth     # real PAM check + real pkexec test of the current setup

| Symptom / report line | Meaning | What to do |
|---|---|---|
| `libpam refused the supplied credential` | Account layer: password not set, passwd field is `*`/empty, or typo | Run `--repair-kali-auth`; it normalises the account and sets the password you enter (asked twice) |
| `helper-session-mismatch` (`No session for cookie`) | Credential is fine; polkit's helper rejected the setuid pkexec agent (polkit #686) | Repair tries the setuid helper and a separate agent automatically |
| `pam-rejected-inside-helper` while PAM check passed | Credential works directly but not inside the helper context (polkit #695) | Repair moves to the setuid helper arrangement |
| `helper-not-setuid` | Helper lacks the setuid bit and the socket is off (Kali bug 9497) | Repair restores it or enables the socket |
| `No authentication agent found` | No agent for the requesting process/session | Launch through the menu (V8 launcher starts one); run `--repair-kali-auth` if `policykit-1-gnome` is missing |
| `Choose identity to authenticate as` | Several admin users in the container | Pick the number of your user; V8's test does this automatically |
| Repair ends `FAILED: credential valid in PAM, polkit helper layer still rejects` | None of the three arrangements passed | Attach the two diagnostic files (they contain no secrets) and the printed excerpt |
| Account changed unexpectedly after container restart | Podman regenerates `/etc/passwd` | V8 detects this and installs `workstation-kali-account.service` |

Undo: `bash setup.sh --rollback-kali-auth latest` restores account files, the helper
permission/socket state and removes V8's config/unit. Backups live in the container at
`/root/workstation-auth-backup.<id>`.

Reports and diagnostics are mode 600 in `~/.local/state/debian-workstation/kali-auth/`.
Launcher logs: `~/.local/state/debian-workstation/launcher-logs/`. Agent logs:
`~/.local/state/workstation-kali/` inside the container home.

Graphical dialog check (needs a human): the repair offers to run
`pkexec /usr/bin/id -u` through the session agent; a password dialog must appear.
