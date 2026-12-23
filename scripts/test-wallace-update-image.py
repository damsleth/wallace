#!/usr/bin/env python3
"""The update rehearsal: the real image in QEMU, encrypted, updated from one real signed snapshot to the next, and back.

  KEYHOME=<dir> KEY=<fingerprint> IMAGE_PODMAN=docker scripts/test-wallace-update-image.py \\
      <unpacked image> <work dir> <snapshot 1> <snapshot 2> [install] [flow] [refuse] [cut]

  install  a disk from the image, encrypted, through the first-start screens; the other cases start from copies of it
  flow     update 1 -> 2, restart; the older copy from the menu, "wallace rollback", restart; the same update again, restart
  refuse   bad pointers, a database signed by a stranger, an altered package, a server that disappears half-way: nothing
           may change. Then the server comes back, and the same update passes
  cut      the power goes at different moments of the update: the next "wallace update" removes the lock and does all of it.
           A lock that a running pacman made, or one from this boot, stays. Needs the wallace-release of snapshot 2, and installs it first.
           CUTS="copy go-back" tries only these

Snapshot 1 holds the image's own packages; both come from wallace-snapshot-repo.sh, signed with KEY. A local server has the
layout of GitHub's releases: a redirect for every file, and resumed downloads. On a Mac with hvf.

Not as on a real Mac: the image must trust KEY, so the test puts it in the place of the image's own key; update.conf and the
mirror list name the local server; a root shell on the serial port, which is added to every initramfs; Aurora's boot menu tools read
the Mac's model from a file, because QEMU's device tree has none. EDK2 starts Limine, not iBoot, aura and U-Boot. Space: a disk as large as the image's root plus 4 GB, written full by the encryption; it stays in <work dir>.
"""
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import threading
import time

HERE = Path(__file__).resolve().parent


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


image = load('image', HERE / 'image/test_image_vm.py')
AUDIT = re.search("AUDIT = r'''(.*?)'''", (HERE / 'test-wallace-snapshot-boot.py').read_text(), re.S)[1]   # that file needs its own disk to be imported
Failed, LAYOUT = image.Failed, 'no-mac'
image.ACCEL[-1] = '2'   # processors: "flow" and "refuse" run side by side
ESP_PART = '5e1f0a11-0000-4000-8000-0000000000e1'   # as in test-image.sh
LIST, KEYRING = '/etc/pacman.d/wallace-mirrorlist', '/usr/share/pacman/keyrings/wallace'
STATE = (f'cat {LIST}; pacman -Q; md5sum /boot/efi/limine.conf /boot/*-linux-* /boot/efi/Aurora/limine/*/* /boot/efi/m1n1/*;'
         ' ls /.snapshots /boot/efi/Wallace/snapshots 2>&1; ls /usr/lib/modules; ls -I sync /var/lib/pacman')
SPACE = 'sync; for d in /boot/efi /boot /; do df -B1 --output=used,avail $d | tail -1; done'
PACKAGES = 'pacman -Q 2>/dev/null'   # it warns when it has no lists
NEWEST = 'ls -d /.snapshots/[0-9]* | wc -l'
HOOK = '''build() { cp -a /etc/wallace-test/. "$BUILDROOT/"; }'''


def same(have, want, what):
    if have != want:
        raise Failed(f'{what}: {have!r}, not {want!r}')


def has(text, words, what):
    if words not in text:
        raise Failed(f'{what}: no {words!r} in {text[-1200:]!r}')


def say(text):
    print(f'  {threading.current_thread().name}: {text}', flush=True)


