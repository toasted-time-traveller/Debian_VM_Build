#!/bin/sh
# Runs only inside the selected container as its root, with password on stdin.
set -eu
user=$1
case "$user" in ''|*[!a-zA-Z0-9_-]*) exit 2;; esac
# Generate a salted SHA-512 crypt hash without passing credentials in argv.
# chpasswd -e avoids the PAM password-changing path that previously returned
# success without storing a usable password. PAM authentication stays unchanged.
hash=$(openssl passwd -6 -stdin)
case "$hash" in '$6$'*) ;; *) echo 'Password hash generation failed.' >&2; exit 1;; esac
printf '%s:%s\n' "$user" "$hash" | chpasswd -e
# Verify the exact stored hash, not merely the P status flag. Never print it.
actual=$(getent shadow "$user" | cut -d: -f2)
[ "$actual" = "$hash" ] || { echo 'Stored password verification failed.' >&2; exit 1; }
unset hash actual
