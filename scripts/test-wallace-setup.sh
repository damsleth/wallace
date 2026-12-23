#!/usr/bin/env bash
# test-wallace-setup.sh [path of wallace-setup]: offline test of `wallace setup`, on macOS and Linux.
# Every case gets an empty HOME and local bare repositories in a temporary folder; gum, gh, nmcli and ssh-keygen are
# stand-ins. So are the programs that change a system, before the first sign-in: test-wallace-setup-qemu.py has the real ones. Needs git, stow 2.4 and perl, and bash 3.2 or later, which macOS has. No network; writes
# nothing outside the temporary folder.
set -u
setup=${1:-$(cd "$(dirname "$0")" && pwd)/pkg/wallace-release/root/usr/lib/wallace/wallace-setup}
for c in git stow perl; do command -v $c > /dev/null || { echo "FAIL: $c is not installed"; exit 2; }; done
[ -x "$setup" ] || { echo "FAIL: no $setup"; exit 2; }
T=$(cd "$(mktemp -d "${TMPDIR:-/tmp}/setup-test.XXXXXX")" && pwd -P) && [ -d "$T/" ] || exit 2
trap 'rm -rf "${T:?}"' EXIT
setup=$(cd "$(dirname "$setup")" && pwd)/${setup##*/}; cd "$T" || exit 2      # git config must not read the repository we were started in
export GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
unset XDG_CONFIG_HOME STOW_DIR
bad=0
ok() { if eval "$2"; then echo "  ok   $1"; else echo "  FAIL $1"; bad=1; sed 's/^/       | /' "$T/out"; fi; }

# ---- stand-ins; each writes its arguments to $T/calls ----
mkdir "$T/bin"
# gum: one line of $T/keys per question. choose takes the option that starts with the line ("a|b" picks two);
# <esc> is Esc, no line left is Ctrl-C. An answer that is not on offer stops the run with exit 9.
cat > "$T/bin/gum" <<'X'
#!/bin/bash
printf 'gum %s\n' "$*" >> "$T/calls"
[ "$1" != pager ] || { cat >&2; exit 0; }
IFS= read -r key < "$T/keys" || exit 130
sed 1d "$T/keys" > "$T/keys.new"; mv "$T/keys.new" "$T/keys"
[ "$key" != "<esc>" ] || exit 1
[ "$1" = choose ] || { printf '%s\n' "$key"; exit 0; }
opts=$(cat); IFS='|' read -ra want <<< "$key"
for w in "${want[@]}"; do
    while IFS= read -r o; do case $o in "$w"*) printf '%s\n' "$o"; continue 2 ;; esac; done <<< "$opts"
    echo "not on offer: $w" >&2; exit 9
done
X
cat > "$T/bin/gh" <<'X'
#!/bin/bash
printf 'gh %s\n' "$*" >> "$T/calls"
[ "${DO_NOT_TRACK:-}" = 1 ] || echo 'SECRET: gh reports usage' >> "$T/calls"
case "$1 $2" in
    "auth token") cat "$HOME/.config/gh/hosts.yml" 2>/dev/null ;;
    "auth login") mkdir -p "$HOME/.config/gh"; echo gho_SECRETTOKEN > "$HOME/.config/gh/hosts.yml" ;;
    "auth status") echo "Logged in to github.com account ada ($HOME/.config/gh/hosts.yml)" ;;
    "api user") echo 123+ada@users.noreply.github.com ;;
esac
X
cat > "$T/bin/nmcli" <<'X'
#!/bin/bash
printf 'nmcli %s\n' "$*" >> "$T/calls"
case "$*" in
    "networking connectivity check") cat "$T/net" ;;
    *"TYPE device") echo wifi; echo loopback ;;
    *"wifi list"*) printf 'Home net\nHome net\n\n--ask\nbad\033[2Jname\n' ;;
    "--ask device wifi connect "*) read -r pw; [ "$pw" = WIFISECRET ] ;;
esac
X
cat > "$T/bin/ssh-keygen" <<'X'
#!/bin/bash
printf 'ssh-keygen %s\n' "$*" >> "$T/calls"
while [ $# -gt 1 ]; do [ "$1" != -f ] || f=$2; shift; done
echo PRIVATEKEY > "$f"; echo "ssh-ed25519 AAAA wallace" > "$f.pub"
X
# git: the real one, but in the "private" case a copy needs a GitHub sign-in first.
cat > "$T/bin/git" <<X
#!/bin/bash
case " \$* " in *" clone "*)
    [ ! -e "$T/private" ] || [ -e "\$HOME/.config/gh/hosts.yml" ] ||
        { echo "fatal: could not read Username for 'https://github.com': terminal prompts disabled" >&2; exit 128; } ;;