class Server(ThreadingHTTPServer):
    """/channel/<case>/stable[.sig], and /<area>/releases/download/snap-<version>-<repo>/<file>, which redirects to /assets/..."""
    daemon_threads = True

    def __init__(self, root):
        super().__init__(('127.0.0.1', 0), Handler)
        self.root, self.sent, self.budget, self.files = root, {}, {}, {}
        threading.Thread(target=self.serve_forever, daemon=True).start()
        self.url = f'http://10.0.2.2:{self.server_port}'   # this Mac, as the guest sees it

    def handle_error(self, request, client_address):
        pass   # a guest that is switched off


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def do_GET(self):
        path = self.path.replace('%3A', ':').lstrip('/')
        area = path.split('/')[1 if path.startswith('assets/') else 0]
        budget = self.server.budget
        if budget.get(area) == 0:   # gone: the connection closes without an answer
            return
        if match := re.fullmatch(r'([a-z]+)/releases/download/snap-([0-9.]+)-([a-z-]+)/([^/]+)', path):
            self.send_response(302)
            self.send_header('Location', f'/assets/{match[1]}/{match[2]}/{match[3]}/{match[4]}')
            self.send_header('Content-Length', '0')
            return self.end_headers()
        file = self.server.root / path
        if '..' in path or not file.is_file():
            return self.send_error(404)
        size, start = file.stat().st_size, 0
        if match := re.fullmatch(r'bytes=(\d+)-', self.headers.get('Range', '')):
            start = int(match[1])
        if start >= size > 0:
            return self.send_error(416)
        self.send_response(206 if start else 200)
        if start:
            self.send_header('Content-Range', f'bytes {start}-{size - 1}/{size}')
        self.send_header('Content-Length', str(size - start))
        self.end_headers()
        self.server.files[area] = self.server.files.get(area, 0) + 1
        with file.open('rb') as data:
            data.seek(start)
            while block := data.read(65536):
                if area in budget:
                    budget[area] = max(0, budget[area] - len(block))
                    if budget[area] == 0:
                        return
                self.wfile.write(block)
                self.server.sent[area] = self.server.sent.get(area, 0) + len(block)


def sign(file, home, key):
    subprocess.run(['gpg', '--homedir', home, '--batch', '--yes', '--no-armor', '--detach-sign', '-u', key, '-o', f'{file}.sig', file], check=True)


def make_server(work, snapshots, versions):
    """Pointers and snapshots, the bad ones too. Copies are clones, so they need no space."""
    root, home, key = work / 'serve', os.environ['KEYHOME'], os.environ['KEY']
    for _ in range(5):   # an open Finder window writes into it meanwhile
        shutil.rmtree(root, ignore_errors=True)
    stranger = work / 'stranger'
    shutil.rmtree(stranger, ignore_errors=True)
    stranger.mkdir(mode=0o700)
    root.mkdir()
    subprocess.run(['gpg', '--homedir', stranger, '--batch', '--pinentry-mode', 'loopback', '--passphrase', '', '--quick-gen-key',
                    'Throwaway stranger', 'ed25519', 'sign', 'never'], check=True, capture_output=True)
    for name, data in (('wallace.gpg', [home, key]), ('stranger.gpg', [stranger])):
        (root / name).write_bytes(subprocess.run(['gpg', '--homedir', data[0], '--export', *data[1:]], check=True, capture_output=True).stdout)
    subprocess.run(['bsdtar', '--exclude', 'wallace-test/modules/*', '-cf', root / 'test.tar', f'@{work / "test.cpio"}'], check=True)

    def pointer(name, line, signer=(home, key), then=None):
        file = root / 'channel' / name / 'stable'
        file.parent.mkdir(parents=True)
        file.write_text(line + '\n')
        if signer:
            sign(file, *signer)
        if then:
            file.write_text(then + '\n')
    old, new = versions
    pointer('first', f'stable {old}')
    pointer('second', f'stable {new}')
    pointer('older', 'stable 2026.12.21')
    pointer('unsigned', f'stable {new}', None)
    pointer('altered', f'stable {old}', then=f'stable {new}')
    pointer('stranger', f'stable {new}', (stranger, 'Throwaway stranger'))
    pointer('edge', f'edge {new}')

    def area(name, fault=None):
        for version, snapshot in zip(versions, snapshots):
            (root / 'assets' / name).mkdir(parents=True, exist_ok=True)
            subprocess.run(['cp', '-Rc', snapshot, root / 'assets' / name / version], check=True)
        if fault:
            fault(root / 'assets' / name / new / 'wallace')

    def altered(directory):
        with next(directory.glob('linux-wallace-7*.zst')).open('r+b') as file:
            file.seek(5_000_000)
            file.write(b'X')
    area('good')
    area('half')
    area('package', altered)
    area('database', lambda directory: sign(directory / 'wallace.db', stranger, 'Throwaway stranger'))
    subprocess.run(['gpgconf', '--homedir', stranger, '--kill', 'all'], check=False)
    return Server(root)


