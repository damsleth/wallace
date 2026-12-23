#!/bin/bash
# "wallace extras" in a container, with the makers' real servers: per name a changed download is refused, an older version
# installs, updates to the newest and is removed. Needs podman and the network; up to 1.7 GB of downloads and 3 GB of disk.
#   scripts/test-wallace-extras.sh [name...]      default: claude codex opencode op 1password. No account is used.
set -euo pipefail
if [ ! -e /run/.containerenv ]; then
    cd "$(dirname "$0")/.."
    exec podman run --rm -v "$PWD/scripts:/s:ro" "${IMAGE:-localhost/wallace-alarm-build:repo20261222}" bash /s/test-wallace-extras.sh "$@"
fi
if [ "$(id -u)" = 0 ]; then
    pacman -Sy --noconfirm --needed sudo jq > /tmp/pacman.log 2>&1 || { tail /tmp/pacman.log; exit 1; }
    cp -r /s/pkg/wallace-desktop/root/usr/{lib,share} /s/pkg/wallace-release/root/usr/bin /usr/
    mkdir -p /etc/profile.d /t; cp /s/pkg/wallace-release/root/etc/profile.d/wallace.sh /etc/profile.d/
    useradd -m ada; echo 'ada ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/ada
    # gum says yes. curl gives an older version while $OLD is set, and changes the file that $BAD names. BAD=older: an older
    # OpenCode, with its true signature, under the newest number.
    printf '#!/bin/sh\necho "asked: $*"\n' > /t/gum
    cat > /t/curl <<'EOF'
#!/bin/bash
a=("$@") out= urls=()
for i in "${!a[@]}"; do case ${a[i]} in
    -o) out=${a[i+1]} ;;
    https://*) u=${a[i]}; urls+=("$u")
        [ "${BAD:-}" != older ] || a[i]=$(sed -E '/registry.npmjs.org/s/[0-9]+\.[0-9]+\.[0-9]+(\.tgz)?$/2.6.0\1/' <<< "$u")
        if [ -n "${OLD:-}" ]; then case $u in
            */claude-code-releases/latest) echo 2.1.354; exit ;;
            */codex/releases/latest) echo "${u%latest}tag/rust-v0.178.0"; exit ;;
            */update/api/latest/cli/npm) echo '{"version":"2.6.0"}'; exit ;;
            */check/1/0/CLI2/*) echo '{"version":"2.43.0"}'; exit ;;
            */1password-latest.*) a[i]=${u/latest/8.12.48.arm64} ;;
        esac; fi ;;
esac; done
/usr/bin/curl "${a[@]}" || exit
[ -n "${BAD:-}" ] || exit 0
for u in "${urls[@]}"; do
    f=${out:-${u##*/}}
    case $u in
        *"$BAD") if [ "$BAD" = .zip ]; then     # another program beside the maker's signature
                mkdir /tmp/z; bsdtar -xf "$f" -C /tmp/z; echo x >> /tmp/z/op; bsdtar -C /tmp/z --format zip -cf "$f" op op.sig; rm -r /tmp/z
            else printf x >> "$f"; fi ;;
    esac
done
EOF
    chmod +x /t/*
    printf 'DLAGENTS=("https::/t/curl -fsSL -o %%o %%u")\n' > /home/ada/.makepkg.conf
    exec runuser -l ada -c "PATH=/t:\$PATH exec bash /s/test-wallace-extras.sh $*"
fi

# As ada from here.
fail() { cat ~/log; echo "FAIL: $*"; exit 1; }
v() { case $1 in claude) claude --version ;; codex) codex --version ;; opencode) opencode --version ;; op) op --version ;; 1password) pacman -Q 1password ;; esac 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -1 || :; }
x() { wallace extras "$@" > ~/log 2>&1; }
[ $# -gt 0 ] || set -- claude codex opencode op 1password
for n in "$@"; do
    case $n in
        claude) bad="manifest.zst.json claude.zst" old=2.1.354 ;;
        codex) bad=.tar.gz old=0.178.0 ;;
        opencode) bad=".tgz older" old=2.6.0 ;;
        op) bad=.zip old=2.43.0 ;;
        1password) bad=.tar.gz old=8.12.48 ;;
    esac
    for b in $bad; do
        ! BAD=$b x install $n || fail "$n: a changed $b was accepted"
        grep -q "was not installed" ~/log && [ -z "$(v $n)" ] || fail "$n: a changed $b left something behind"
        grep -qiE 'BAD signature|FAILED|error verifying|could not be verified|failure occurred in verify' ~/log || fail "$n: refused, but not for the changed $b"
    done
    OLD=1 x install $n || fail "$n: the older version does not install"
    grep -q '^asked:' ~/log || fail "$n: nobody was asked"
    [ "$(v $n)" = $old ] || fail "$n: is $(v $n), not $old"
    x update || fail "$n: the update"
    new=$(v $n); [ -n "$new" ] && [ "$new" != $old ] || fail "$n: still $new after the update"
    x update && grep -q "is the newest" ~/log || fail "$n: does not see that it is the newest"
    x remove $n && [ -z "$(v $n)" ] || fail "$n: still there after removing it"
    [ -z "$(ls -d ~/.cache/wallace-extras.* 2>/dev/null)" ] || fail "$n: left its build directory"
    echo "ok   $n: a changed file is refused; $old installed, updated to $new, removed"
done
echo PASS