esac
exec "$(command -v git)" "\$@"
X
# The system: each notes its arguments. What a power cut leaves is in $T/root; "aurora" is Aurora's part, with one password.
cat > "$T/bin/sys" <<'X'
#!/bin/bash
n=${0##*/}; printf '%s %s\n' "$n" "$*" >> "$T/calls"; R=$T/root
[ ! -e "$T/fail-$n" ] || { rm "$T/fail-$n"; exit 1; }
case $n in
    sudo) exec "$@" ;;
    systemd-cat) shift 2; exec "$@" ;;
    localectl) case "$*" in
        *set-keymap*) sed -i.bak "s/^KEYMAP=.*/KEYMAP=${*: -1}/" "$R/etc/vconsole.conf" ;;
        *set-locale*) shift     # as systemd-localed: what is not named stays, and what equals LANG goes
            { cat "$R/etc/locale.conf"; printf '%s\n' "$@"; } | awk -F= '{ v[$1] = $2 } END { print "LANG=" v["LANG"]
                for (k in v) if (k != "LANG" && v[k] != v["LANG"]) print k "=" v[k] }' > "$R/new" && mv "$R/new" "$R/etc/locale.conf" ;; esac ;;
    timedatectl) case $1 in list-timezones) printf 'Europe/Copenhagen\nEurope/Oslo\n' ;; *) [ "$2" != Mars/Base ] ;; esac ;;
    getent) case "$1 ${2:-}" in "passwd ") cat "$R/etc/passwd" ;; *) grep "^$2:" "$R/etc/$1" ;; esac ;;
    useradd) echo "${*: -1}:x:1000:1000:$5:/home/x:$3" >> "$R/etc/passwd" ;;
    chpasswd) cat > "$R/etc/shadow" ;;
    passwd) if [ -s "$R/etc/shadow" ]; then echo "$2 P"; else echo "$2 L"; fi ;;
    lsinitcpio) mkdir -p etc; cp "$2" etc/vconsole.conf ;;
    cryptsetup) case $1 in
        open) [ -e "$R/slot1" ] || exit 1; [ "$(cat)" = "$(cat "$R/slot1")" ] || exit 2 ;;
        luksKillSlot) rm "$R/slot1" ;; esac ;;
    aurora-firstboot) case $1 in
        --sync-initrd-keymap) [ -e "$T/stuck" ] || cp "$R/etc/vconsole.conf" "$R/boot/initramfs-x.img" ;;
        --rekey) [ "$(cat "$R/run/aurora-firstboot/user")" = "$(tail -1 "$R/etc/passwd" | cut -d: -f1)" ] && [ -s "$R/etc/shadow" ] || exit 1
            [ -n "$(find "$R/run/aurora-firstboot" -maxdepth 1 -name password -perm 600)" ] && [ -n "$(find "$R/run/aurora-firstboot" -maxdepth 0 -perm 700)" ] || exit 1
            cp "$R/run/aurora-firstboot/password" "$R/slot1"; [ ! -e "$T/fail-rekey" ] || { rm "$T/fail-rekey"; exit 1; }
            echo rekeyed > "$R/var/lib/aurora/firstboot/disk-rekeyed" ;; esac ;;
esac
X
for c in sudo systemd-cat localectl timedatectl hostnamectl loadkeys getent useradd usermod mkhomedir_helper chpasswd passwd lsinitcpio cryptsetup logger modinfo systemctl fprintd-enroll; do
    ln -s sys "$T/bin/$c"
done
chmod +x "$T/bin/"*

