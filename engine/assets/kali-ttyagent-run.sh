#!/bin/sh
# Run COMMAND with a SEPARATE, unprivileged text authentication agent
# (pkttyagent) registered for this shell.  Used to prove that polkit's
# built-in setuid text agent (issue #686) is what fails, not the credential.
# pkexec treats its parent process as the subject, so the agent is registered
# for this shell and COMMAND runs as its child.  Needs a controlling terminal.
set -u
[ $# -gt 0 ] || exit 2
command -v pkttyagent >/dev/null 2>&1 || { echo 'pkttyagent not installed' >&2; exit 127; }
d=$(mktemp -d) || exit 1
trap 'kill "${agent:-0}" 2>/dev/null; rm -rf "$d"' EXIT
mkfifo "$d/ready"
pkttyagent --process "$$" --notify-fd 3 3>"$d/ready" &
agent=$!
if ! timeout 8 head -c1 "$d/ready" >/dev/null 2>&1; then
    echo 'pkttyagent did not register in time' >&2
    exit 126
fi
"$@"