class Machine:
    """One disk; each start goes through EDK2 and Limine like a restart, and types the disk password."""
    def __init__(self, work, name, server, base=None):
        self.work, self.name, self.server, self.boots = work, name, server, 0
        base = base.disk if base else work / 'installed.img'
        self.disk = work / f'{name}.qcow2'
        self.disk.unlink(missing_ok=True)
        subprocess.run(['qemu-img', 'create', '-q', '-f', 'qcow2', '-F', 'qcow2' if base.suffix == '.qcow2' else 'raw', '-b', base, self.disk], check=True)

    def start(self, pick=1):
        self.boots += 1
        vm = Guest(self.work, ESP_PART, self.disk, f'{self.name}-boot{self.boots}', menu=True, extra=NETWORK)
        try:
            began = time.monotonic()
            if pick > 1:
                vm.wait('BdsDxe: starting', 60, 'Limine')
                vm.open_menu()
                for key in ['down'] * (pick - 1) + ['ret']:
                    vm.press(key)
            vm.unlock(image.PASSWORDS[LAYOUT], LAYOUT)
            vm.run('for i in $(seq 300); do systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && exit 0; sleep 1; done; exit 1', 310)
            vm.seconds = time.monotonic() - began
        except BaseException as error:
            vm.__exit__(type(error), error, None)
            raise
        return vm


NETWORK = ('-netdev', 'user,id=net', '-device', 'virtio-net-pci,netdev=net')


class Guest(image.VM):
    asks = image.VM.asks + '|Unlock Wallace'   # the image of 2026-12-22

    def run(self, command, seconds=120):
        status, output = self.shell(command, seconds)
        if status:
            raise Failed(f'{command[:90]} -> {status}\n{output[-2500:]}')
        return re.sub(r'\x1b\[[0-9;?]*[A-Za-z]', '', output).strip()   # pacman hides the cursor

    def healthy(self, root, kernel):
        """This root and kernel; the kernel's modules load; no unit failed that did not fail before; menu, files and copies agree."""
        same(self.run('findmnt -no FSROOT /; uname -r').split(), [root, kernel], 'root and kernel')
        self.run('cmp /boot/vmlinuz-linux-wallace /usr/lib/modules/$(uname -r)/vmlinuz; modprobe cdc_ether && grep -q ^cdc_ether /proc/modules')
        same(self.run('systemctl --failed --plain --no-legend | cut -d" " -f1'), '', 'failed units')
        self.run('/usr/lib/wallace/wallace-check-libs', 300)
        if root == '/root':
            # Aurora's checker, which knows only its own title for the first entry.
            self.run("""sed "s|^    want = |&title if title == '/Wallace' else |" /usr/lib/aurora/aurora-limine-check | python3 - --require""")
            self.run('u=$(ls /boot/efi/Aurora/limine/*/linux.efi); objcopy -O binary --only-section=.linux $u /tmp/l; cmp /tmp/l /usr/lib/modules/$(uname -r)/vmlinuz; rm /tmp/l')
            self.run('curl -fso /run/audit ' + self.audit)
            # The image of 2026-12-22 is older than the rescue entry.
            # The names were longer until 2026-12-23.
            self.run("s=/usr/lib/wallace/wallace-snapshot; grep -q '^names()' $s || sed -i '/Rescue/d' /run/audit; grep -q '^rescue()' $s || sed -i '/editor_enabled/d' /run/audit; bash /run/audit")

    def cannot_hibernate(self):
        """An update brings a new word for the kernel to every start: this one, the kernel file, and every menu entry but the older copies."""
        self.run("grep -qw nohibernate /proc/cmdline && grep -q '^\\[disabled\\]' /sys/power/disk")
        self.run('objcopy -O binary --only-section=.cmdline /boot/efi/Aurora/limine/linux-wallace/linux.efi /tmp/c; grep -qw nohibernate /tmp/c')
        self.run("! sed '\\|snapshots/|d' /boot/efi/limine.conf | grep '^ *cmdline:' | grep -vw nohibernate")

    def titles(self):
        return re.findall(r'(?m)^/(.*)$', self.run('cat /boot/efi/limine.conf'))

    def entry(self, words):
        return next(i for i, title in enumerate(self.titles(), 1) if words in title)

    def space(self):
        return [[int(n) for n in line.split()] for line in self.run(SPACE).splitlines()]

    def follow(self, url, pointer, area='good'):
        self.run(f'sed -i "s|^POINTERS=.*|POINTERS={url}/channel/{pointer}|; s|^PACKAGES=.*|PACKAGES={url}/{area}/releases/download|" /etc/wallace/update.conf')
        self.run(f'sed -i "s|http://10.0.2.2:[0-9]*|{url}|" {LIST}')   # another run of this test has another port


