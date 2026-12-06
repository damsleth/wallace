#!/usr/bin/env bash
# t6040-console-cmd.sh — run ONE shell command on the M4's Linux shell over the DebugUSB console
# (/tmp/m1n1), wait until it finishes, and print only its output, cleaned of escape codes.
#
# NEEDS THE LEASE: it writes to the rig link, so it sources rig-guard.sh (set RIG_AGENT=<handle>).
# Use it instead of `printf '…\n' > /tmp/m1n1` plus a hand-written wait and escape filter.
# Do not run it while one of your own boot scripts or proxyclient tools is using the link.
#
# Usage:
#   scripts/t6040-console-cmd.sh [opts] '<command>'
#
# Options:
#   --timeout S     give up after S seconds (default 60). The command is NOT interrupted on timeout.
#   --lines N       print at most the last N output lines (default 80; lines cut at 300 chars)
#   --fail ERE      exit 1 early when the console shows a line matching ERE, e.g. 'Kernel panic|SError'.
#                   The echoed command line is ignored; the command's own output is not.
#   --log FILE      console log a reader is appending to (default $CONLOG, else /tmp/m1n1-console.log)
#   --dev PATH      console device (default $M1N1DEVICE, else /tmp/m1n1)
#   --assume-shell  skip the "Linux booted after m1n1's last 'Running proxy'" check (for a log whose
#                   reader started after Linux was already up; look at the log first)
#
# Preconditions, checked before anything is sent (exit 2 if one fails):
#   the device exists; some process holds the log open (a reader is running); the log shows a
#   `Linux version` banner after the last `Running proxy` (shell text sent to the m1n1 proxy would
#   corrupt its wire protocol); <command> is one line and does not start an interactive program.
#
# What it sends: `<command>; printf '%s-END rc=%s\n' <token> "$?"`. The echoed command line never
# contains `<token>-END`, so only the real end marker matches. The shell's state (cwd, variables)
# carries over between calls, as with typing.
#
# Exit: 0 finished rc=0 · 3 finished rc≠0 · 1 --fail matched · 124 timeout · 2 usage or
#       precondition · 5 lease guard refused
# Output: line 1 is `console-cmd: DONE rc=<n> after <N>s offset=<end>` (or FAIL / TIMEOUT), then the
# command's output. Re-read everything with: tail -c +<offset> <log> | scripts/console-clean.sh
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
TIMEOUT=60 LINES=80 FAIL="" ASSUME=0
LOGF="${CONLOG:-/tmp/m1n1-console.log}"
DEV="${M1N1DEVICE:-/tmp/m1n1}"

usage() { sed -n '9,34p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
die() { echo "console-cmd: $*" >&2; exit 2; }
isnum() { case "$1" in ''|*[!0-9]*) return 1;; esac; }

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) TIMEOUT="${2:-}"; shift 2;;
    --lines)   LINES="${2:-}"; shift 2;;
    --fail)    FAIL="${2:-}"; shift 2;;
    --log)     LOGF="${2:-}"; shift 2;;
    --dev)     DEV="${2:-}"; shift 2;;
    --assume-shell) ASSUME=1; shift;;
    -h|--help) usage;;
    --*)       echo "console-cmd: unknown option $1" >&2; usage;;
    *)         break;;
  esac
done
[ $# -eq 1 ] || usage
CMD="$1"
isnum "$TIMEOUT" || die "--timeout needs whole seconds"
isnum "$LINES" || die "--lines needs a number"
case "$CMD" in *$'\n'*|*$'\r'*) die "one line only; join commands with ';' or '&&'";; esac
# Trim trailing blanks and ';' so the appended marker stays valid shell.
while :; do case "$CMD" in *[\ \;$'\t']) CMD="${CMD%?}";; *) break;; esac; done
[ -n "$CMD" ] || die "empty command"
case " $CMD " in
  *" less "*|*" more "*|*" vi "*|*" vim "*|*" nano "*|*" top "*|*" htop "*|*" watch "*|*" journalctl -f"*|*" tail -f"*|*" dmesg -w"*|*" dmesg --follow"*)
    die "interactive or never-ending command; use a one-shot form (journalctl --no-pager, dmesg | tail, …)";;
esac

# Lease first: everything below this line may touch the rig link.
source "$HERE/rig-guard.sh"

