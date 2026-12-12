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