def install(work, server, version):
    """The first start of the new disk, and what the test needs in the installed system."""
    began = time.monotonic()
    with Guest(work, ESP_PART, work / 'installed.img', 'install-boot1') as vm:
        image.setup(vm, LAYOUT, True)
        vm.off()
    say(f'encrypted and set up in {time.monotonic() - began:.0f} s')
    image.step(work, 'refresh', 'installed.img')
    with Guest(work, ESP_PART, work / 'installed.img', 'install-boot2', extra=NETWORK) as vm:
        vm.unlock(image.PASSWORDS[LAYOUT], LAYOUT)
        url = server.url
        vm.run(f'for i in $(seq 120); do curl -fso {KEYRING}.gpg {url}/wallace.gpg && exit; sleep 1; done; exit 1', 130)
        vm.run('for i in $(seq 300); do systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && exit 0; sleep 1; done; exit 1', 310)
        print('  units that failed: ' + (vm.run('systemctl --failed --plain --no-legend | cut -d" " -f1') or 'none'))
        same(vm.run(f'cat {LIST}'), f'Server = https://github.com/damsleth/wallace/releases/download/snap-{version}-$repo', "the image's mirror list")
        vm.run(f'echo {os.environ["KEY"]}:4: > {KEYRING}-trusted; pacman-key --populate wallace')
        # A real attacker's best case: pacman trusts the other key. It must still not choose the version.
        vm.run(f'curl -fso /root/s {url}/stranger.gpg; pacman-key --add /root/s; pacman-key --lsign-key $(gpg --show-keys --with-colons /root/s | awk -F: \'/^fpr/ {{print $10; exit}}\')')
        vm.run(f'sed -i "s|https://github.com/damsleth/wallace|{url}/good|" {LIST}')
        # The image of 2026-12-22 has the repositories' old names.
        vm.run(r"sed -i 's/^\[core\]/[wallace-core]/; s/^\[extra\]/[wallace-extra]/' /etc/pacman.conf; "
               rf"grep -q '^\[wallace-software\]' /etc/pacman.conf || printf '\n[wallace-software]\nSigLevel = Required DatabaseRequired\nInclude = {LIST}\n' >> /etc/pacman.conf")
        same(vm.run('pacman-conf --repo-list').split(), ['wallace', 'wallace-core', 'wallace-extra', 'wallace-software'], 'repositories')
        vm.run(f'mkdir /etc/wallace-test; curl -fs {url}/test.tar | bsdtar -xf - -C /etc/wallace-test')
        vm.run(f"echo '{HOOK}' > /etc/initcpio/install/wallace-test; echo 'HOOKS+=(wallace-test)' > /etc/mkinitcpio.conf.d/99-wallace-test.conf")
        vm.run('mkdir -p /home/owner; echo "from the start" > /home/owner/file')
        # As in test-wallace-snapshot-boot.sh: a kernel under aura starts as a UKI, and the tools ask the device tree for that.
        vm.run("sed -i 's|/proc/device-tree/compatible|/etc/test-dt/compatible|' /usr/lib/aurora/aurora-limine-update /usr/lib/aurora/aurora-limine-check")
        vm.run("mkdir -p /etc/test-dt/chosen; printf 'apple,j614s\\0apple,t6040\\0' > /etc/test-dt/compatible; echo window > /etc/test-dt/chosen/aurora,ctxr-exec-window")
        output = vm.run('mkinitcpio -P && grep linux.efi /boot/efi/limine.conf', 300)
        if 'ERROR' in output:
            raise Failed(output[-1500:])
        vm.off()


