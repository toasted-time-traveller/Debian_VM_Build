# Installing and upgrading (V8)

## In-place upgrade of an existing Debian + Kali installation (no rebuild)

1. Extract the V8 ZIP anywhere and `cd` into it. Use your normal desktop user, in a
   terminal (not root, not sudo).
2. `bash setup.sh --repair-kali-auth`
3. Enter the container password once (your existing one, or the new one to set; you
   are asked to repeat only if it must be set). Your Debian password is never used.
4. Wait: the tool backs up, repairs, tests with real PAM and real pkexec, restarts the
   container once, re-tests, refreshes the Kali menu and prints a report. A graphical
   dialog test is offered at the end.

Options: `--diagnose-only`, `--verify-only`, `--mode setuid|socket`, `--reset-password`,
`--no-restart-check`, `--skip-gui-test`, `--no-gui-agent`, `--no-menu-refresh`,
`--rollback ID|latest`. The container is never deleted or recreated.

Menu only: `bash setup.sh --refresh-kali-menu`. Compatibility report:
`bash setup.sh --audit-kali`.

## Fresh installation

`bash setup.sh` (wizard) or `bash setup.sh --automatic` as before. The Kali module now
also installs the V8 helper scripts and the graphical agent package, but authorization
needs a password, so finish with `bash setup.sh --repair-kali-auth` in a terminal.

## Native tools Debian does not package

Tried in order: Debian package → verified upstream release (SHA-256 published by the
project; refused otherwise) → an explicit explanation in the results. Amass, Radare2,
Ghidra and SecLists are attempted from upstream releases and installed only if the
release publishes a SHA-256 (not live-tested: GitHub's API rate-limited my sandbox); Nikto and theHarvester are
not installed automatically because upstream publishes no verifiable artifact (see
installation results for the reason). Use `--no-external` to forbid all of this.