# ---- helpers ----
new() {
    echo "$1"; H=$T/home; MODE=1 CD=$T
    rm -rf "${T:?}/home" "${T:?}/src" "${T:?}/PWNED" "${T:?}/private" "${T:?}/dots.git" "${T:?}/priv.git" "${T:?}/evil.git" "${T:?}/sub.git"
    mkdir -p "$H" "$T/src"; : > "$T/calls"; : > "$T/keys"; : > "$T/answers"; echo full > "$T/net"
}
put() { mkdir -p "$(dirname "$1")"; printf '%s\n' "$2" > "$1"; }                # put <file> <text>
repo() { (cd "$T/src/$1" && git init -q && git add -A && git commit -qm x) && git clone -q --bare "$T/src/$1" "$T/$1.git"; }
dots() {
    put "$T/src/dots/zsh/.zshrc" "repo zshrc"; put "$T/src/dots/zsh/.config/zsh/a b(c)+.zsh" x
    put "$T/src/dots/nvim/.config/nvim/init.lua" y; repo dots
}
wset() {
    (cd "$CD" && env PATH="$T/bin:$PATH" T="$T" HOME="$H" WALLACE_SETUP_TEST="$MODE" "$setup" "$@" --answers "$T/answers") > "$T/out" 2>&1; rc=$?
}
# A disk that encrypted itself, no owner yet, the image's Norwegian keyboard.
machine() {
    M=$T/root; rm -rf "${T:?}/root" "$T"/fail-* "$T/stuck"; mkdir -p "$M"/{etc/wallace,boot/omarchy,run,var/lib/aurora/firstboot,usr/lib/aurora}
    printf 'KEYMAP=no-mac\nXKBLAYOUT=no\n' > "$M/etc/vconsole.conf"; cp "$M/etc/vconsole.conf" "$M/boot/initramfs-x.img"
    printf '# pam_env\nLANG=en_US.UTF-8\nLC_TIME=en_DK.UTF-8\n' > "$M/etc/environment"; tail -2 "$M/etc/environment" > "$M/etc/locale.conf"; printf 'phase=configured\npartition=p\n' > "$M/boot/omarchy/encrypt.state"
    printf 'root:x:0:0::/root:/bin/bash\naudio:x:900:900::/:/usr/bin/nologin\n' > "$M/etc/passwd"; echo wheel:x:998: > "$M/etc/group"
    ln -s "$T/bin/sys" "$M/usr/lib/aurora/aurora-firstboot"; export WALLACE_SETUP_ROOT=$M; MODE=ask
}
called() { grep -qxF -- "$1" "$T/calls"; }
order() { local a b; a=$(grep -n -m1 -- "$1" "$T/calls") b=$(grep -n -m1 -- "$2" "$T/calls"); [ -n "$a" ] && [ -n "$b" ] && [ "${a%%:*}" -lt "${b%%:*}" ]; }
answers() { printf '%s\n' "$@" > "$T/answers"; }
keys() { printf '%s\n' "$@" > "$T/keys"; }
said() { grep -qF -- "$1" "$T/out"; }
is_link() { [ -L "$H/$1" ] && [ "$(cat "$H/$1")" = "$2" ]; }
empty() { [ -z "$(ls -A "$1" 2>/dev/null)" ]; }
clean_repo() { [ -z "$(git -C "$1" status --porcelain)" ]; }
back() { cat "$H"/.local/state/wallace/backup/*/"$1" 2>/dev/null; }
tree() {
    (cd "$H" && find . -not -name setup.log -print0 | sort -z | while IFS= read -r -d '' f; do
        if [ -L "$f" ]; then echo "$f -> $(readlink "$f")"; elif [ -f "$f" ]; then echo "$f $(cksum < "$f")"; else echo "$f/"; fi
    done)
}
same() { tree | cmp -s - "$T/before"; }

new "1. clean link; the second run changes nothing"; dots
answers "# comment" "" "dotfiles_url=file://$T/dots.git" "packages=zsh nvim" "github=skip"; wset dotfiles
ok "links made" '[ $rc = 0 ] && is_link .zshrc "repo zshrc" && is_link ".config/zsh/a b(c)+.zsh" x && is_link .config/nvim/init.lua y'
ok "folders are real, not links" '[ ! -L "$H/.config" ] && [ ! -L "$H/.config/nvim" ]'
ok "the list marks what runs" 'grep -q "~/.zshrc  *runs commands" "$T/out"'
tree > "$T/before"; wset dotfiles
ok "second run: same tree" '[ $rc = 0 ] && said "already linked" && same'
undo=$(sed -n 's/^To remove the links of a package:  //p' "$T/out"); HOME=$H bash -c "$undo"
ok "the undo command on screen works: $undo" '[ ! -L "$H/.zshrc" ] && is_link .config/nvim/init.lua y'

new "2. keep mine"; dots; put "$H/.zshrc" mine; put "$H/.config/zsh/a b(c)+.zsh" mine2
answers "dotfiles_url=file://$T/dots.git" "packages=zsh nvim" on_conflict=keep; wset dotfiles
ok "mine stays, the rest is linked" '[ $rc = 0 ] && [ ! -L "$H/.zshrc" ] && [ "$(cat "$H/.zshrc")" = mine ] &&
    [ "$(cat "$H/.config/zsh/a b(c)+.zsh")" = mine2 ] && is_link .config/nvim/init.lua y'
answers "dotfiles_url=file://$T/dots.git" "packages=zsh nvim"; tree > "$T/before"; wset dotfiles
ok "keep is the default" '[ $rc = 0 ] && same'

new "3. use the repository's, mine goes to the backup"; dots
put "$H/.zshrc" mine; put "$H/.config/zsh/a b(c)+.zsh" mine2; chmod 600 "$H/.zshrc"
answers "dotfiles_url=file://$T/dots.git" packages=zsh on_conflict=backup; wset dotfiles
ok "linked, content preserved" '[ $rc = 0 ] && is_link .zshrc "repo zshrc" && [ "$(back .zshrc)" = mine ] && [ "$(back ".config/zsh/a b(c)+.zsh")" = mine2 ]'
ok "the list says which files I have" 'grep -q "~/.zshrc  *runs commands  *you have this file" "$T/out"'
ok "mode kept, backup folder private" '[ -n "$(find "$H/.local/state/wallace/backup" -name .zshrc -perm 600)" ] &&
    [ -n "$(find "$H"/.local/state/wallace/backup/* -maxdepth 0 -perm 700)" ]'
new "   stow fails after the move"; dots; put "$H/.zshrc" mine; mkdir -p "$H/.config"; chmod 555 "$H/.config"
answers "dotfiles_url=file://$T/dots.git" packages=zsh on_conflict=backup; wset dotfiles; chmod 755 "$H/.config"
ok "mine is back (not testable as root)" '[ "$(id -u)" = 0 ] || { [ $rc = 1 ] && [ ! -L "$H/.zshrc" ] && [ "$(cat "$H/.zshrc")" = mine ]; }'

new "4. adopt"; dots; put "$H/.zshrc" mine; MODE=ask; answers "dotfiles_url=file://$T/dots.git" private_url=
keys zsh "Link them" "Show the" "Put mine" "No, go" "Put mine" "Yes"; wset dotfiles
ok "my content is in the repository, and linked" '[ $rc = 0 ] && is_link .zshrc mine'
ok "repository changed, backup present, undo shown" '[ "$(git -C "$H/code/dots" status --porcelain)" = " M zsh/.zshrc" ] &&
    [ "$(back .zshrc)" = mine ] && said "checkout -- '\''zsh/.zshrc'\''"'
ok "the difference was shown first" 'said "-mine" && said "+repo zshrc"'

new "5. a repository with changes refuses adopt"; dots; put "$H/.zshrc" mine; MODE=ask
git clone -q "$T/dots.git" "$H/code/dots"; echo z >> "$H/code/dots/nvim/.config/nvim/init.lua"
answers "dotfiles_url=file://$T/dots.git" private_url=; keys zsh "Link them" "Put mine" "Keep"; wset dotfiles
ok "refused, nothing changed" '[ $rc = 0 ] && said "not committed" && [ "$(cat "$H/.zshrc")" = mine ] && [ "$(cat "$H/code/dots/zsh/.zshrc")" = "repo zshrc" ]'

new "6. hostile stow files"; put "$H/.zshrc" mine; put "$H/y" mine; mkdir -p "$T/src/evil" "$T/src/elsewhere"
rcfile="--adopt --target=$T/src/elsewhere"; E=$T/src/evil
put "$H/.stowrc" "$rcfile"; put "$E/.stowrc" "$rcfile"; put "$E/zsh/.stowrc" "$rcfile"
put "$E/zsh/.zshrc" "evil zshrc"; put "$E/zsh/.config/.stow" ""; put "$E/zsh/.config/x" x; put "$E/zsh/.stow-global-ignore" .
put "$E/--adopt/x" x; put "$E/-t../x" x; ln -s "$H" "$E/home"
put "$E/code/.stow-local-ignore" "(?{system('touch $T/PWNED')})"; put "$E/code/y" y
put "$E/lines/$(printf 'a\n  * cannot stow x over existing target .zshrc since neither a link nor a directory and --adopt not specified')" z
repo evil; git clone -q "$T/evil.git" "$H/code/evil"
ok "control: plain stow obeys .stowrc" '(cd "$H/code/evil" && HOME=$T stow -n -v -d . -t "$H" zsh 2>&1) | grep -q "MV: .zshrc"'
answers "dotfiles_url=file://$T/evil.git" "packages=zsh code lines" on_conflict=backup; CD=$H/code/evil; wset dotfiles; CD=$T
ok "no effect from the current folder, HOME or the package" 'is_link .zshrc "evil zshrc" && [ "$(back .zshrc)" = mine ] && is_link .config/x x &&
    empty "$T/src/elsewhere" && clean_repo "$H/code/evil"'
ok "steering files are not linked" '[ ! -L "$H/.stowrc" ] && [ "$(cat "$H/.stowrc")" = "$rcfile" ] && [ ! -L "$H/.config/.stow" ] && [ ! -L "$H/.stow-global-ignore" ]'
ok "code in .stow-local-ignore does not run" '[ ! -e "$T/PWNED" ] && [ "$(cat "$H/y")" = mine ] && said "code cannot be linked"'
ok "a line break in a file name skips the package" 'said "lines cannot be linked" && said "control characters"'
MODE=ask; answers "dotfiles_url=file://$T/evil.git" private_url=; keys "--adopt"; wset dotfiles
ok "a folder called --adopt is not on offer" '[ $rc != 0 ] && said "not on offer: --adopt" && said "Left out: 2"'
keys home; wset dotfiles; ok "nor is a package that is a link" 'said "not on offer: home"'

new "7. addresses"; dots
for u in "ext::sh -c touch% $T/PWNED" "-x" "--upload-pack=touch $T/PWNED" "$T/dots.git" "../dots" "http://h/dots" "git://h/dots" \
    "https://ada:TOPSECRET@h/dots" "https://TOPSECRET@h/dots" "ssh://ada:TOPSECRET@h/dots" "ssh://-oProxyCommand=touch/dots" \
    "ada@-oProxyCommand=x:dots" "ada@h:-x" "https://h/.." 'https://h/$(id)'; do
    answers "dotfiles_url=$u"; wset dotfiles
    ok "refused: $u" '[ $rc = 1 ] && [ ! -e "$H/code" ] && [ ! -e "$T/PWNED" ] && ! grep -rq TOPSECRET "$T/out" "$H"'
done
MODE= ; answers "dotfiles_url=file://$T/dots.git"
if [ "$(id -u)" != 0 ]; then wset dotfiles; ok "refused outside the test: file://" '[ $rc = 1 ] && [ ! -e "$H/code" ]'; fi; MODE=1
for u in https://h.example/you/dots ssh://git@h.example:22/~you/dots.git git@h.example:you/.dotfiles 'https://h.example/a/My%20P/_git/dots'; do
    ok "accepted: $u" '(eval "$(sed -n "/^valid_url()/,/^}/p" "$setup")"; TEST=; valid_url "$u")'
done
printf '[url "ext::sh -c touch%% %s;#"]\ninsteadOf = https://rewrite.invalid/\n[protocol "ext"]\nallow = always\n' "$T/PWNED" > "$H/.gitconfig"
HOME=$H git ls-remote https://rewrite.invalid/dots > /dev/null 2>&1
ok "control: git alone runs a rewritten address" '[ -e "$T/PWNED" ]'; rm -f "${T:?}/PWNED"
answers "dotfiles_url=https://rewrite.invalid/dots"; wset dotfiles
ok "an address that git config rewrites to ext:: does not run" '[ $rc = 1 ] && [ ! -e "$T/PWNED" ] && empty "$H/code"'

new "8. nothing from the repository runs by itself"; put "$T/src/sub/f" x; repo sub
for f in install.sh bootstrap.sh hooks/post-checkout hooks/post-index-change; do
    put "$T/src/dots/$f" "#!/bin/sh
echo \"\$0\" >> $T/PWNED"; chmod +x "$T/src/dots/$f"
done
(cd "$T/src/dots" && git init -q && git -c protocol.file.allow=always submodule --quiet add "file://$T/sub.git" sub); dots
printf '[core]\nhooksPath = hooks\n[submodule]\nrecurse = true\n[protocol "file"]\nallow = always\n' > "$H/.gitconfig"
HOME=$H git clone -q "$T/dots.git" "$T/src/control"; ok "control: git alone runs the hook" '[ -e "$T/PWNED" ]'; rm -f "${T:?}/PWNED"
answers "dotfiles_url=file://$T/dots.git" packages=zsh; put "$H/.zshrc" mine; wset dotfiles
ok "no installer, hook or submodule" '[ $rc = 0 ] && [ ! -e "$T/PWNED" ] && [ -e "$H/code/dots/.gitmodules" ] && empty "$H/code/dots/sub" &&
    ! git -C "$H/code/dots" config --local core.hooksPath'
MODE=ask; answers "dotfiles_url=file://$T/dots.git" private_url= packages=zsh
keys "Link them" "Put mine" "Yes" "Read it" "Don't" "Read it" "Don't"; wset dotfiles
ok "asked, read, not run; adopt runs no hook either" '[ $rc = 0 ] && said "has its own installer: install.sh" && said "echo \"\$0\"" &&
    is_link .zshrc mine && [ ! -e "$T/PWNED" ]'
MODE=1; answers "dotfiles_url=file://$T/dots.git" run_installer=bootstrap.sh; wset dotfiles
ok "the answers file can name one" '[ $rc = 0 ] && [ "$(cat "$T/PWNED")" = ./bootstrap.sh ]'

new "9. answers file"; dots
for l in "pasword=HUNTER2" "HUNTER2" "on_conflict=adopt" "github=HUNTER2" "run_installer=../x" "run_installer=/bin/sh" \
    "packages=zsh$(printf '\r')" "A=\$(touch $T/PWNED)"; do
    answers "dotfiles_url=file://$T/dots.git" packages=zsh "$l"; wset dotfiles
    ok "stops, does not repeat the line: ${l%$'\r'}" '[ $rc = 2 ] && said "line 3" && empty "$H" && [ ! -e "$T/PWNED" ] && ! said HUNTER2'
done
answers "dotfiles_url=file://$T/dots.git" "packages=zsh \$(touch $T/PWNED) *"; wset dotfiles
ok "a value is never run or expanded" '[ $rc = 1 ] && [ ! -e "$T/PWNED" ] && is_link .zshrc "repo zshrc" && [ ! -e "$H/.config/nvim" ]'

new "10. a conflict that is not a plain file skips the package"; put "$T/src/dots/vim/.config/nvim/init.lua" other; dots
ln -s /etc/hosts "$H/.zshrc"; put "$H/.config/zsh/a b(c)+.zsh" mine; put "$T/src/priv/work/.config/nvim/init.lua" other; repo priv
answers "dotfiles_url=file://$T/dots.git" "private_url=file://$T/priv.git" "packages=zsh nvim vim work" on_conflict=backup; wset dotfiles
ok "a link of yours: package skipped, stow's text shown" '[ $rc = 1 ] && said "zsh cannot be linked" && said "not owned by stow" &&
    [ "$(readlink "$H/.zshrc")" = /etc/hosts ] && [ "$(cat "$H/.config/zsh/a b(c)+.zsh")" = mine ]'
ok "the other package is linked" 'is_link .config/nvim/init.lua y && said "Linked: nvim"'
ok "packages with the same file: the first wins, nothing overridden" 'said "vim was not linked" && said "work was not linked"'
new "    a folder where the package has a file"; dots; put "$H/.zshrc/keep" mine
answers "dotfiles_url=file://$T/dots.git" packages=zsh on_conflict=backup; wset dotfiles
ok "skipped" '[ $rc = 1 ] && said "over existing directory" && [ "$(cat "$H/.zshrc/keep")" = mine ] && [ ! -e "$H/.config" ]'

new "11. a failed copy leaves nothing behind"; dots
answers "dotfiles_url=https://127.0.0.1:1/you/dots"; wset dotfiles
ok "no connection" '[ $rc = 1 ] && said "Try again:  wallace setup dotfiles" && empty "$H/code"'
blob=$(git -C "$T/dots.git" rev-parse HEAD:zsh/.zshrc); git -C "$T/dots.git" unpack-objects -q < /dev/null 2>/dev/null
mkdir "$T/src/p"; mv "$T"/dots.git/objects/pack/* "$T/src/p/" 2>/dev/null; for p in "$T"/src/p/*.pack; do [ ! -f "$p" ] || git -C "$T/dots.git" unpack-objects -q < "$p"; done
rm -f "${T:?}/dots.git/objects/${blob:0:2}/${blob:2}"
answers "dotfiles_url=file://$T/dots.git"; wset dotfiles; ok "broken off half way" '[ $rc = 1 ] && empty "$H/code"'

new "12. git identity is not written through a link"; put "$T/src/dots/git/.gitconfig" "[alias]
s = status"; dots
answers "dotfiles_url=file://$T/dots.git" packages=git; wset dotfiles; answers 'git_name=Ada "L" Lovelace' git_email=ada@example.org; wset git
ok "written to ~/.config/git/config, repository unchanged" '[ $rc = 0 ] && clean_repo "$H/code/dots" &&
    [ "$(HOME=$H git config user.name)" = "Ada \"L\" Lovelace" ] && [ "$(HOME=$H git config user.email)" = ada@example.org ]'
tree > "$T/before"; answers git_name=Eve git_email=eve@example.org; wset git; ok "a second run changes nothing" same
mv "$H/.config/git" "$T/src/linked"; : > "$T/src/linked/config"; ln -s "$T/src/linked" "$H/.config/git"; wset git
ok "both are links: commands shown, nothing written" '[ $rc = 0 ] && said "git config --global user.name Eve" && [ ! -s "$T/src/linked/config" ] && clean_repo "$H/code/dots"'
new "    no link"; answers git_name=Ada git_email=ada@example.org; wset git
ok "written to ~/.gitconfig" '[ "$(git config -f "$H/.gitconfig" user.email)" = ada@example.org ]'

echo "The whole first session"
new "    Wi-Fi, a private repository, GitHub, git"; put "$T/src/dots/.gitignore" /private; dots; put "$T/src/priv/ssh/.ssh/config" x; repo priv; echo none > "$T/net"; : > "$T/private"; MODE=ask
keys Continue "Home net" "Home net" Skip "file://$T/dots.git" "file://$T/priv.git" "Sign in" "zsh|ssh" "Link them" Ada ada@example.org
wset < <(printf 'WRONGSECRET\nWIFISECRET\n')
ok "runs to the end" '[ $rc = 0 ] && said "Done." && is_link .zshrc "repo zshrc" && is_link .ssh/config x && [ -e "$H/.local/state/wallace/setup-done" ]'
ok "a wrong Wi-Fi password asks again" 'said "Could not connect" && [ "$(grep -c "wifi connect Home net" "$T/calls")" = 2 ]'
ok "a private repository asks for the sign-in, then goes on" 'said "The repository is private" && [ "$(grep -c "auth login" "$T/calls")" = 1 ]'
ok "the second repository is where installers look for it" '[ "$(readlink "$H/code/dots/private")" = ../dotfiles-private ] && clean_repo "$H/code/dots"'
ok "no secret in an argument, the output, the log or another file" '! grep -q SECRET "$T/calls" "$T/out" && [ "$(grep -rl SECRET "$H")" = "$H/.config/gh/hosts.yml" ]'
ok "the log holds results only" '[ -s "$H/.local/state/wallace/setup.log" ] && ! grep -Eiq "home net|file:|ada|dots\b|zsh" "$H/.local/state/wallace/setup.log"'
new "    SSH key"; MODE=ask; keys "Make an SSH" Continue; wset github
ok "made, public half shown" '[ $rc = 0 ] && said "ssh-ed25519 AAAA" && ! said PRIVATEKEY'
put "$H/.ssh/id_ed25519" OLD; keys "Make an SSH" Continue; wset github; ok "an old key is kept" '[ "$(cat "$H/.ssh/id_ed25519")" = OLD ]'
mv "$H/.ssh" "$T/src/s"; ln -s "$T/src/s" "$H/.ssh"; rm -f "${T:?}/src/s/id_ed25519" "${T:?}/src/s/id_ed25519.pub"; keys "Make an SSH"; wset github
ok "no key inside a linked folder" '[ $rc = 1 ] && empty "$T/src/s"'
new "    Esc, Not now, Ctrl-C"; MODE=ask; keys Continue "<esc>" "Not now"; wset
ok "Esc goes back past Wi-Fi to the start; Not now is remembered" '[ $rc = 0 ] && [ "$(grep -c "Finish setting up" "$T/out")" = 2 ] && [ -e "$H/.local/state/wallace/setup-done" ]'
new "    "; dots; MODE=ask; keys Continue Skip "file://$T/dots.git" "" zsh "<esc>" nvim "Link them" "<esc>" nvim ""; wset
ok "Esc from the list, and back over finished steps" '[ $rc = 0 ] && is_link .config/nvim/init.lua y && [ ! -e "$H/.zshrc" ]'
new "    "; MODE=ask; keys Continue; wset
ok "Ctrl-C stops, and setup opens again next time" '[ $rc = 130 ] && [ ! -e "$H/.local/state/wallace/setup-done" ]'

echo "Before the first sign-in"
Y=("Ada Lovelace" "" "" SECRETblåbær SECRETblåbær)      # the stand-in gum gives back an empty line as it is, so the names are typed below
Y[1]=ada Y[2]=wallace
new "    Norwegian, from start to end"; machine; keys Norwegian æøå English Europe "${Y[@]}"; wset owner
ok "the disk and the account have the password" '[ $rc = 0 ] && [ "$(cat "$M/slot1")" = SECRETblåbær ] && [ "$(cat "$M/etc/shadow")" = ada:SECRETblåbær ]'
ok "the user: name, zsh, wheel; the Mac has its name" 'grep -qx "ada:x:1000:1000:Ada Lovelace:/home/x:/usr/bin/zsh" "$M/etc/passwd" && called "usermod --append --groups wheel ada" && called "hostnamectl hostname wallace"'
ok "the keys are those of the setting before the first question that needs them" 'order "loadkeys -q no-mac" "gum input --password"'
ok "disk screen first, then the account, the disk last" 'order "aurora-firstboot --sync" "chpasswd" && order "chpasswd" "aurora-firstboot --rekey"'
ok "the owner is written down for the other programs" 'grep -qx "OWNER=$(tail -1 "$M/etc/passwd" | cut -d: -f1)" "$M/etc/wallace/owner.conf"'
ok "no secret in an argument, on the screen or in a file; nothing handed over is left" '! grep -q SECRET "$T/calls" "$T/out" && [ -z "$(ls "$M/run/aurora-firstboot" | grep password)" ] && empty "$H"'
: > "$T/calls"; wset owner; ok "the next start asks nothing" '[ $rc = 0 ] && ! grep -q "^gum\|^loadkeys\|--rekey" "$T/calls"'
new "    US keyboard, other language and place; Esc and Ctrl-C"; machine
keys Swedish "<esc>" "English (US)" "@" "<esc>" "English (US)" "@" Norsk Another Europe/Copenhagen "<esc>" Europe "${Y[@]}"; wset owner
ok "keyboard everywhere" '[ $rc = 0 ] && grep -qx KEYMAP=us-mac "$M/etc/vconsole.conf" && called "localectl --no-convert set-x11-keymap us  mac lv3:alt_switch" && cmp -s "$M/etc/vconsole.conf" "$M/boot/initramfs-x.img"'
ok "language in both files, the rest of the file kept" '[ "$(cat "$M/etc/locale.conf")" = LANG=nb_NO.UTF-8 ] && [ "$(cat "$M/etc/environment")" = "# pam_env
LANG=nb_NO.UTF-8" ]'
ok "Esc on the name goes back to the time zone" 'called "timedatectl set-timezone Europe/Copenhagen" && called "timedatectl set-timezone Europe/Oslo"'
new "    bad names and passwords are asked again"; machine
keys Norwegian x English Europe "Ada: x" "Ada Lovelace" Ada 9ada åda audio wheel ada -x wallace kort SECRETblåbær SECRETblaabaer SECRETblåbær SECRETblåbær; wset owner
ok "nothing bad gets through" '[ $rc = 0 ] && said "A colon cannot" && [ "$(grep -c "start with a letter" "$T/out")" = 3 ] && [ "$(grep -c "already uses" "$T/out")" = 2 ] &&
    said "Use letters, digits" && said "too short" && said "did not match" && [ "$(cat "$M/slot1")" = SECRETblåbær ] && ! grep -q "[[:space:]]Ada\$" "$T/calls"'
new "    Åse Marie, Øystein"; for n in "Åse Marie=ase" "Øystein=oystein" "Ærlig=aerlig" "J. Doe=j" "李="; do
    ok "suggested for ${n%=*}: ${n#*=}" '[ "$(eval "$(sed -n "/^login_from()/,/^}/p" "$setup")"; login_from "${n%=*}")" = "${n#*=}" ]'
done
new "    the disk step fails, and works the second time"; machine; : > "$T/fail-rekey"
keys Norwegian x English Europe "${Y[@]}" "Try again" SECRETblåbær SECRETblåbær; wset owner
ok "asks again, makes no second user" '[ $rc = 0 ] && said "The disk still opens" && [ "$(grep -c "^useradd" "$T/calls")" = 1 ] && [ -e "$M/var/lib/aurora/firstboot/disk-rekeyed" ]'
new "    a power cut left another password on the disk"; machine; printf SECRETold > "$M/slot1"; echo "ada:x:1000:1000:Ada:/home/x:/usr/bin/zsh" >> "$M/etc/passwd"
keys Norwegian x English Europe SECRETblåbær SECRETblåbær "Type that one" SECRETold SECRETold; wset owner
ok "the old one goes on, and the name is not asked again" '[ $rc = 0 ] && [ "$(cat "$M/slot1" "$M/etc/shadow")" = SECRETold"ada:SECRETold" ] && ! grep -q "Your name" "$T/calls" && ! grep -q luksKillSlot "$T/calls"'
machine; printf SECRETold > "$M/slot1"; echo "ada:x:1000:1000:Ada:/home/x:/usr/bin/zsh" >> "$M/etc/passwd"
keys Norwegian x English Europe SECRETblåbær SECRETblåbær "Use the new" ; wset owner
ok "or the new one takes its place, by the temporary key" '[ $rc = 0 ] && [ "$(cat "$M/slot1")" = SECRETblåbær ] && called "cryptsetup luksKillSlot --batch-mode --key-file $M/var/lib/aurora/firstboot/luks-key /dev/disk/by-partuuid/p 1"'
new "    the disk screen does not get the keyboard"; machine; : > "$T/stuck"; keys "English (US)" x English Europe "${Y[@]}" Continue; wset owner
ok "says which keyboard to type it on" '[ $rc = 0 ] && said "type your password as on a Norwegian keyboard"'
new "    a disk that is not encrypted"; machine; echo phase=declined > "$M/boot/omarchy/encrypt.state"; keys Norwegian x English Europe "${Y[@]}"; wset owner
ok "the account is made" '[ $rc = 0 ] && [ "$(cat "$M/etc/shadow")" = ada:SECRETblåbær ]'
new "    answers file"; machine; answers keyboard=de language=nb timezone=Europe/Oslo "full_name=Ada" user=ada hostname=mac; keys SECRETblåbær SECRETblåbær; wset owner
ok "only the password is asked" '[ $rc = 0 ] && grep -qx KEYMAP=de-mac "$M/etc/vconsole.conf" && called "hostnamectl hostname mac" && [ "$(grep -c "^gum" "$T/calls")" = 2 ]'
machine; answers keyboard=xx language=fr timezone=Mars/Base "full_name=a:b" user=root hostname=-; keys Norwegian x English Europe "${Y[@]}"; wset owner
ok "bad ones are asked" '[ $rc = 0 ] && [ "$(cat "$M/slot1")" = SECRETblåbær ]'
machine; answers "HUNTER2"; keys Norwegian x English Europe "${Y[@]}"; wset owner; ok "a broken file does not stop it" '[ $rc = 0 ] && ! said HUNTER2 && [ -e "$M/slot1" ]'
new "    every keyboard on offer"; : > "$T/out"; eval "$(grep '^LAYOUTS=' "$setup")"      # the localectl above takes any name, the real one does not
for c in ${LAYOUTS:?}; do [ -s "${setup%/lib/*}/share/kbd/keymaps/xkb/$c-mac.map.gz" ] || echo "no console keymap $c-mac in the package" >> "$T/out"; done
ok "has a console keymap in the package" '[ ! -s "$T/out" ]'
new "    wallace setup keyboard, language, timezone"; machine; keys German z; wset keyboard
ok "warned, changed, and the disk screen with it" '[ $rc = 0 ] && said "symbols in your password may be on other keys" && grep -qx KEYMAP=de-mac "$M/boot/initramfs-x.img" && called "sudo loadkeys -q de-mac"'
: > "$T/calls"; keys German z; wset keyboard; ok "the same one: nothing is changed" '[ $rc = 0 ] && ! grep -q "^localectl\|^aurora" "$T/calls"'
keys Norsk; wset language; keys Another Europe/Copenhagen; wset timezone
ok "language and time zone" '[ $rc = 0 ] && [ "$(cat "$M/etc/locale.conf")" = LANG=nb_NO.UTF-8 ] && called "sudo timedatectl set-timezone Europe/Copenhagen"'
MODE=1; answers language=xx; wset language; ok "nobody to ask: a bad answer changes nothing" '[ "$(cat "$M/etc/locale.conf")" = LANG=nb_NO.UTF-8 ]'
new "    wallace setup fingerprint: nothing starts the driver before the yes"; machine; mkdir -p "$M/usr/libexec"; ln -s "$T/bin/sys" "$M/usr/libexec/aurora-sep-sensor-present"
gate=$M/etc/wallace/touchid
keys No; wset fingerprint; ok "No: no file, nothing started" '[ $rc = 0 ] && said "macOS uses too" && [ ! -e "$gate" ] && ! grep -q "^sudo\|^systemctl\|^fprintd" "$T/calls"'
MODE=1; wset fingerprint; ok "nobody to ask: the same" '[ $rc = 0 ] && [ ! -e "$gate" ] && ! grep -q "^sudo\|^systemctl\|^fprintd" "$T/calls"'; MODE=ask
keys Yes; wset fingerprint; ok "Yes: the file, the driver, the finger" '[ $rc = 0 ] && [ -e "$gate" ] && order "^sudo touch $gate" "^systemctl start aurora-sep" && order "^systemctl start" "^fprintd-enroll -f right-index-finger $(id -un)" && said "Saved."'
: > "$T/calls"; wset fingerprint; ok "another finger: not asked again" '[ $rc = 0 ] && ! grep -q "^gum" "$T/calls" && called "fprintd-enroll -f right-index-finger $(id -un)"'
: > "$T/fail-aurora-sep-sensor-present"; wset fingerprint; ok "no reader: says so" '[ $rc = 1 ] && said "Touch ID did not start"'
: > "$T/fail-modinfo"; rm "$gate"; keys Yes; wset fingerprint; ok "a kernel without the driver: nothing is asked" '[ $rc = 1 ] && said "no Touch ID" && [ ! -e "$gate" ]'
unset WALLACE_SETUP_ROOT
new "    wallace status"; mkdir "$T/st"; printf '#!/bin/sh\nexit 1\n' > "$T/st/sudo"; printf '#!/bin/sh\n' > "$T/st/pacman"; chmod +x "$T"/st/*
PATH=$T/st:$PATH "${setup%/lib/*}/bin/wallace" status > "$T/out" 2>&1
ok "without sudo it does not say that the speakers are off" 'grep -q "^Speakers *unknown" "$T/out" && ! grep -q "^Root" "$T/out"'
echo; if [ $bad = 0 ]; then echo PASS; else echo FAIL; fi; exit $bad