def update(vm, server, area='good'):
    """wallace update to snapshot 2, with its numbers."""
    server.sent[area] = server.files[area] = 0
    before, began = vm.space(), time.monotonic()
    output = vm.run('yes | wallace update', 900)
    seconds, after = time.monotonic() - began, vm.space()
    (vm.log.with_suffix('.update.txt')).write_text(output)
    has(output, 'This system is kept as', 'update')
    has(output, 'This system is on ' + NEW, 'update')
    has(vm.run(f'cat {LIST}'), f'snap-{NEW}-$repo', 'mirror list')
    noise = [line for line in output.splitlines() if re.search(r'(?i)error|warning|failed|refus', line)]
    say(f'update: {seconds:.0f} s, {server.sent[area] / 1e6:.1f} MB in {server.files[area]} files; EFI partition {before[0][0] / 1e6:.0f} -> {after[0][0] / 1e6:.0f} MB'
        f' ({after[0][1] / 1e6:.0f} free), /boot {before[1][0] / 1e6:.0f} -> {after[1][0] / 1e6:.0f}, root {before[2][0] / 1e6:.0f} -> {after[2][0] / 1e6:.0f}')
    for line in noise:
        say('  said: ' + line[:200])


def flow(machine, server):
    with machine.start() as vm:
        kernel = vm.run('uname -r')
        vm.healthy('/root', kernel)
        vm.follow(server.url, 'first')
        same(vm.run('runuser -u ' + image.USER + ' -- wallace update --check'), 'none', 'check, as an ordinary user')
        # Not its exit status: the library check in the image of 2026-12-22 finds Firefox's own libraries missing.
        has(vm.shell('yes | wallace update', 300)[1], 'there is nothing to do', 'update to the version it has')
        installed = vm.run(PACKAGES)
        have = vm.run("pacman -Sl | grep -c '\\[installed\\]$'")   # name and version as in the snapshot
        same(int(have), len(installed.splitlines()), 'installed packages that snapshot 1 holds in the same version')
        say(f'started in {vm.seconds:.0f} s, kernel {kernel}; all {have} packages are those of snapshot {OLD}')
        # Conflicts with everything newer than snapshot 1; the update must replace it together with the rest.
        vm.run('pacman -S --noconfirm wallace-tested-versions helix', 300)
        newer = next((server.root / 'assets/good' / NEW / 'wallace').glob('linux-wallace-7*.zst')).name
        has(vm.shell(f'pacman -U --noconfirm {server.url}/assets/good/{NEW}/wallace/{newer}', 120)[1], 'are in conflict (linux-wallace>', 'a newer kernel alone')
        vm.run(f'rm /var/cache/pacman/pkg/{newer}*')   # the update shall download it itself
        installed = vm.run(PACKAGES)
        vm.follow(server.url, 'second')
        has(vm.run('wallace status', 60), f'{NEW} available (wallace update)', 'wallace status')
        vm.run('touch /etc/mark-old')
        update(vm, server)
        vm.run('touch /etc/mark-new')
        newer = vm.run(PACKAGES)
        guard = re.compile(r'(?m)^wallace-tested-versions .*$')
        same(guard.search(newer)[0] != guard.search(installed)[0], True, 'the update brought its own wallace-tested-versions')
        say('changed: ' + ', '.join(sorted(set(newer.splitlines()) - set(installed.splitlines()))))
        vm.off()
    with machine.start() as vm:
        new = vm.run('uname -r')
        same(new != kernel, True, 'the kernel changed')
        vm.healthy('/root', new)
        vm.cannot_hibernate()
        say(f'restarted by itself into {new} in {vm.seconds:.0f} s; menu: {vm.titles()}')
        vm.follow(server.url, 'first')
        has(vm.shell('yes | wallace update')[1], 'which is older than', 'the pointer from before the update')
        pick = vm.entry('before the update')
        vm.off()
    with machine.start(pick) as vm:
        vm.healthy('/snapshots/1', kernel)
        vm.run('test -e /etc/mark-old && test ! -e /etc/mark-new')
        vm.follow(server.url, 'second')
        has(vm.shell('yes | wallace update')[1], 'this is an older copy', 'update inside the copy')
        output = vm.run('wallace rollback', 300)
        (vm.log.with_suffix('.rollback.txt')).write_text(output)
        has(output, 'Done. Restart now.', 'rollback')
        vm.off()
    with machine.start() as vm:
        vm.healthy('/root', kernel)
        same(vm.run(PACKAGES), installed, 'packages after the rollback')
        has(vm.run(f'cat {LIST}'), f'snap-{OLD}-$repo', 'mirror list after the rollback')
        vm.run('test -e /etc/mark-old && test ! -e /etc/mark-new')
        say(f'rolled back to {kernel}, started by itself; menu: {vm.titles()}')
        update(vm, server)
        vm.off()
    with machine.start() as vm:
        vm.healthy('/root', new)
        same(vm.run(PACKAGES), newer, 'packages after the second update')
        say(f'updated again, {new} started by itself; menu: {vm.titles()}')
        vm.off()


