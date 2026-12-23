# Programs you install for yourself, such as Claude Code (wallace extras), are found without a line in your own shell files.
# Every login shell reads this, and the desktop starts from one.
case :$PATH: in *":$HOME/.local/bin:"*) ;; *) PATH=$HOME/.local/bin:$PATH ;; esac
