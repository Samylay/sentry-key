#!/bin/bash
# A throwaway git server on this Mac for the SentryKey demo: a real sshd on
# 127.0.0.1 with an Ed25519 host key, a bare repository, then real
# `git push`es through the SentryKey agent. Each push needs the phone's
# approval.
#
# Nothing outside a temporary folder is read or written: your ~/.ssh, your
# git configuration and the system sshd are not involved. The server runs as
# you, on this machine, and stops with the script.
#
# Usage: Scripts/demo-git-push.sh --socket <path> --key "<public key line>" [--once]
#   --socket  the agent's socket, printed by `sentrykey-agent run`
#   --key     the line printed by `sentrykey-agent pair`: the phone's public key
#   --once    push one commit and exit. Without it, each Enter pushes a new
#             commit, until Ctrl-C.
set -euo pipefail

usage() {
    sed -n '/^# Usage:/,/^set /p' "$0" | sed '$d; s/^# \{0,1\}//' >&2
    exit 2
}

socket=""
key=""
once=no
while [ $# -gt 0 ]; do
    case "$1" in
        --socket) [ $# -ge 2 ] || usage; socket="$2"; shift 2 ;;
        --key) [ $# -ge 2 ] || usage; key="$2"; shift 2 ;;
        --once) once=yes; shift ;;
        *) usage ;;
    esac
done
[ -n "$socket" ] && [ -n "$key" ] || usage
[ -S "$socket" ] || { echo "no agent socket at $socket: start sentrykey-agent run first" >&2; exit 1; }
case "$key" in
    "ecdsa-sha2-nistp256 "*) ;;
    *) echo "--key must be the ecdsa-sha2-nistp256 line printed by sentrykey-agent pair" >&2; exit 1 ;;
esac

# /tmp rather than $TMPDIR: short paths, like the other script.
work="$(mktemp -d /tmp/sentrykey-demo.XXXXXX)"
port=$((20000 + RANDOM % 20000))
sshd_pid=""
cleanup() {
    [ -n "$sshd_pid" ] && kill "$sshd_pid" 2>/dev/null || true
    rm -rf "$work"
}
trap cleanup EXIT

# The phone only signs for a server that proves itself with an Ed25519 host
# key (session-bind@openssh.com), so this server has one.
ssh-keygen -q -t ed25519 -N '' -C 'sentrykey-demo-server' -f "$work/host_key"
printf '%s\n' "$key" > "$work/authorized_keys"
cat > "$work/sshd_config" <<EOF
Port $port
ListenAddress 127.0.0.1
HostKey $work/host_key
AuthorizedKeysFile $work/authorized_keys
PidFile $work/sshd.pid
StrictModes no
UsePAM no
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
EOF

git init -q --bare --initial-branch=main "$work/demo.git"
git init -q --initial-branch=main "$work/clone"
git -C "$work/clone" config user.name "SentryKey demo"
git -C "$work/clone" config user.email "demo@example.invalid"
git -C "$work/clone" remote add origin "ssh://127.0.0.1:$port$work/demo.git"

/usr/sbin/sshd -D -e -f "$work/sshd_config" 2> "$work/sshd.log" &
sshd_pid=$!
for _ in $(seq 1 100); do
    nc -z 127.0.0.1 "$port" 2>/dev/null && break
    if ! kill -0 "$sshd_pid" 2>/dev/null; then
        echo "sshd did not start:" >&2
        cat "$work/sshd.log" >&2
        exit 1
    fi
    perl -e 'select(undef, undef, undef, 0.05)'
done

# Only the agent's key, only an Ed25519 host key, no password prompt. The
# socket goes through SSH_AUTH_SOCK, not -o IdentityAgent: git splits
# GIT_SSH_COMMAND on spaces, and the agent's default socket path has some.
export SSH_AUTH_SOCK="$socket"
export GIT_SSH_COMMAND="ssh -F /dev/null \
    -o IdentityFile=none \
    -o PreferredAuthentications=publickey -o BatchMode=yes \
    -o HostKeyAlgorithms=ssh-ed25519 \
    -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile=$work/known_hosts"

echo "Demo git server on 127.0.0.1:$port"
echo "Its host key, as the phone should show it: $(ssh-keygen -l -f "$work/host_key.pub" | awk '{print $2}')"
echo

count=0
push() {
    count=$((count + 1))
    echo "change $count, $(date '+%H:%M:%S')" > "$work/clone/demo.txt"
    git -C "$work/clone" add demo.txt
    git -C "$work/clone" commit -q -m "Demo commit $count"
    echo "git push: approve on the phone..."
    if git -C "$work/clone" push -q origin HEAD:main 2> "$work/push.log"; then
        echo "PUSHED. The server now has: $(git --git-dir="$work/demo.git" log -1 --format='%h %s' main)"
        return 0
    fi
    echo "REFUSED. git said:"
    sed 's/^/    /' "$work/push.log"
    # Undo the commit, so the next push carries the same change.
    git -C "$work/clone" reset -q --soft HEAD~1 2>/dev/null || git -C "$work/clone" update-ref -d HEAD
    count=$((count - 1))
    return 1
}

if [ "$once" = yes ]; then
    push
    exit $?
fi
while true; do
    read -r -p "Press Enter to push a commit (Ctrl-C to stop) " _
    push || true
    echo
done