[ -e "$DEV" ] || die "console device $DEV does not exist (attach with t6040-debugusb-console.sh)"
[ -f "$LOGF" ] || die "console log $LOGF does not exist (pass --log, or set CONLOG)"
if command -v lsof >/dev/null 2>&1; then
  [ -n "$(lsof -t -- "$LOGF" 2>/dev/null)" ] || die "no process has $LOGF open; no reader is capturing the console, so the output would be lost"
fi
if [ $ASSUME -eq 0 ]; then
  last_off() { grep -a -b -o -- "$1" "$LOGF" 2>/dev/null | tail -1 | cut -d: -f1; }
  P=$(last_off 'Running proxy'); L=$(last_off 'Linux version ')
  [ -n "$L" ] || die "$LOGF shows no 'Linux version' banner; is Linux up on this console? (check the log, then --assume-shell)"
  [ -z "$P" ] || [ "$L" -gt "$P" ] || die "m1n1 printed 'Running proxy' after the last Linux banner: the link is in proxy mode, not a shell"
fi

TOK="CC$$x$(date +%s)$RANDOM"
SEP="; "; case "$CMD" in *'&') SEP=" ";; esac
SENT="$CMD$SEP""printf '%s-END rc=%s\\n' $TOK \"\$?\""
OFF=$(wc -c <"$LOGF" | tr -d ' ')
printf '%s\n' "$SENT" >>"$DEV" || die "write to $DEV failed"

# Wait (blocking, 1 s steps): --fail first, ignoring lines that carry the token (the echoed command
# and the end marker), then the end marker.
START=$(date +%s) WRC=124 HIT=""
while :; do
  TXT=$(tail -c +"$(( OFF + 1 ))" "$LOGF" | "$HERE/console-clean.sh")
  if [ -n "$FAIL" ]; then
    HIT=$(printf '%s\n' "$TXT" | grep -a -v -F -- "$TOK" | grep -a -E -m1 -- "$FAIL")
    [ -n "$HIT" ] && { WRC=1; break; }
  fi
  printf '%s\n' "$TXT" | grep -a -q -E -- "^$TOK-END rc=[0-9]+" && { WRC=0; break; }
  [ $(( $(date +%s) - START )) -ge "$TIMEOUT" ] && break
  sleep 1
done
AFTER=$(( $(date +%s) - START ))
END=$(wc -c <"$LOGF" | tr -d ' ')

# Output = the lines after the echoed command line, up to the end marker.
BODY=$(tail -c +"$(( OFF + 1 ))" "$LOGF" | "$HERE/console-clean.sh" | SENT="$SENT" awk -v tok="$TOK" -v max="$LINES" '
  { l[NR] = $0 }
  END {
    first = 0; end = 0; rc = ""
    for (i = 1; i <= NR; i++) if (index(l[i], tok)) {
      if (!first) first = i
      if (l[i] ~ ("^" tok "-END rc=[0-9]+")) { end = i; rc = l[i]; sub(".*rc=", "", rc); sub("[^0-9].*", "", rc); break }
    }
    s = (first && first != end) ? first + 1 : 1
    e = end ? end - 1 : NR
    sent = ENVIRON["SENT"]
    # drop leftovers of a wrapped echo: lines the sent text ends with
    while (s <= e && length(l[s]) >= 2 && substr(sent, length(sent) - length(l[s]) + 1) == l[s]) s++
    print "rc=" rc
    n = e - s + 1; if (n < 0) n = 0
    if (n > max) { print "(" n - max " earlier lines omitted)"; s = e - max + 1 }
    for (i = s; i <= e; i++) print substr(l[i], 1, 300)
  }')
RC=$(printf '%s\n' "$BODY" | head -1 | sed 's/^rc=//')
OUT=$(printf '%s\n' "$BODY" | sed 1d)

case $WRC in
  0) [ -n "$RC" ] || RC="?"
     echo "console-cmd: DONE rc=$RC after ${AFTER}s offset=$END"
     [ -n "$OUT" ] && printf '%s\n' "$OUT"
     [ "$RC" = 0 ] && exit 0 || exit 3;;
  1) echo "console-cmd: FAIL after ${AFTER}s offset=$END failed-on: $(printf '%s' "$HIT" | cut -c1-200)"
     [ -n "$OUT" ] && printf '%s\n' "$OUT"; exit 1;;
  *) echo "console-cmd: TIMEOUT after ${AFTER}s offset=$END (the command may still be running on the M4; it was not interrupted)"
     [ -n "$OUT" ] && printf '%s\n' "$OUT"; exit 124;;
esac
