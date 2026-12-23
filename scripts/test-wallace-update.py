#!/usr/bin/env python3
"""The cases of test-wallace-update.sh, which makes the disk, the keys, the pointers and the snapshots 2026.12.20 and 2026.12.21.

A pointer that must be refused leaves everything as it was. So does an update that pacman stops. Then the update, a restart
with the new kernel, an older pointer, "wallace rollback", and the same update again.
"""
from functools import partial
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
from pathlib import Path
import subprocess
import sys
import threading
from types import SimpleNamespace

spec = importlib.util.spec_from_file_location('boot', Path(__file__).with_name('test-wallace-snapshot-boot.py'))
boot = importlib.util.module_from_spec(spec)
spec.loader.exec_module(boot)
same, has, say = boot.same, boot.has, boot.say

LIST = '/etc/pacman.d/wallace-mirrorlist'
KEYS = '/usr/share/pacman/keyrings/wallace.gpg'
NETWORK = ('-nic', 'user,model=virtio-net-pci')
STATE = f'cat {LIST}; pacman -Q; md5sum /boot/efi/limine.conf /boot/*-linux-*; ls /.snapshots /boot/efi/Wallace/snapshots; find /var/lib/pacman -maxdepth 1'


class Quiet(SimpleHTTPRequestHandler):
    def log_message(self, *_):
        pass


def setup(vm, url):
    """What the image has: Wallace's key, the mirror list, pacman.conf with nothing but signed snapshots."""
    vm.run(f'for i in $(seq 100); do curl -fso {KEYS} {url}/wallace.gpg && break; sleep 0.2; done; curl -fso /root/stranger.gpg {url}/stranger.gpg')
    vm.run('pacman-key --init && pacman-key --populate archlinuxarm')
    vm.run(f'for f in {KEYS} /root/stranger.gpg; do pacman-key --add $f; pacman-key --lsign-key $(gpg --show-keys --with-colons $f | awk -F: \'/^fpr/ {{print $10; exit}}\') || exit; done')
    vm.run(f"echo 'Server = {url}/snap-2026.12.20-$repo' > {LIST}; sed -i '/^\\[core\\]/,$d' /etc/pacman.conf")
    vm.run(f"for r in wallace wallace-core wallace-software; do printf '[%s]\\nSigLevel = Required DatabaseRequired\\nInclude = {LIST}\\n' $r; done >> /etc/pacman.conf")
    vm.run(f'sed -i "s|^PACKAGES=.*|PACKAGES={url}|" /etc/wallace/update.conf; rm -rf /var/lib/pacman/sync')


def main():
    work, serve = Path(sys.argv[1]), Path(sys.argv[2])
    threading.current_thread().name = 'update'
    server = ThreadingHTTPServer(('127.0.0.1', 0), partial(Quiet, directory=serve))
    threading.Thread(target=server.serve_forever, daemon=True).start()
    url = f'http://10.0.2.2:{server.server_port}'   # this Mac, as the machine sees it
    disk = boot.Disk(work, 'update', SimpleNamespace(file=work / 'update.img'))

    def follow(vm, pointer):
        vm.run(f'sed -i "s|^POINTERS=.*|POINTERS={url}/{pointer}|" /etc/wallace/update.conf')

    def refused(vm, pointer, words, what):
        follow(vm, pointer)
        before = vm.run(STATE)
        status, output = vm.try_('yes | wallace update')
        has(output, words, what)
        same((status != 0, vm.run(STATE)), (True, before), f'{what}: it stopped, and nothing changed')
        say(f'{what}: ' + next(line for line in output.splitlines()[::-1] if 'STOP' in line)[:200])

    def update(vm):
        follow(vm, 'second')
        has(vm.run('wallace status'), '2026.12.21 available (wallace update)', 'wallace status')
        output = vm.run('yes | wallace update', 300)
        has(output, 'This system is kept as', 'update')
        has(output, 'This system is on 2026.12.21', 'update')
        has(vm.run(f'cat {LIST}'), 'snap-2026.12.21-$repo', 'mirror list')
        same(vm.run('pacman -Q wallace-demo wallace-release').split(), ['wallace-demo', '2-1', 'wallace-release', '2-1'], 'packages')

    with disk.boot(extra=NETWORK) as vm:
        vm.healthy('/root', boot.OLD)
        setup(vm, url)
        follow(vm, 'first')
        same(vm.run('runuser -u nobody -- wallace update --check'), 'none', 'check, as an ordinary user')
        has(vm.run('yes | wallace update'), 'there is nothing to do', 'update to the same version')
        refused(vm, 'unsigned', 'cannot read the stable channel', 'no signature')
        refused(vm, 'altered', 'is not signed by Wallace', 'altered pointer')
        refused(vm, 'stranger', 'is not signed by Wallace', "a stranger's key, which pacman trusts")
        refused(vm, 'edge', 'not a pointer of the stable channel', 'edge pointer, offered as stable')
        refused(vm, 'path', 'not a pointer of the stable channel', 'a path instead of a version')
        refused(vm, 'older', 'which is older than', 'older pointer')
        vm.run(f'cp {KEYS} /root/good.gpg; curl -fso {KEYS} {url}/revoked.gpg')
        refused(vm, 'second', 'is not signed by Wallace', 'revoked key')
        vm.run(f'mv /root/good.gpg {KEYS}; rm -rf /var/lib/pacman/sync')
        refused(vm, 'absent', 'pacman did not finish', 'a version that is not there')
        vm.run('fallocate -l $(($(df -B1 --output=avail /boot/efi | tail -1) - 100000000)) /boot/efi/full')
        refused(vm, 'second', 'the EFI partition has room for', 'EFI partition full')
        vm.run('rm /boot/efi/full')
        update(vm)
        has(vm.run('cat /.snapshots/1' + LIST), 'snap-2026.12.20-$repo', "the copy's mirror list")
        vm.off()
    with disk.boot(extra=NETWORK) as vm:
        vm.healthy('/root', boot.NEW)
        vm.audit()
        say('updated 2026.12.20 -> 2026.12.21: new kernel starts, its modules load')
        refused(vm, 'first', 'which is older than', 'the pointer from before the update')
        old = vm.entry('before the update')
        vm.off()
    with disk.boot(old, NETWORK) as vm:
        vm.healthy('/snapshots/1', boot.OLD)
        refused(vm, 'second', 'this is an older copy', 'update inside the copy')
        vm.run('wallace rollback')
        vm.off()
    with disk.boot(extra=NETWORK) as vm:
        vm.healthy('/root', boot.OLD)
        has(vm.run(f'cat {LIST}; pacman -Q wallace-demo 2>/dev/null'), 'snap-2026.12.20-$repo\nwallace-demo 1-1', 'after the rollback')
        update(vm)
        vm.off()
    with disk.boot(extra=NETWORK) as vm:
        vm.healthy('/root', boot.NEW)
        vm.audit()
        say('rollback to 2026.12.20 with its own mirror list, and the same update again')
        vm.off()
    disk.delete()
    print('test-wallace-update: passed')


if __name__ == '__main__':
    try:
        main()
    except (boot.Failed, boot.Off, StopIteration, subprocess.SubprocessError) as error:
        sys.exit(f'test-wallace-update: FAILED: {type(error).__name__} {error}')
