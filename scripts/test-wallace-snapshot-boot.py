#!/usr/bin/env python3
"""The virtual machine and the cases of test-wallace-snapshot-boot.sh, which builds the disk and says what is in it.

  flow          update to another kernel, start the old system from the menu by keyboard, wallace rollback, update again,
                a second rollback, and back to the system that was left
  refuse        updates that must stop and change nothing: EFI partition full, a kernel file that is not the installed one,
                /.snapshots or /boot not mounted, another disk's EFI partition in the place of ours, an update inside an older copy
  prune         five updates keep three copies; leftovers of an interrupted run go away
  cut-take      power lost at every file operation of "take", and between the new modules and their initramfs
  cut-rollback  power lost at every file operation of the rollback; started again without a key press each time

"Power lost" is sysrq-b: the machine stops without writing what is still in memory.
"""
import base64
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import queue
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time

sys.path.insert(0, str(Path(__file__).resolve().parent / 'image'))
from test_image_vm import ACCEL, EDK2, SLOW  # noqa: E402  hvf, KVM, or slow emulation with longer limits
OLD, NEW = ((Path(sys.argv[1]) / f'{n}.release').read_text().strip() for n in ('old', 'new'))   # written with the disk
ESCAPE = re.compile(r'\x1b(?:\[[0-9;?=]*[A-Za-z]|P.*?\x1b\\)')
LATER = 'date -s "+61 min" > /dev/null; '   # else it counts as one more run of the same update, which gets no copy of its own
NEW_KERNEL = LATER + 'pacman -U --noconfirm /root/pkgs/new/*'
AUDIT = r'''
fail() { echo "AUDIT: $*"; bad=1; }; bad=0; T=$(mktemp -d); C=/boot/efi/limine.conf
part() { objcopy -O binary --only-section=.$2 $1 $T/$2; }
for p in $(sed -n 's|^ *path: boot():||p' $C); do [ -s /boot/efi$p ] || fail "the menu names $p, which is not there"; done
for d in /boot/efi/Wallace/snapshots/*/; do [ -d "$d" ] || continue
  n=$(basename $d); [ -d /.snapshots/$n ] || { fail "no root for copy $n"; continue; }
  part $d/linux.efi uname; part $d/linux.efi linux
  cmp $T/linux /.snapshots/$n/usr/lib/modules/$(cat $T/uname)/vmlinuz || fail "copy $n: kernel and modules differ"
  grep -q "subvol=snapshots/$n\( \|\$\)" $C || fail "copy $n is not in the menu"
done
[ "$(grep -c '^# wallace-snapshot: begin' $C)" -le 1 ] || fail "two blocks in the menu"
grep -qx 'editor_enabled: no' $C || fail "the menu's editor is on"
[ "$(grep -cx /Rescue $C) $(grep -cx /Wallace $C) $(grep '^/' $C | tail -1)" = '1 1 /Rescue' ] || fail "the rescue entry is not the last one"
[ "$(cat /home/owner/file)" = "from the start" ] || fail "/home/owner/file changed"
for f in /.snapshots/new /.snapshots/rollback; do [ ! -e $f ] || fail "$f is left"; done
rm -r $T; exit $bad'''
SHIM = r'''#!/bin/bash
echo x >> /run/shim/count; n=$(wc -l < /run/shim/count)
[ "$n" != "$(cat /run/shim/at)" ] || { echo b > /proc/sysrq-trigger; sleep 99; }
exec /usr/bin/${0##*/} "$@"'''


SLOTS = threading.Semaphore(4 if SLOW == 1 else os.cpu_count())   # machines at a time, with one processor each


class Failed(Exception):
    pass


class Off(Exception):
    pass