def refuse(machine, server):
    def refused(vm, pointer, words, what, area='good'):
        vm.follow(server.url, pointer, area)
        before = vm.run(STATE)
        status, output = vm.shell('yes | wallace update', 600)
        has(output, words, what)
        same((status != 0, vm.run(STATE)), (True, before), f'{what}: it stopped, and nothing changed')
        say(f'{what}: ' + next(line for line in output.splitlines()[::-1] if 'STOP' in line)[:200])

    with machine.start() as vm:
        kernel = vm.run('uname -r')
        refused(vm, 'unsigned', 'cannot read the stable channel', 'pointer without a signature')
        refused(vm, 'altered', 'is not signed by Wallace', 'altered pointer')
        refused(vm, 'stranger', 'is not signed by Wallace', 'pointer signed with a key that pacman trusts')
        refused(vm, 'edge', 'not a pointer of the stable channel', 'edge pointer, offered as stable')
        refused(vm, 'older', 'which is older than', 'older snapshot')
        vm.run('pacman-key --delete $(gpg --show-keys --with-colons /root/s | awk -F: \'/^fpr/ {print $10; exit}\')')
        refused(vm, 'second', 'pacman did not finish', 'database signed by a stranger', 'database')
        refused(vm, 'second', 'pacman did not finish', 'altered kernel package', 'package')
        server.budget['half'] = 25_000_000
        refused(vm, 'second', 'pacman did not finish', 'the server disappears after 25 MB', 'half')
        vm.off()
    with machine.start() as vm:
        vm.healthy('/root', kernel)
        refused(vm, 'second', 'pacman did not finish', 'after a restart, the server is still away', 'half')
        del server.budget['half']
        update(vm, server, 'half')
        vm.off()
    with machine.start() as vm:
        same(vm.run('uname -r') != kernel, True, 'the kernel changed')
        vm.healthy('/root', vm.run('uname -r'))
        say('the server is back: the same update passes, and the new kernel starts')
        vm.off()


