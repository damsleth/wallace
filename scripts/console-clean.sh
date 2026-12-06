#!/usr/bin/env bash
# console-clean.sh — make a captured serial-console stream readable: strips CR, NUL and other
# C0 control bytes, ANSI CSI sequences (colours, cursor moves) and OSC sequences (window titles,
# the M4 shell's OSC 3008 shell-integration markers). Keeps tabs and newlines.
#
# Usage:  scripts/console-clean.sh [file]      (stdin when no file)
#         tail -c +$OFF "$LOG" | scripts/console-clean.sh | grep -a …
#
# Read-only, needs no lease. Used by rig-wait.sh and t6040-console-cmd.sh; use it instead of
# hand-written `sed 's/\x1b…//'` filters.
exec perl -0777 -pe '
  s/\e\][^\a\e\n]*(?:\a|\e\\|(?=\n)|$)//g;  # OSC … BEL | ST (an unterminated one ends at the line end)
  s/\e\[[0-?]*[ -\/]*[@-~]//g;         # CSI
  s/\e[()#][0-9A-Za-z]//g;             # charset designations
  s/\e[^\[\]]//g;                      # any other 2-byte escape
  s/\e//g;                             # a lone trailing ESC
  tr/\x00-\x08\x0b-\x1f\x7f//d;        # remaining C0 controls incl. CR, NUL, BEL; keep \t \n
' "$@"