class VM:
    def __init__(self, disk, log, pick=1, extra=()):
        """Start; with pick > 1 choose that entry of the menu with the arrow and return keys."""
        SLOTS.acquire()
        self.name, self.output, self.seen = log.name, queue.Queue(), ''
        self.sockets = Path(tempfile.mkdtemp(prefix='wsb.', dir='/tmp'))  # macOS allows 104 bytes for a socket's path
        # acpi=off: the image's kernel has no ACPI, so the firmware must hand it a device tree.
        self.process = subprocess.Popen([
            'qemu-system-aarch64', '-machine', 'virt,gic-version=3,acpi=off', *ACCEL[:4], '-smp', '1', '-m', '2G',
            '-display', 'none', '-monitor', 'none', '-no-reboot', '-device', 'virtio-gpu-pci', '-device', 'qemu-xhci', '-device', 'usb-kbd',
            '-drive', f'if=pflash,format=raw,readonly=on,file={EDK2}', '-drive', f'if=none,id=d,format=qcow2,file={disk}',
            '-device', 'nvme,serial=wallace-test,drive=d,logical_block_size=4096,physical_block_size=4096',
            '-qmp', f'unix:{self.sockets}/qmp,server=on,wait=off', '-serial', 'stdio', *(extra or ('-nic', 'none'))],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        self.log = log.open('ab')
        threading.Thread(target=self.read, daemon=True).start()
        try:
            if pick > 1:
                self.wait('BdsDxe: starting', 60, 'Limine')
                self.open_menu()
                for key in ['down'] * (pick - 1) + ['ret']:
                    self.press(key)
            self.wait('@@root@@\n', 90, 'root shell')
        except BaseException:
            self.close()
            raise

    def __enter__(self):
        return self

    def __exit__(self, kind, *_):
        self.close()

    def close(self):
        if self.process.poll() is None:
            self.process.kill()
        self.process.wait()
        shutil.rmtree(self.sockets, ignore_errors=True)
        SLOTS.release()

    def read(self):
        while data := self.process.stdout.read1(65536):
            self.log.write(data)
            self.log.flush()
            self.output.put(data.decode(errors='replace').replace('\r', ''))
        self.output.put(None)

    def wait(self, pattern, seconds, what):
        seconds *= SLOW
        end = time.monotonic() + seconds
        while not (match := re.search(pattern, self.seen)):
            try:
                data = self.output.get(timeout=max(0.01, end - time.monotonic()))
            except queue.Empty:
                raise Failed(f'{self.name}: no {what} after {seconds} s; last: {self.seen[-300:]!r}') from None
            if data is None:
                raise Off(self.name)
            self.seen = ESCAPE.sub('', self.seen + data)   # the menu is drawn letter by letter
        self.seen = self.seen[match.end():]
        return match

    def press(self, key):
        with socket.socket(socket.AF_UNIX) as link:
            link.settimeout(20)
            link.connect(f'{self.sockets}/qmp')
            stream = link.makefile('rw')
            stream.readline()
            for command in ({'execute': 'qmp_capabilities'}, {'execute': 'send-key', 'arguments': {'keys': [{'type': 'qcode', 'data': key}], 'hold-time': 60}}):
                stream.write(json.dumps(command) + '\n')
                stream.flush()
                while 'return' not in json.loads(stream.readline()):
                    pass
        time.sleep(0.25 if SLOW == 1 else 1)

    def open_menu(self):
        """The menu is hidden; a key opens it. This one does nothing in the open menu."""
        for _ in range(40):
            self.press('x')
            try:
                self.wait('ENTER Boot', 0.2 / SLOW, 'boot menu')   # the menu waits only 2 s for a key
                return time.sleep(0.5)
            except Failed:
                pass
        raise Failed(f'{self.name}: no key opened the boot menu')

    def try_(self, command, seconds=120):
        """(exit status, output) of one line in the root shell."""
        assert '\n' not in command and len(command) < 4000
        self.seen = ''
        self.process.stdin.write(command.encode() + b'\n')
        self.process.stdin.flush()
        match = self.wait(r'(?s)^(.*?)@@done (\d+)@@\n', seconds, f'answer to: {command[:60]}')
        return int(match[2]), match[1].strip()

    def run(self, command, seconds=120):
        status, output = self.try_(command, seconds)
        if status:
            raise Failed(f'{self.name}: {command[:90]} -> {status}\n{output[-1500:]}')
        return output

    def put(self, path, text):
        self.run(f'mkdir -p {Path(path).parent}; echo {base64.b64encode(text.encode()).decode()} | base64 -d > {path}; chmod 755 {path}')

    def off(self):
        try:
            self.try_('systemctl --no-block poweroff', 30)
            self.wait('(?!)', 60, 'power off')
        except Off:
            pass
        self.process.wait(30 * SLOW)

    # ---- what a healthy system is
    def menu(self):
        """The titles in the boot menu, in order."""
        return re.findall(r'(?m)^/(.*)$', self.run('cat /boot/efi/limine.conf'))

    def entry(self, words):
        return next(i for i, title in enumerate(self.menu(), 1) if words in title)

    def healthy(self, root, kernel):
        same(self.run('findmnt -no FSROOT /; uname -r').split(), [root, kernel], f'{self.name}: root and kernel')
        self.run('modprobe dummy && modprobe veth && grep -q ^veth /proc/modules')
        same(self.run('systemctl --failed --plain --no-legend'), '', f'{self.name}: failed units')
        if root == '/root':
            # Aurora's checker, which knows only its own title for the first entry.
            self.run("""sed "s|^    want = |&title if title == '/Wallace' else |" /usr/lib/aurora/aurora-limine-check | python3 - --require""")

    def audit(self):
        self.put('/run/audit', AUDIT)
        self.run('bash /run/audit')

    def cut_at(self, number, command):
        """Run with a power loss before the number-th file operation. True: the power went."""
        self.run('rm -rf /run/shim; mkdir /run/shim')
        self.put('/run/shim/mv', SHIM)
        self.run(f'cd /run/shim; for c in cp btrfs rm install mkdir touch rmdir sync; do ln mv $c; done; echo {number} > at')
        try:
            self.status, self.said = self.try_(f'PATH=/run/shim:$PATH; hash -r; {command}')
            return False
        except Off:
            return True


def same(have, want, what):
    if have != want:
        raise Failed(f'{what}: {have!r}, not {want!r}')


def has(text, words, what):
    if words not in text:
        raise Failed(f'{what}: no {words!r} in {text[-800:]!r}')


class Disk:
    def __init__(self, work, name, base=None):
        self.file, self.work, self.name, self.boots = work / f'{name}.qcow2', work, name, 0
        self.file.unlink(missing_ok=True)
        (work / f'{name}.log').unlink(missing_ok=True)
        base = base.file if base else work / 'base.img'
        subprocess.run(['qemu-img', 'create', '-q', '-f', 'qcow2', '-F', base.suffix[1:].replace('img', 'raw'), '-b', base, self.file], check=True)

    def boot(self, pick=1, extra=()):
        self.boots += 1
        return VM(self.file, self.work / f'{self.name}.log', pick, extra)

    def delete(self):
        self.file.unlink()


def say(text):
    print(f'      {threading.current_thread().name}: {text}', flush=True)


# ---- the cases ---------------------------------------------------------------------------------------------------------
def updated(work, name, before=()):
    """A disk where the kernel has been updated, and marks were left before and after."""
    disk = Disk(work, name)
    with disk.boot() as vm:
        vm.healthy('/root', OLD)
        for command in before:
            vm.run(command)
        vm.run('touch /etc/mark-old; echo old > /home/owner/old')
        has(vm.run(NEW_KERNEL), 'This system is kept as', 'update')
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', NEW)
        vm.audit()
        vm.run('touch /etc/mark-new; echo new > /home/owner/new')
        disk.old = vm.entry('before the update')
        disk.titles = vm.menu()
        vm.off()
    return disk


def flow(work):
    disk = updated(work, 'flow')
    say(f'updated; menu: {disk.titles}')
    with disk.boot(disk.old) as vm:
        vm.healthy('/snapshots/1', OLD)
        vm.run('test -e /etc/mark-old && test ! -e /etc/mark-new && test -e /home/owner/new')
        same(vm.run('stat -c %a /.snapshots'), '700', 'mode of /.snapshots')
        say('started "before the update" by keyboard: the old kernel, its modules load, /home has the new files')
        has(vm.run('wallace rollback'), 'Done. Restart now.', 'rollback')
        has(vm.run('wallace rollback'), 'The rollback is done', 'the same again')
        same(vm.run('cat /var/log/update-aura.log'), f'update-aura {OLD}', 'update-aura')
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', OLD)
        vm.audit()
        vm.run('test -e /etc/mark-old && test ! -e /etc/mark-new && test -e /home/owner/new')
        vm.run('test ! -e /var/lib/pacman/db.lck && test -e /.snapshots/2/etc/mark-new')
        say(f'after the rollback: the old kernel starts by itself; menu: {vm.menu()}')
        has(vm.try_('wallace rollback')[1], 'this is the normal system', 'rollback in the normal system')
        vm.run(NEW_KERNEL)
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', NEW)
        vm.audit()
        say(f'updated again; menu: {vm.menu()}')
        newest = vm.entry('before the update')
        vm.off()
    with disk.boot(newest) as vm:
        vm.healthy('/snapshots/3', OLD)
        vm.run('wallace rollback')
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', OLD)
        vm.audit()
        left = vm.entry('before the rollback')
        say(f'second rollback; menu: {vm.menu()}')
        vm.off()
    with disk.boot(left) as vm:
        vm.healthy('/snapshots/4', NEW)
        vm.run('wallace rollback')
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', NEW)
        vm.audit()
        same(vm.run('cat /home/owner/old /home/owner/new'), 'old\nnew', '/home')
        say('and back to the system that was left: the new kernel, /home complete')
        vm.off()
    return disk


def demo(version, later=LATER):
    return f'{later}pacman -U --noconfirm /root/pkgs/wallace-demo-{version}-1-any.pkg.tar.*'


STATE = ('md5sum /boot/efi/limine.conf; find /boot /.snapshots -maxdepth 6 -path "/.snapshots/*/*" -prune -o -type f -printf "%p %s\\n" | sort;'
         ' ls /.snapshots; pacman -Q')


COPIES = 'echo $(ls /.snapshots) / $(ls /boot/efi/Wallace/snapshots)'


def refuse(work):
    disk = Disk(work, 'refuse')

    def stops(vm, words, what, command=NEW_KERNEL):
        before = vm.run(STATE)
        status, output = vm.try_(command)
        has(output, words, what)
        same((status != 0, vm.run(STATE) == before), (True, True), f'{what}: it stopped, and nothing changed')
        vm.run('test ! -e /var/lib/pacman/db.lck')
        say(f'{what}: ' + next(line for line in output.splitlines() if 'STOP' in line)[:230])

    with disk.boot() as vm:
        vm.run('fallocate -l $(($(df -B1 --output=avail /boot/efi | tail -1) - 100000000)) /boot/efi/full')
        stops(vm, 'the EFI partition has room for', 'EFI partition full')
        vm.run('rm /boot/efi/full; cp -a /usr/lib/modules/$(uname -r)/vmlinuz /root/v; printf x >> /usr/lib/modules/$(uname -r)/vmlinuz')
        stops(vm, 'is not the one that is installed', 'UKI does not match the modules')
        vm.run('mv /root/v /usr/lib/modules/$(uname -r)/vmlinuz; umount /.snapshots')
        stops(vm, 'is not mounted', '/.snapshots not mounted')
        vm.run('mount /.snapshots; umount -R /boot')
        stops(vm, '/boot is not mounted', '/boot not mounted')
        vm.run('mount /boot; mount /boot/efi; truncate -s 600M /root/other; mkfs.vfat -F32 /root/other; mount -o loop /root/other /mnt; cp /boot/efi/limine.conf /mnt/; umount /mnt')
        vm.run('mount -o loop /root/other /boot/efi')
        stops(vm, "is not this system's own partition", "another disk's EFI partition")
        vm.run('umount /boot/efi; findmnt /boot/efi; rm /root/other')
        vm.run(NEW_KERNEL)
        old = vm.entry('before the update')
        vm.off()
    with disk.boot(old) as vm:
        stops(vm, 'this is an older copy', 'update inside a copy')
        vm.run('cp -a /usr/lib/modules/$(uname -r)/vmlinuz /root/v; printf x >> /usr/lib/modules/$(uname -r)/vmlinuz')
        stops(vm, 'do not belong together', 'rollback to a copy with another kernel', 'wallace rollback')
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', NEW)
        vm.off()
    return disk


def prune(work):
    disk = Disk(work, 'prune')
    with disk.boot() as vm:
        for version in (2, 3, 4):
            vm.run(demo(version))
        same(vm.run(COPIES), '1 2 3 / 1 2 3', 'three copies')
        titles = vm.menu()
        has(vm.run(demo(3, '')), 'This system is kept as', 'a second run of the same update')
        vm.run(demo(4, ''))
        same((vm.run(COPIES), vm.menu()), ('1 2 3 / 1 2 3', titles), 'copies and menu after two more runs of the same update')
        vm.run('grep -rqx 3-1 /.snapshots/3/var/lib/pacman/local/wallace-demo-*/desc')   # from before its first run
        # What an interrupted run leaves, and what belongs to the owner.
        vm.run('cd /boot/efi/Wallace/snapshots; mkdir 90; cp 3/linux.efi 90/; btrfs -q subvolume create /.snapshots/90; btrfs -q subvolume create /.snapshots/new')
        vm.run('btrfs -q subvolume create /.snapshots/mine; btrfs -q subvolume create /.snapshots/50; btrfs -q subvolume create /.snapshots/1/inside')
        has(vm.run(demo(5)), '/.snapshots/1 stays', 'a copy with a subvolume in it')
        same(vm.run(COPIES), '1 2 3 50 51 mine / 2 3 51', 'after the fourth update')
        same(len(vm.menu()), 5, 'entries in the menu')   # with the rescue entry
        vm.audit()
        free = vm.run('df -h --output=used,size /boot/efi | tail -1; stat -c %s /boot/efi/Aurora/limine/*/linux.efi').split()
        say(f'three copies kept, leftovers gone, the owner\'s subvolumes untouched; EFI partition: {free[0]} of {free[1]} used, one UKI {int(free[2]) >> 20} MB')
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', OLD)
        vm.off()
    return disk


def every_cut(work, name, one):
    """one(disk, number) for each number until nothing was left to cut; four at a time. Returns how many."""
    base = updated(work, name, [demo(2), demo(3)])   # with this one three copies, so the oldest is removed on the way

    def task(number):
        threading.current_thread().name = f'{name} {number}'
        disk = Disk(work, f'{name}-{number}', base)
        cut = one(disk, number, base.old)
        disk.delete()
        return cut

    results, number = {}, 0
    with ThreadPoolExecutor(4) as pool:
        while all(results.values()):
            for number, cut in zip(range(number + 1, number + 9), pool.map(task, range(number + 1, number + 9))):
                results[number] = cut
    return base, sum(results.values()), results


def cut_take(work):
    def one(disk, number, _):
        with disk.boot() as vm:
            cut = vm.cut_at(number, '/usr/lib/wallace/wallace-snapshot take')
            if not cut:
                same(vm.status, 0, 'take without a cut')
                vm.off()
        with disk.boot() as vm:
            vm.healthy('/root', NEW)
            same(vm.run('ls /.snapshots | grep -cx "[0-9]*"') in '2 3 4'.split(), True, 'copies after the cut')
            vm.run('/usr/lib/wallace/wallace-snapshot resume')   # as "wallace update" does; plain pacman is refused when the copy was complete
            vm.run(demo(4))
            vm.run('test ! -e /.snapshots/updating')
            vm.audit()
            same(vm.run('ls /boot/efi/Wallace/snapshots | wc -l'), '3', 'copies after the next update')
            vm.off()
        return cut

    base, cuts, _ = every_cut(work, 'cut-take', one)
    say(f'{cuts} places to cut the power: the system started every time, and the next update passed')

    # The packages are replaced, the EFI partition still has the old kernel: the one moment the normal entry is wrong.
    disk = Disk(work, 'cut-update')
    with disk.boot() as vm:
        vm.put('/etc/pacman.d/hooks/50-cut.hook', '[Trigger]\nOperation = Upgrade\nType = Package\nTarget = *\n[Action]\nWhen = PostTransaction\nExec = /bin/sh -c "sync; echo b > /proc/sysrq-trigger; sleep 99"\n')
        try:
            vm.run(NEW_KERNEL)
            raise Failed('the power was not cut in the update')
        except Off:
            pass
    with disk.boot() as vm:
        same(vm.run('uname -r; ls /usr/lib/modules').split(), [OLD, NEW], 'after the cut: old kernel, new modules')
        old = vm.entry('before the update')
        vm.run('rm -f /var/lib/pacman/db.lck')
        has(vm.try_(demo(2))[1], 'the last update did not finish', 'the next update')
        vm.off()
    with disk.boot(old) as vm:
        vm.healthy('/snapshots/1', OLD)
        vm.run('wallace rollback; rm /.snapshots/2/etc/pacman.d/hooks/50-cut.hook')
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', OLD)
        vm.run('rm /etc/pacman.d/hooks/50-cut.hook')
        vm.run(NEW_KERNEL)
        vm.off()
    with disk.boot() as vm:
        vm.healthy('/root', NEW)
        vm.off()
    say('power lost between new modules and their initramfs: the copy starts, rollback, the update passes')
    disk.delete()
    return base


def cut_rollback(work):
    seen = {}

    def one(disk, number, old):
        with disk.boot(old) as vm:
            cut = vm.cut_at(number, 'wallace rollback')
            if not cut:
                same(vm.status, 0, f'rollback without a cut: {vm.said}')
                vm.off()
        with disk.boot() as vm:   # nobody at the keyboard
            root, kernel = vm.run('findmnt -no FSROOT /; uname -r').split()
            vm.healthy(root, kernel)
            seen[number] = f'{root} {"old" if kernel == OLD else "new"}'
            same((root, kernel) in (('/root', OLD), ('/root', NEW), ('/snapshots/3', OLD)), True, f'started {root} {kernel}')
            status, output = vm.try_('wallace rollback')
            if root != '/root':
                same(status, 0, f'finish the rollback: {output}')
            vm.off()
        if (root, kernel) == ('/root', NEW):   # it had not begun
            with disk.boot(old) as vm:
                vm.run('wallace rollback')
                vm.off()
        with disk.boot() as vm:
            vm.healthy('/root', OLD)
            vm.audit()
            vm.run('test ! -e /etc/mark-new && test -e /home/owner/new && ls /.snapshots/*/etc/mark-new')
            same(vm.run('ls /boot/efi/Wallace/snapshots | wc -l'), '3', 'copies')
            vm.off()
        return cut

    base, cuts, _ = every_cut(work, 'cut-rollback', one)
    say(f'{cuts} places to cut the power: a consistent system started by itself every time, and the rollback was finished')
    say('what started: ' + ', '.join(f'{n} {seen[n]}' for n in sorted(seen)))
    return base


CASES = {'flow': flow, 'refuse': refuse, 'prune': prune, 'cut-take': cut_take, 'cut-rollback': cut_rollback}


def main():
    work, failed = Path(sys.argv[1]), []

    def case(name):
        threading.current_thread().name = name
        start = time.monotonic()
        try:
            CASES[name](work).delete()
            print(f'ok    {name} ({time.monotonic() - start:.0f} s)', flush=True)
        except (Failed, Off, StopIteration, subprocess.SubprocessError) as error:
            failed.append(name)
            print(f'FAIL  {name}: {type(error).__name__} {error}\n      disk and serial log: {work}/{name}*', flush=True)

    with ThreadPoolExecutor(5) as pool:
        list(pool.map(case, sys.argv[2:]))
    print(f'test-wallace-snapshot-boot: {"FAILED: " + " ".join(failed) if failed else "passed"}')
    sys.exit(bool(failed))


if __name__ == '__main__':
    main()
