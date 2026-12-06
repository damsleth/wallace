#!/usr/bin/env bash
# rig-wait.sh — block until ONE condition holds, then print one summary line and a short excerpt.
#
# WHY: an agent that polls with `sleep N; tail log` loops re-reads its whole session context on
# every poll (harness review 2026-11-08: ~250 polling calls at ~440k tokens of context each in 30
# days). One rig-wait call replaces the loop. It is READ-ONLY: it touches no rig state, needs no
# lease, and is safe while another agent holds the rig.
#
# Usage:
#   scripts/rig-wait.sh [opts] log <file> <ERE>      until <file> (cleaned, see below) has a line matching ERE
#   scripts/rig-wait.sh [opts] file <path> [ERE]     until <path> exists non-empty (and has a line matching ERE)
#   scripts/rig-wait.sh [opts] gone <pgrep-pattern>  until no process matches `pgrep -f <pattern>`
#   scripts/rig-wait.sh [opts] container <name>      until podman container <name> is not running; prints its exit code
#   scripts/rig-wait.sh [opts] m4 [<remote command>] until `scripts/m4-ssh.sh <remote command>` exits 0
#                                                    (default command `true`, i.e. until the M4 answers ssh)
#   scripts/rig-wait.sh [opts] lease-free            until no unexpired rig lease is held
#
# Options (before the kind):
#   --timeout S  give up after S seconds (default 540, which fits one 10-minute agent tool call;
#                0 = check once). For longer waits run it as a background task and wait for the
#                completion notification instead of polling it.
#   --every S    poll interval in seconds (default 5; 15 for m4)
#   --fail ERE   log/file: stop early with exit 1 when a line matches ERE, checked before the
#                success pattern (e.g. --fail 'Kernel panic|Internal error|SError|Unable to handle')
#   --new        log: only consider bytes appended after rig-wait starts
#   --from N     log: only consider bytes from offset N (the summary prints offset=<end> to chain waits)
#   --lines N    excerpt lines printed after the summary (default 5; lines are cut at 300 chars)
#
# Exit: 0 condition met · 1 --fail matched (or the m4/container probe errored) · 124 timeout · 2 usage
# Output: line 1 is always `rig-wait: MET|FAIL|TIMEOUT <kind> after <N>s ...`.
# log/file text is cleaned by scripts/console-clean.sh (CR, NUL, ANSI/OSC escapes removed) before
# matching and printing; --from/offset= are raw byte offsets into the file.
#
# Examples:
#   scripts/rig-wait.sh --new --fail 'Kernel panic|Internal error' log "$OUT/dcuart-console.log" 'login:|SMPTEST (PASS|FAIL)'
#   scripts/rig-wait.sh --timeout 3000 container kbuild-aurora73-p3     # as a background task
#   scripts/rig-wait.sh m4 'test -f /root/5047/power.end'
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
RIG_ROOT="${RIG_ROOT:-$HOME/code/wallace/.rig}"
TIMEOUT=540 EVERY="" FAIL="" NEW=0 FROM="" LINES=5

usage() { sed -n '9,32p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) TIMEOUT="${2:-}"; shift 2;;
    --every)   EVERY="${2:-}"; shift 2;;
    --fail)    FAIL="${2:-}"; shift 2;;
    --new)     NEW=1; shift;;
    --from)    FROM="${2:-}"; shift 2;;
    --lines)   LINES="${2:-}"; shift 2;;
    -h|--help) usage;;
    --*)       echo "rig-wait: unknown option $1" >&2; usage;;
    *)         break;;
  esac
done
[ $# -ge 1 ] || usage
KIND="$1"; shift
isnum() { case "$1" in ''|*[!0-9]*) return 1;; esac; }
isnum "$TIMEOUT" || { echo "rig-wait: --timeout needs whole seconds" >&2; exit 2; }
[ -z "$EVERY" ] && { [ "$KIND" = m4 ] && EVERY=15 || EVERY=5; }
isnum "$EVERY" && [ "$EVERY" -ge 1 ] || { echo "rig-wait: --every needs whole seconds >= 1" >&2; exit 2; }
isnum "$LINES" || { echo "rig-wait: --lines needs a number" >&2; exit 2; }

START=$(date +%s)
elapsed() { echo $(( $(date +%s) - START )); }
excerpt() { cut -c1-300 | tail -n "$LINES"; }
fsize() { if [ -f "$1" ]; then wc -c <"$1" | tr -d ' '; else echo 0; fi; }

# Text of a file from byte offset $2 (0-based), cleaned by console-clean.sh (CR, NUL, C0 controls,
# ANSI CSI and OSC sequences removed). Patterns and excerpts both see this cleaned text, so `^…`
# anchors work even when the shell prefixes a line with an OSC marker. Offsets stay raw byte offsets.
region() { tail -c +"$(( $2 + 1 ))" "$1" 2>/dev/null | "$HERE/console-clean.sh"; }

