#!/bin/sh
# Run a command inside the container's logind session together with a
# graphical Polkit authentication agent registered for THAT session.
#
# Why: polkitd matches an authentication request first to an agent registered
# for the requesting process, then to an agent registered for the requesting
# process's logind session.  Many Kali wrappers call `pkexec
# --disable-internal-agent`, so without a session agent they fail with
# "No authentication agent found".  A separate unprivileged agent also avoids
# polkit 127/128 issue #686 (pkexec's built-in setuid agent vs. the
# socket-activated helper).  The original application's Polkit policy is not
# modified: the agent only asks the user for the container account password.
#
# Usage: kali-session-launch.sh [--check] [--] COMMAND [ARGS...]
set -u
CONF=/etc/workstation-kali-auth.conf
AGENT=none; AGENT_BIN=; HELPER_MODE=unknown
if [ -r "$CONF" ]; then
    while IFS='=' read -r k v; do
        case "$k" in
            AGENT) case "$v" in gui|none) AGENT=$v ;; esac ;;
            AGENT_BIN) case "$v" in /usr/*) AGENT_BIN=$v ;; esac ;;
            HELPER_MODE) case "$v" in setuid|socket) HELPER_MODE=$v ;; esac ;;
        esac
    done < "$CONF"
fi

session_id() {
    sid=$(sed -n 's|.*/session-\([A-Za-z0-9]*\)\.scope.*|\1|p' /proc/self/cgroup 2>/dev/null | head -1)
    [ -n "$sid" ] || sid=${XDG_SESSION_ID:-}
    printf '%s' "$sid"
}

if [ "${1:-}" = --check ]; then
    printf 'SESSION_ID=%s\nAGENT=%s\nAGENT_BIN=%s\nHELPER_MODE=%s\nDISPLAY_PRESENT=%s\nTTY=%s\n' \
        "$(session_id)" "$AGENT" "$AGENT_BIN" "$HELPER_MODE" \
        "$([ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ] && echo yes || echo no)" "$([ -t 0 ] && echo yes || echo no)"
    exit 0
fi
[ "${1:-}" = -- ] && shift
[ $# -gt 0 ] || { echo 'usage: kali-session-launch.sh [--] COMMAND [ARGS...]' >&2; exit 2; }

agent_pid=
# comm may contain spaces/parentheses: split after the LAST ") ".
stat_of() {
    read -r line < "/proc/$1/stat" 2>/dev/null || return 1
    rest=${line##*) }
    # shellcheck disable=SC2086
    set -- $rest
    STAT_STATE=$1; STAT_PPID=$2
}
logdir=${XDG_STATE_HOME:-$HOME/.local/state}/workstation-kali
cleanup() { [ -n "$agent_pid" ] && kill "$agent_pid" 2>/dev/null; return 0; }
trap cleanup EXIT
trap 'cleanup; exit 143' TERM HUP INT

# Terminal launches use pkexec's own text agent; graphical launches need a
# session agent.  Never start a second agent where one already serves us.
if [ "$AGENT" = gui ] && [ -x "$AGENT_BIN" ] && [ ! -t 0 ] && [ -n "${DISPLAY:-}${WAYLAND_DISPLAY:-}" ]; then
    sid=$(session_id)
    if [ -z "$sid" ]; then
        echo 'workstation: no logind session for this launch; Polkit cannot associate a graphical agent. Run --repair-kali-auth.' >&2
    else
        mkdir -p "$logdir" && chmod 700 "$logdir"
        find "$logdir" -name 'agent-*.log' -mtime +7 -delete 2>/dev/null
        log="$logdir/agent-$sid-$$.log"
        ( umask 077; : > "$log" )
        "$AGENT_BIN" >"$log" 2>&1 &
        agent_pid=$!
        i=0
        while [ $i -lt 8 ]; do
            sleep 0.25; i=$((i+1))
            kill -0 "$agent_pid" 2>/dev/null || break
        done
        if kill -0 "$agent_pid" 2>/dev/null && ! grep -qiE 'cannot register|failed to|error' "$log"; then
            echo "workstation: authentication agent running for session $sid (pid $agent_pid)" >&2
        else
            echo "workstation: authentication agent did not start; see $log" >&2
            agent_pid=
        fi
    fi
fi

"$@"
rc=$?

# If an agent serves this session, keep it until the session's other
# processes (applications that daemonised) have finished, so a detached GUI
# keeps a working agent.  Bounded to 12 hours; skipped without a cgroup view.
if [ -n "$agent_pid" ]; then
    cg=$(sed -n 's|^0::||p' /proc/self/cgroup 2>/dev/null | head -1)
    procs=/sys/fs/cgroup$cg/cgroup.procs
    if [ -r "$procs" ]; then
        ignore=" $$ $agent_pid "
        p=$$
        while [ "$p" -gt 1 ] 2>/dev/null; do
            stat_of "$p" || break
            p=$STAT_PPID
            [ -n "$p" ] || break
            ignore="$ignore$p "
        done
        waited=0
        while [ $waited -lt 43200 ]; do
            others=0
            for pid in $(cat "$procs" 2>/dev/null); do
                case "$ignore" in *" $pid "*) continue ;; esac
                stat_of "$pid" || continue
                [ "$STAT_STATE" = Z ] && continue
                others=$((others+1))
            done
            [ "$others" -eq 0 ] && break
            sleep 2; waited=$((waited+2))
        done
    fi
fi
exit "$rc"