HALF = 'cd /var/lib/pacman/local; old=$(ls -d linux-wallace-7*); until ls -d linux-wallace-7* | grep -vxF "$old"; do sleep 0.01; done'
CUTS = {   # what has happened when the power goes; "sync" puts the half-done state on the disk, without it the last seconds are lost
    'download': 'until ls /var/cache/pacman/pkg/*/*.part /var/cache/pacman/pkg/*.part 2>/dev/null | grep -q .; do sleep 0.01; done; sync',
    'copy': 'until [ -e /boot/efi/Wallace/snapshots/2/linux.efi.new ]; do sleep 0.01; done; sync',
    'half-entry': HALF + '; sync',
    'half-entry-lost': HALF,
    'packages': 'tail -n0 -F /var/log/pacman.log | grep -m1 "upgraded wallace-media"; sync',
    'initramfs': 'until pgrep -f bin/mkinitcpio; do sleep 0.05; done; sleep 1; sync',
    'menu': 'until pgrep -f aurora-limine-update; do sleep 0.02; done; sleep 0.3; sync',
    'go-back': 'tail -n0 -F /var/log/pacman.log | grep -m1 "upgraded wallace-media"; sync',   # then the copy and "wallace rollback" first
    'last-hooks': 'tail -n0 -F /var/log/pacman.log | grep -m1 "running .99-wallace-snapshot"; sync',
}


def cut(machine, server):
    with machine.start() as vm:
        kernel = vm.run('uname -r')
        vm.follow(server.url, 'second')
        name = next((server.root / 'assets/good' / NEW / 'wallace').glob('wallace-release-*.xz')).name
        vm.run('pacman -Sy --noconfirm wallace-tested-versions')   # of snapshot 1, as with the live mirrors on
        # It rightly refuses the newer wallace-release, so pacman must not see it for a moment.
        vm.run(f'set -e; mv /var/lib/pacman/local/wallace-tested-versions-* /root/guard; curl -fsO --output-dir /root {server.url}/assets/good/{NEW}/wallace/{name}; '
               f'pacman -Udd --noconfirm /root/{name}; rm /root/{name}; mv /root/guard /var/lib/pacman/local/$(sed -n "/%NAME%/{{n;p}}" /root/guard/desc)-$(sed -n "/%VERSION%/{{n;p}}" /root/guard/desc); pacman -Q wallace-tested-versions')
        same(vm.run(NEWEST), '1', 'copies')
        # A pacman that waits for its owner's answer; then one that was killed.
        vm.run('pacman -Sy > /dev/null; (sleep 100 | pacman -S which > /dev/null 2>&1) & for i in $(seq 100); do [ -e /var/lib/pacman/db.lck ] && exit; sleep 0.1; done; exit 1')
        for what, then in (('a running pacman', 'pkill -9 -x pacman; sleep 1; ! pgrep -x pacman'), ('a pacman that was killed since the start', 'true')):
            has(vm.shell('yes | wallace update')[1], 'another program is installing', what)
            vm.run('test -e /var/lib/pacman/db.lck')
            say(f'the lock of {what} stays')
            vm.run(then)
        vm.off()
    packages, slots, failed = {}, threading.Semaphore(2), []
    names = os.environ.get('CUTS', ' '.join(CUTS)).split()

    def one(name):
        with slots:
            threading.current_thread().name = f'cut {name}'
            child = Machine(machine.work, f'cut-{name}', server, machine)
            try:
                after_cut(child, name)
                child.disk.unlink()
            except (Failed, StopIteration, subprocess.SubprocessError) as error:
                failed.append(name)
                say(f'FAIL {error}')

    def after_cut(child, name):
        with child.start() as vm:
            if name != 'none':
                vm.run('rm -f /var/lib/pacman/db.lck')   # the killed one's; for "none" the update has to do it
                vm.process.stdin.write(f'({CUTS[name]}; echo b > /proc/sysrq-trigger) > /dev/null 2>&1 & yes | wallace update; sleep 99\n'.encode())
                vm.process.stdin.flush()
                try:
                    vm.process.wait(150)
                except subprocess.TimeoutExpired:
                    raise Failed('the power was not cut') from None
        if name == 'go-back':   # the way for a Mac whose Wi-Fi has no modules now
            with child.start(2) as vm:
                vm.healthy('/snapshots/2', kernel)
                has(vm.run('wallace rollback', 300), 'Done. Restart now.', 'rollback')
                vm.off()
        with child.start() as vm:
            state = vm.run('findmnt -no FSROOT /; uname -r; [ ! -e /var/lib/pacman/db.lck ] || echo locked; [ ! -e /.snapshots/updating ] || echo half-done; ls -d /usr/lib/modules/$(uname -r)/kernel >/dev/null 2>&1 || echo no modules;'
                           ' for d in /var/lib/pacman/local/*-*; do [ -s $d/desc ] || echo "half an entry: ${d##*/}"; done').splitlines()
            say('started: ' + ', '.join(state))
            before = vm.run(NEWEST)
            output = vm.run('yes | wallace update', 900)
            (vm.log.with_suffix('.update.txt')).write_text(output)
            say('update: ' + ' / '.join(line for line in output.splitlines() if 'cut off' in line))
            same(('locked' in state, 'half-done' in state), ('Its lock is removed' in output, 'does all of it again' in output), 'what it said')
            if 'half-done' in state:
                same(vm.run(NEWEST), before, 'no copy of half an update')
            vm.off()
        with child.start() as vm:
            same(vm.run('uname -r') != kernel, True, 'the kernel changed')
            vm.healthy('/root', vm.run('uname -r'))
            vm.run('test ! -e /var/lib/pacman/db.lck && test ! -e /.snapshots/updating')
            if name == 'none':   # a change of the owner's own that was cut off, with nothing newer to install
                vm.run('/usr/lib/wallace/wallace-snapshot take')
                has(vm.run('yes | wallace update', 300), 'does all of it again', 'a cut-off change')
                vm.run('test ! -e /.snapshots/updating')
            # Files that are missing, short or not as their package says.
            packages[name] = vm.run(PACKAGES + '; pacman -Qkk 2>&1 | grep -v ", 0 altered files$" | grep -v "^backup file" | sort', 300)
            vm.off()

    threads = [threading.Thread(target=one, args=(name,)) for name in ('none', *names)]
    for thread in threads:
        thread.start()
    for thread in threads:
        thread.join()
    for name in set(packages) - {'none'}:
        if packages[name] != packages.get('none'):
            failed.append(name)
            extra = set(packages[name].splitlines()) ^ set(packages.get('none', '').splitlines())
            say(f'{name}: not as after an update without a cut: {sorted(extra)[:12]}')
    if failed:
        raise Failed('cuts: ' + ' '.join(failed))
    say(f'{len(names)} cuts: every time the next "wallace update" finished it, with the same packages and files as without a cut')