# Generic loop: probe returns 0 = met, 1 = fail, 3 = not yet. Probe sets DETAIL / writes EXCERPT_FILE.
EXCERPT_FILE="$(mktemp -t rig-wait.XXXXXX)"
trap 'rm -f "$EXCERPT_FILE"' EXIT
DETAIL=""
run() {
  local rc
  while :; do
    : >"$EXCERPT_FILE"
    "$@"; rc=$?
    if [ $rc -eq 0 ]; then echo "rig-wait: MET $KIND after $(elapsed)s${DETAIL:+ $DETAIL}"; excerpt <"$EXCERPT_FILE"; exit 0; fi
    if [ $rc -eq 1 ]; then echo "rig-wait: FAIL $KIND after $(elapsed)s${DETAIL:+ $DETAIL}"; excerpt <"$EXCERPT_FILE"; exit 1; fi
    if [ "$(elapsed)" -ge "$TIMEOUT" ]; then
      echo "rig-wait: TIMEOUT $KIND after $(elapsed)s${DETAIL:+ $DETAIL}"; excerpt <"$EXCERPT_FILE"; exit 124
    fi
    sleep "$EVERY"
  done
}

# log/file: match FAIL first, then the success pattern, in the selected region.
match_region() { # $1 file $2 offset $3 success-ERE (may be empty = non-empty is enough)
  local f="$1" off="$2" pat="$3" end hit
  end=$(fsize "$f")
  DETAIL="offset=$end"
  if [ -n "$FAIL" ]; then
    hit=$(region "$f" "$off" | grep -a -n -E -m1 -- "$FAIL")
    if [ -n "$hit" ]; then
      DETAIL="offset=$end failed-on: $(printf '%s' "$hit" | cut -c1-200)"
      region "$f" "$off" >"$EXCERPT_FILE"; return 1
    fi
  fi
  if [ -n "$pat" ]; then
    hit=$(region "$f" "$off" | grep -a -n -E -m1 -- "$pat")
    [ -n "$hit" ] || { region "$f" "$off" >"$EXCERPT_FILE"; return 3; }
    DETAIL="offset=$end matched: $(printf '%s' "$hit" | cut -c1-200)"
  fi
  region "$f" "$off" >"$EXCERPT_FILE"; return 0
}

case "$KIND" in
  log)
    [ $# -eq 2 ] || usage
    LOGF="$1"; PAT="$2"
    if [ -n "$FROM" ]; then isnum "$FROM" || usage; OFF="$FROM"
    elif [ $NEW -eq 1 ]; then OFF=$(fsize "$LOGF")
    else OFF=0; fi
    probe_log() { [ -f "$LOGF" ] || { DETAIL="(no file yet: $LOGF)"; return 3; }; match_region "$LOGF" "$OFF" "$PAT"; }
    run probe_log;;
  file)
    [ $# -ge 1 ] && [ $# -le 2 ] || usage
    P="$1"; PAT="${2:-}"
    probe_file() { [ -s "$P" ] || { DETAIL="(empty or missing: $P)"; return 3; }; match_region "$P" 0 "$PAT"; }
    run probe_file;;
  gone)
    [ $# -eq 1 ] || usage
    PAT="$1"
    probe_gone() {
      # Not pgrep: rig-wait's own process (and its subshells) carry the pattern in argv.
      local pids; pids=$(ps -axo pid=,command= | PAT="$PAT" awk '$0 ~ ENVIRON["PAT"] && $0 !~ /rig-wait\.sh/ {printf "%s ", $1}')
      [ -z "$pids" ] && { DETAIL="(no process matches)"; return 0; }
      DETAIL="(still running: $pids)"; return 3
    }
    run probe_gone;;
  container)
    [ $# -eq 1 ] || usage
    C="$1"
    command -v podman >/dev/null 2>&1 || { echo "rig-wait: podman not found" >&2; exit 2; }
    # A misspelled name must not read as "already finished".
    podman inspect "$C" >/dev/null 2>&1 || { echo "rig-wait: no such container '$C' (podman ps -a)" >&2; exit 2; }
    probe_container() {
      local st; st=$(podman inspect --format '{{.State.Status}} {{.State.ExitCode}}' "$C" 2>/dev/null)
      if [ -z "$st" ]; then DETAIL="(container gone; started with --rm? check its log)"; return 0; fi
      case "$st" in
        running*|created*|paused*|restarting*) DETAIL="(status: $st)"; return 3;;
        *) DETAIL="(status/exit: $st)"; [ "${st##* }" = 0 ] && return 0 || return 1;;
      esac
    }
    run probe_container;;
  m4)
    REMOTE="${*:-true}"
    probe_m4() {
      "$HERE/m4-ssh.sh" "$REMOTE" >"$EXCERPT_FILE" 2>&1
      local rc=$?
      DETAIL="(remote: $(printf '%s' "$REMOTE" | cut -c1-80); last rc=$rc)"
      [ $rc -eq 0 ] && return 0
      return 3
    }
    run probe_m4;;
  lease-free)
    [ $# -eq 0 ] || usage
    probe_lease() {
      local lf="$RIG_ROOT/lease.env" exp holder
      [ -f "$lf" ] || { DETAIL="(no lease)"; return 0; }
      exp=$(sed -n 's/^EXPIRY=//p' "$lf" | head -1); holder=$(sed -n 's/^HOLDER=//p' "$lf" | head -1)
      if isnum "$exp" && [ "$exp" -le "$(date +%s)" ]; then DETAIL="(lease by $holder expired)"; return 0; fi
      DETAIL="(held by $holder)"; return 3
    }
    run probe_lease;;
  *) echo "rig-wait: unknown kind '$KIND'" >&2; usage;;
esac
