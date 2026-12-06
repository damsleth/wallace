#!/usr/bin/env bash
# m4-ssh.sh — ssh from the M1 host to the M4's running Linux root with the flags that work.
#
# Use this instead of retyping the ssh line. IdentitiesOnly is required: without it the agent offers
# too many keys and sshd disconnects ("Too many authentication failures").
#
# Usage:
#   scripts/m4-ssh.sh '<remote command>'     run one command (root shell on the M4)
#   scripts/m4-ssh.sh                        interactive shell (humans only; agents always pass a command)
#   scripts/rig-wait.sh m4 '<test>'          block until a remote condition holds (see rig-wait.sh)
#
# Environment (defaults match scripts/t6040-tethered-window.sh):
#   WALLACE_M4_HOST     default root@192.0.2.12 (DHCP on the home Wi-Fi; check the router or the M4's console if it moves)
#   WALLACE_M4_KEY      default ~/.ssh/wallace_m4_ed25519, falling back to ~/.ssh/id_ed25519 if that is absent
#   WALLACE_M4_TIMEOUT  ConnectTimeout in seconds, default 8
#
# Read-only by itself. The remote command is yours; the hardware safety rules in AGENTS.md apply to it.
set -u
HOST="${WALLACE_M4_HOST:-root@192.0.2.12}"
KEY="${WALLACE_M4_KEY:-$HOME/.ssh/wallace_m4_ed25519}"
[ -f "$KEY" ] || KEY="$HOME/.ssh/id_ed25519"
exec ssh -o IdentitiesOnly=yes -i "$KEY" -o BatchMode=yes -o ConnectTimeout="${WALLACE_M4_TIMEOUT:-8}" "$HOST" "$@"