def main():
    global OLD, NEW
    source, work, *snapshots = [Path(a).resolve() for a in sys.argv[1:5]]
    cases = sys.argv[5:] or ['install', 'flow', 'refuse', 'cut']
    OLD, NEW = os.environ.get('VERSIONS', '2026.12.22 2026.12.23').split()
    work.mkdir(exist_ok=True)
    if 'install' in cases:   # test.cpio, which the server passes on, comes with the disk
        (work / 'installed.img').unlink(missing_ok=True)
        subprocess.run([HERE / 'image/test-image.sh', '--disk', source, work, 'installed.img'], check=True)
    server = make_server(work, snapshots, (OLD, NEW))
    (server.root / 'audit').write_text(AUDIT)
    Guest.audit = server.url + '/audit'
    failed = []

    def case(name):
        threading.current_thread().name = name
        began = time.monotonic()
        try:
            if name == 'install':
                install(work, server, OLD)
            else:
                machine = Machine(work, name, server)
                globals()[name](machine, server)
                machine.disk.unlink()
            print(f'ok    {name} ({time.monotonic() - began:.0f} s)', flush=True)
        except (Failed, StopIteration, subprocess.SubprocessError) as error:
            failed.append(name)
            print(f'FAIL  {name}: {type(error).__name__} {error}\n      disk and serial logs: {work}/{name}*', flush=True)

    if 'install' in cases:
        case('install')
    if not failed:
        threads = [threading.Thread(target=case, args=(name,)) for name in cases if name != 'install']
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
    print('test-wallace-update-image: ' + ('FAILED: ' + ' '.join(failed) if failed else 'passed'))
    sys.exit(bool(failed))


if __name__ == '__main__':
    main()
