# Installing and upgrading (V9 / V8)

## V9 on a fresh Debian 13 VM
1. Extract, then as your normal user: `bash setup.sh --plan` (preview), then `bash setup.sh` (wizard) or `bash setup.sh --automatic`.
2. ARTEX needs ~20 GiB under /var/lib; add `--skip artex` to defer it, then later `bash setup.sh --only artex`.
3. Attach a virtiofs share in virt-manager (docs/VM-SHARING.md), then `bash setup.sh --only vm-integration`.
4. Dark theme is opt-in: add `--dark-mode` (wizard: checkbox).
5. After ARTEX: `artex-ctl verify`, `artex-ctl setup-token`, open http://127.0.0.1:8787 (docs/ARTEX.md).
Upgrading from V8.x: extract V9 anywhere and run the same commands; completed modules are not redone, existing V8 profiles load unchanged.

# V8 notes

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

Upgrading an existing V9.0.x install to V9.1.0: run `bash setup.sh --only artex`. Images that already exist are not rebuilt; the new `artex-ctl`, worker Dockerfile (unchanged) and `artex-allow-reference-domains` are installed and the task template is added. Opt out with `WSM_ARTEX_REF_TEMPLATE=0`.
