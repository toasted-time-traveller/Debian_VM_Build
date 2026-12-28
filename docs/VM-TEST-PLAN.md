# VM acceptance checklist (needed before calling V8 production-ready)

Fresh Debian 13 XFCE VM (and repeat on GNOME), snapshot first.

1. `bash setup.sh --plan`; `bash setup.sh --automatic` (or wizard); confirm theme, icons, wallpaper unchanged.
2. `bash setup.sh --diagnose-kali-auth` → file exists, mode 600, no hashes (`grep -c '\$6\$\|\$y\$'` = 0).
3. `bash setup.sh --repair-kali-auth`. Expected report lines: `[PAM] … accepted`, `[LIVE] helper=… exit 0, output "0"`, final `[LIVE] … after restart`, `[STATIC] … refreshed`.
4. `bash setup.sh --verify-kali-auth` passes; `--rollback-kali-auth latest` then `--repair-kali-auth` again works.
5. Menu: launch Burp, Wireshark, ExploitDB (host browser), then Ettercap, Armitage, Guymager: a graphical password dialog must appear; wrong password must fail; right one must start the app.
6. Inside the container: `loginctl list-sessions`, `journalctl -t polkitd | grep -i 'Registered Authentication Agent'` shows a `unix-session:` registration while an app runs.
7. `bash setup.sh --audit-kali`: report groups sane; compare a few "structurally valid" entries by launching them.
8. Reboot the host; repeat 5.
If any step fails, run `--diagnose-kali-auth` and send the file (it contains no secrets).

# V9 additions (run on a fresh Debian 13 XFCE VM, snapshot first)

9. `bash setup.sh --plan` then `bash setup.sh --only vm-integration,desktop-prefs`: no errors; `bash setup.sh --verify` lists shares. With a virtiofs share attached (docs/VM-SHARING.md): file created on the host appears in `~/HostShare/<tag>` and vice versa; reboot with the share removed from the VM still boots (nofail).
10. Open Dolphin once, close it, run `workstation-dolphin-places`: Documents, Downloads, Music, Pictures, Videos, Desktop appear in the Places panel; existing entries unchanged.
11. `bash setup.sh --only desktop-prefs --dark-mode`, log out/in: XFCE, GTK apps and Dolphin dark; wallpaper, icons and terminal colours unchanged. Without `--dark-mode` nothing about appearance changes.
12. `bash setup.sh --only artex` (needs 20 GiB free, 8 GiB RAM advised): `artex-ctl verify` exits 0. Read its output: all four images + `artex-worker-ext:local`, services postgres/artex/artex-runner/ghidra running, every worker tool present, skills count > 12.
13. `artex-ctl setup-token`, open http://127.0.0.1:8787, finish setup, set an LLM key. Create a task against a target YOU OWN with an approved Task Scope. Confirm: a worker can run `nmap`, `nuclei -version`, `zip -v`; the Ghidra skill answers on a sample ELF; the shared browser opens in *Function > Browser*; the Pentester agent can be started.
14. Re-run `bash setup.sh --only artex`: no rebuilds of existing images, no changed `.env` secrets, user-disabled skills stay disabled.
16. (V9.1.0) `artex-ctl verify` must now show a line for the task template (`OK`). In the panel: Tasks -> New task -> pick *Authorised assessment + CVE/Exploit-DB lookups*; the goal/description fill in and four intercept rules appear. Create the task, then `curl`-free check: the task's egress view (or `GET /api/tasks/<id>/egress`) should list `cve.mitre.org nvd.nist.gov exploit-db.com raw.githubusercontent.com` and `allow_rule_count` 4. **This is the first real test of the template; record the result.**
17. (V9.1.0) In that task ask an agent to fetch a CVE page from `cve.mitre.org`. Expected: it works. A site NOT in the four, or the template not used: `egress denied ... not in task scope` (correct behaviour).
18. (V9.1.0) `nmap -sV` inside a worker is refused by design (connect-scan stand-in); confirm `nmap -sT -Pn -p 22,80,443 <your target>` works instead.
19. (V9.1.0) `artex-ctl worker-ext --force` on a spare moment: a progress line should print about every 30 s and a total time at the end.
15. If the old "context deadline exceeded" returns: `artex-ctl logs artex-runner` and send the output (it contains no secrets unless you added them).
