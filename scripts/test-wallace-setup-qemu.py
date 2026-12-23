#!/usr/bin/env python3
"""The screens before the first sign-in on an encrypted image in QEMU, answered with real key presses.

  IMAGE_PODMAN=docker scripts/test-wallace-setup-qemu.py <finalize output> <new work dir> [case]...

The image must have wallace-setup, gum and zsh in it. "no" runs first: it encrypts the one real disk, and freezes a layer of it
(qcow2) at each point where a power cut could hurt. The other cases go on from those layers, two at a time.

  no      Norwegian: a short password, two that differ, then one with æøå. Next start: that password; then the recovery key
  us      US keyboard and a password whose keys lie elsewhere on a Norwegian one; then wallace setup keyboard (German),
          language and timezone as the user; then the menu's own entry, the one-file kernel that a Mac starts
  cut-*   the power goes: no more questions than needed, and in the end only the typed password and the recovery key open the disk
  kill    QEMU killed while the disk takes the password; then another password is typed than before
  text    aurora.firstboot=text gives Aurora's own questions
  broken  without gum our unit fails, and Aurora's own questions come

No network for the guest. Stops when less than 70 GB are free; uses about 25 GB, and deletes the disks when all
has passed. A work dir with the layers of an earlier "no" is used again. Uses scripts/image/test-image.sh for the disk and
test_image_vm.py for the machine. Passwords here are made up. Exit 0: all passed.
"""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE / 'image'))
import test_image_vm as vmlib  # noqa: E402
from test_image_vm import (Checks, DISK, Failed, FIRST, VM, enter, finished, keyboard, lit, opens, password, recovery_key, screens,  # noqa: E402
                           see)

ESP_PART = re.search(r'^ESP_PART=(\S+)', (HERE / 'image/test-image.sh').read_text(), re.M)[1]
if '-smp' in vmlib.ACCEL:  # two machines at a time
    vmlib.ACCEL[vmlib.ACCEL.index('-smp') + 1] = '2'
NO, US, DE = 'no-mac', 'us-mac', 'de-mac'
vmlib.KEYS[US] = {'@': ['shift', '2'], '-': ['minus'], '/': ['slash'], ';': ['semicolon'], ' ': ['spc']}
PASSWORD = {NO: 'blåbær-ø@42', US: 'wal-@/;42', DE: 'crazy-42'}
SLOT = DISK + 'cryptsetup luksDump --dump-json-metadata $d | python3 -c "import json,sys; sys.exit(\'%s\' %s json.load(sys.stdin)[\'keyslots\'])"'
# Where the power goes in "no": name, and what is true in the guest from that moment on.
CUTS = {
    'account': 'grep -q ^ada: /etc/shadow',
    'slot': SLOT % (1, 'not in'),
    'recovery': f'[ -e {FIRST}/recovery-key ]',
    'retired': SLOT % (0, 'in'),
    'rekeyed': f'[ -e {FIRST}/disk-rekeyed ]',
}


def opened(vm):
    vm.wait('@@root@@', 300, 'root file system without a password')


def result(vm, layout, text, random_key, old=None):
    """What must be true when the screens are over, however often they were interrupted."""
    ok = Checks(vm)
    ok('the password opens the disk', opens(text))
    ok('two key slots', DISK + 'cryptsetup luksDump --dump-json-metadata $d | python3 -c "import json,sys; sys.exit(len(json.load(sys.stdin)[\'keyslots\']) != 2)"')
    ok('the random key no longer opens it', DISK + f"echo {random_key} | base64 -d | cryptsetup open --test-passphrase --key-file=- $d; [ $? = 2 ]")
    ok('no copy of the random key', f'! ls /boot/omarchy/luks-key {FIRST}/luks-key 2>/dev/null')
    if old:
        ok('nor does the password from before the cut', opens(old) + '; [ $? = 2 ]')
    ok('one user, ada, in wheel, with zsh and a home of its own', 'getent passwd | awk -F: \'$3 >= 1000 && $3 < 60000\' | grep -c . | grep -qx 1 && id -nG ada | grep -qw wheel && '
       '[ "$(getent passwd ada | cut -d: -f5-7)" = "Ada Lovelace:/home/ada:/usr/bin/zsh" ] && [ "$(stat -c %U /home/ada)" = ada ]')
    ok('the account has the same password', f"printf '%s\\0' '{text}' | /usr/bin/unix_chkpwd ada nonull")
    ok('keyboard: console, desktop and disk screen', f'grep -qx KEYMAP={layout} /etc/vconsole.conf && grep -qx XKBLAYOUT={layout[:2]} /etc/vconsole.conf && '
       f'grep -q \'"XkbLayout" "{layout[:2]}"\' /etc/X11/xorg.conf.d/00-keyboard.conf && cd $(mktemp -d) && for i in /boot/initramfs-*.img; do '
       f'lsinitcpio -x $i etc/vconsole.conf && grep -qx KEYMAP={layout} etc/vconsole.conf || exit 1; done')
    ok('the password handed over is gone', '! ls /run/aurora-firstboot/password 2>/dev/null')
    ok('no secret in the journal or a file', f"printf '%s\\n' '{text}' > /run/wallace-test/secret; ! journalctl -b -o cat | grep -aqFf /run/wallace-test/secret && "
       '! grep -rlaFf /run/wallace-test/secret /etc /var/log /var/lib /var/tmp /tmp /root /home /run --exclude-dir=wallace-test --exclude-dir=pacman')
    if ok.bad:
        raise Failed(f'{ok.bad} check(s) failed')


# Every program's arguments and environment, again and again while the password is typed and used. The control is one that has it.
WATCH = ("setsid bash -c 'while :; do for f in $(grep -alFf /run/wallace-test/secret /proc/[0-9]*/cmdline /proc/[0-9]*/environ 2>/dev/null); do "
         "echo $f $(cat ${f%/*}/comm) >> /run/wallace-test/leaks; done; done' > /dev/null 2>&1 &")


def signs_in(vm, text, layout):
    finished(vm)
    vm.shell('chvt 3')
    vm.prompt('login:', 3)
    vm.type('ada', layout)
    vm.prompt('Password:', 3)
    vm.type(text, layout)
    if vm.shell('for i in $(seq 20); do loginctl list-sessions --no-legend | grep -w ada && exit 0; sleep 1; done; exit 1', 30)[0]:
        raise Failed('the console login refused what the keys typed')
    print('  ok: signs in with the same keys', flush=True)


class Disk:
    """A folder with one virtual disk and what test-image.sh needs beside it."""

    def __init__(self, work, name, source=None):
        self.work, self.boots, self.key = work / name, 0, ''
        self.name, self.image = name, self.work / 'start.img'
        shutil.rmtree(self.work, ignore_errors=True)
        self.work.mkdir()
        if source:
            for item in ('image.json', 'keymap', 'test.cpio', 'key'):
                shutil.copy(source / item, self.work)
            self.key = (source / 'key').read_text()
            layer = source / f'{name}.qcow2'
            layer = layer if layer.exists() else source / 'start.img'
            self.image = self.work / 'disk.qcow2'
            subprocess.run(['qemu-img', 'create', '-q', '-f', 'qcow2', '-b', layer, '-F', kind(layer), self.image], check=True)

    def step(self, *arguments):
        subprocess.run([HERE / 'image/test-image.sh', '--step', self.work, *arguments], check=True)

    def boot(self, menu=False, command=''):
        """Start the kernel and initramfs that are on the EFI partition now. test-image.sh gets that part of the disk only."""
        self.boots += 1
        head, size = self.work / 'head.img', json.loads((self.work / 'image.json').read_text())['efi_bytes'] + (16 << 20)
        part = f'driver=raw,size={size},file.driver={kind(self.image)},file.file.driver=file,file.file.filename={self.image}'
        subprocess.run(['qemu-img', 'convert', '-O', 'raw', '--image-opts', part, head], check=True)
        os.truncate(head, json.loads(subprocess.check_output(['qemu-img', 'info', '--output=json', self.image]))['virtual-size'])
        self.step('menu' if menu else 'refresh', head.name)
        if menu:
            os.truncate(head, size)
            subprocess.run(['qemu-img', 'convert', '-n', '-f', 'raw', '--target-image-opts', head, part], check=True)
        head.unlink()
        if command:
            menu_file = self.work / 'limine.conf'
            menu_file.write_text(re.sub(r'(?m)^( *cmdline: .*)$', rf'\1 {command}', menu_file.read_text()))
        return VM(self.work, ESP_PART, self.image, f'boot{self.boots}', menu=menu,
                  drive=f',format={kind(self.image)},discard=unmap,detect-zeroes=unmap')

    def freeze(self, vm, following):
        """What a power cut would leave at this moment stays in the present file; the machine goes on in a new one."""
        self.image = self.work / f'{following}.qcow2'
        vm.qmp('blockdev-snapshot-sync', **{'device': 'disk', 'snapshot-file': str(self.image), 'format': 'qcow2'})


def kind(image):
    return 'qcow2' if image.suffix == '.qcow2' else 'raw'


def gone(disk):
    """Emptied first: Docker's machine on a Mac keeps deleted files open, and their space."""
    os.truncate(disk, 0)
    disk.unlink()


def case_no(work, image):
    disk, moments = Disk(work, 'no'), [*CUTS, None]
    text = PASSWORD[NO]
    for item in ('image.json', 'root.img', 'boot.img'):
        subprocess.run(['cp', *(['-c'] if sys.platform == 'darwin' else ['--reflink=auto']), image / item, disk.work / item], check=True)
    subprocess.run(['cp', '-R', image / 'esp', disk.work / 'esp'], check=True)
    disk.step('prepare')
    disk.step('assemble', 'start.img')
    for item in ('root.img', 'boot.img'):
        (disk.work / item).unlink()
    with disk.boot() as vm:
        vm.wait('@@root@@', 1800, 'encrypted root file system')
        see(vm, 'Which keyboard do you have?', 300)
        vm.picture('1-keyboard')
        if not lit(disk.work / 'boot1.1-keyboard.png'):
            raise Failed('the questions are there, but the screen is black')
        disk.key = vm.shell('base64 -w0 /boot/omarchy/luks-key')[1]
        (disk.work / 'key').write_text(disk.key)
        ok = Checks(vm)
        ok('control: until now the random key opens the disk', DISK + f"echo {disk.key} | base64 -d | cryptsetup open --test-passphrase --key-file=- $d")
        disk.freeze(vm, 'cut-account')
        vm.shell(f"printf '%s\\n' '{text}' > /run/wallace-test/secret; {WATCH}")
        ok('control: the watcher sees a password in an argument', f"sh -c 'sleep 1; :' '{text}'; sleep 1; grep cmdline /run/wallace-test/leaks && : > /run/wallace-test/leaks")
        keyboard(vm)
        see(vm, 'System language')
        vm.picture('2-language')
        vm.press('esc')  # one screen back
        keyboard(vm)
        enter(vm, 'System language')
        enter(vm, 'Time zone')
        enter(vm, 'Your name', 'Ada:', NO)
        see(vm, 'A colon cannot')
        enter(vm, 'Your name', 'Ada Lovelace', NO)
        enter(vm, 'Username', 'audio', NO, clear=3)
        see(vm, 'already uses that name')
        enter(vm, 'Username')
        vm.picture('4-you')
        enter(vm, 'Name of this Mac')
        enter(vm, 'Password (8 characters', 'short', NO)
        see(vm, 'too short')
        enter(vm, 'Password (8 characters', text, NO)
        enter(vm, 'Type it again', text[:-1], NO)
        see(vm, 'did not match')
        vm.picture('5-password')
        enter(vm, 'Password (8 characters', text, NO)
        see(vm, 'Type it again')
        for character in text:
            vm.press(*vmlib.keys_for(character, NO))
        vm.press('ret')
        for (name, true), following in zip(CUTS.items(), moments[1:]):
            if vm.shell(f'for i in $(seq 6000); do {{ {true}; }} 2>/dev/null && exit 0; sleep 0.01; done; exit 1', 120)[0]:
                raise Failed(f'never saw the moment "{name}"')
            disk.freeze(vm, f'cut-{following}' if following else 'end')
        see(vm, 'Press Enter once you have written it down.', 300)
        vm.picture('6-recovery')
        ok('no password in an argument or the environment of any program', 'sort /run/wallace-test/leaks | uniq -c; [ ! -s /run/wallace-test/leaks ]')
        recovery = recovery_key(vm)
        result(vm, NO, text, disk.key)
        ok('sudo asks for the password', '! runuser -u ada -- sudo -kn true && ' + f"printf '%s\\n' '{text}' | runuser -u ada -- sudo -kS true")
        finished(vm)
        ok('our unit is done', '[ "$(systemctl is-active wallace-owner-setup.service aurora-firstboot.service | sort -u)" = active ]')
        vm.picture('7-login')
        if ok.bad:
            raise Failed(f'{ok.bad} check(s) failed')
        vm.off()
    with disk.boot() as vm:
        vm.unlock(text, NO)
        signs_in(vm, text, NO)
        if not vm.shell('systemctl is-active -q wallace-owner-setup.service')[0]:
            raise Failed('the screens came again')
        vm.off()
    with disk.boot() as vm:
        vm.unlock(recovery, NO)
        print('  ok: the recovery key opens the disk', flush=True)
        vm.off()


def case_us(disk):
    text = PASSWORD[US]
    with disk.boot() as vm:
        opened(vm)
        screens(vm, US, down=1, proof='a-@/;')
        password(vm, text, US)
        recovery_key(vm)
        result(vm, US, text, disk.key)
        vm.off()
    with disk.boot() as vm:
        vm.unlock(text, US)
        signs_in(vm, text, US)
        vm.type('clear; wallace setup keyboard', US)
        ada_sees(vm, 'symbols in your password may')
        ada_sees(vm, 'Which keyboard')
        for _ in range(4):
            vm.press('down')
        vm.press('ret')
        ada_sees(vm, 'password for ada')
        vm.type(text, US)
        ada_sees(vm, 'Try it')
        vm.type('zy', DE)
        ada_sees(vm, 'Your keyboard is now German', 180)
        vm.type('clear', DE)
        vm.type('wallace setup language', DE)
        ada_sees(vm, 'System language')
        vm.press('down')
        vm.press('ret')
        ada_sees(vm, 'starts at your next')
        vm.type('clear', DE)
        vm.type('wallace setup timezone', DE)
        ada_sees(vm, 'Time zone')
        vm.press('down')
        vm.press('ret')
        ada_sees(vm, 'type to search')
        vm.type('copenhagen', DE)
        time.sleep(3)
        ok = Checks(vm)
        ok('German: console, desktop and disk screen', 'grep -qx KEYMAP=de-mac /etc/vconsole.conf && grep -qx XKBLAYOUT=de /etc/vconsole.conf && cd $(mktemp -d) && '
           'for i in /boot/initramfs-*.img; do lsinitcpio -x $i etc/vconsole.conf && grep -qx KEYMAP=de-mac etc/vconsole.conf || exit 1; done')
        ok('Norwegian language, in both files', '[ "$(cat /etc/locale.conf)" = LANG=nb_NO.UTF-8 ] && [ "$(grep -E "^(LANG|LC_)" /etc/environment)" = LANG=nb_NO.UTF-8 ] && '
           '[ "$(stat -c %a /etc/environment)" = 644 ]')
        ok('time zone', 'readlink /etc/localtime | grep -q Europe/Copenhagen')
        if ok.bad:
            raise Failed(f'{ok.bad} check(s) failed: {vm.screen(3)[-300:]}')
        # Aurora writes the one-file kernel only on a Mac that needs it. The same program again, told that this is an M4 Pro.
        code, said = vm.shell("printf 'apple,t6040\\0' > /run/mac; AURORA_LIMINE_COMPATIBLE=/run/mac /usr/lib/aurora/aurora-limine-update 2>&1", 120)
        if code:
            raise Failed(f'aurora-limine-update: {said}')
        vm.off()
    # The keys that type the same password on a German keyboard, and the entry a Mac starts: the UKI.
    vmlib.KEYS[DE] |= {'@': ['alt', 'l'], '/': ['shift', '7'], ';': ['shift', 'comma']}
    with disk.boot(menu=True) as vm:
        vm.unlock(text, DE)
        if vm.shell('ls /sys/firmware/efi/efivars/StubInfo-*')[0]:
            raise Failed('this was not the one-file kernel')
        print('  ok: the one-file kernel asks with the new keyboard too', flush=True)
        vm.off()


def ada_sees(vm, text, seconds=60):
    end = time.monotonic() + seconds * vmlib.SLOW
    while text not in vm.screen(3):
        if time.monotonic() > end:
            raise Failed(f'ada does not see "{text}" on console 3: {vm.screen(3)[-300:]!r}')
        time.sleep(0.3)
    time.sleep(0.3)


def case_cut(disk):
    moment, text = disk.name.removeprefix('cut-'), PASSWORD[NO]
    with disk.boot() as vm:
        if moment in ('retired', 'rekeyed'):
            vm.unlock(text, NO)  # the disk no longer opens by itself
        else:
            opened(vm)
        if moment == 'rekeyed':
            see(vm, 'Your recovery key', 120)  # and nothing is asked again
        else:
            keyboard(vm)
            enter(vm, 'System language')
            enter(vm, 'Time zone')
            see(vm, 'Type the password again, ada')
            password(vm, text, NO)
        recovery = recovery_key(vm)
        result(vm, NO, text, disk.key)
        if moment != 'rekeyed' and vm.shell(opens(recovery))[0]:
            raise Failed('the recovery key on the screen does not open the disk')
        vm.off()
    with disk.boot() as vm:
        vm.unlock(text, NO)
        signs_in(vm, text, NO)
        vm.off()


def case_kill(disk):
    before, text = 'gammelt passord', PASSWORD[NO]
    with disk.boot() as vm:
        opened(vm)
        screens(vm)
        password(vm, before, NO)
        if vm.shell(f'for i in $(seq 6000); do {{ {CUTS["slot"]}; }} 2>/dev/null && exit 0; sleep 0.01; done; exit 1', 120)[0]:
            raise Failed('the disk never took the password')
        vm.kill()
    with disk.boot() as vm:
        opened(vm)
        keyboard(vm)
        enter(vm, 'System language')
        enter(vm, 'Time zone')
        password(vm, text, NO)
        see(vm, 'the disk got another password')
        vm.press('down')
        vm.press('ret')
        recovery_key(vm)
        result(vm, NO, text, disk.key, old=before)
        vm.off()
    with disk.boot() as vm:
        vm.unlock(text, NO)
        signs_in(vm, text, NO)
        vm.off()


def aurora_asks(vm):
    see(vm, 'Linux username:', 300)
    if vm.shell(f'[ -e {FIRST}/pending ] && ! getent passwd ada')[0]:
        raise Failed('our screens had already made the account')


def case_text(disk):
    with disk.boot(command='aurora.firstboot=text') as vm:
        opened(vm)
        aurora_asks(vm)
        if vm.shell('[ "$(systemctl show -P ConditionResult wallace-owner-setup.service)" = no ]')[0]:
            raise Failed('our unit was not skipped')
        print("  ok: Aurora's questions, and our unit was skipped", flush=True)
        vm.kill()


def case_broken(disk):
    with disk.boot() as vm:
        opened(vm)
        see(vm, 'Which keyboard do you have?', 300)
        vm.shell('mv /usr/bin/gum /usr/bin/gum.gone; sync')
        vm.kill()
    with disk.boot() as vm:
        opened(vm)
        aurora_asks(vm)
        print("  ok: Aurora's questions after ours could not run", flush=True)
        vm.kill()


CASES = {'us': case_us, **{f'cut-{name}': case_cut for name in CUTS}, 'kill': case_kill, 'text': case_text, 'broken': case_broken}


def main():
    if len(sys.argv) < 3 or set(sys.argv[3:]) - {'no', *CASES}:
        sys.exit(__doc__)
    image, work = Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve()
    names = [name for name in sys.argv[3:] or CASES if name != 'no']
    start, failed = time.monotonic(), []

    def attempt(name, function, *arguments):
        began = time.monotonic()
        try:
            function(*arguments)
        except (Failed, subprocess.SubprocessError, OSError) as failure:
            failed.append(name)
            print(f'{name}: FAILED after {time.monotonic() - began:.0f} s: {failure}', flush=True)
            return False
        print(f'{name}: passed, {time.monotonic() - began:.0f} s', flush=True)
        return True

    def one(name):
        disk = Disk(work, name, work / 'no')
        if attempt(name, CASES[name], disk):
            gone(disk.image)

    if shutil.disk_usage(work.parent).free < 70e9:
        sys.exit('less than 70 GB free: not started')
    work.mkdir(exist_ok=True)
    if not (work / 'no/end.qcow2').exists() and not attempt('no', case_no, work, image):
        sys.exit(1)
    with ThreadPoolExecutor(2) as pool:
        list(pool.map(one, names))
    if not failed and not sys.argv[3:]:
        for layer in [work / 'no/start.img', *(work / 'no').glob('*.qcow2')]:
            gone(layer)
    print(f'test-wallace-setup-qemu: {"FAILED: " + " ".join(failed) if failed else "passed"}, {time.monotonic() - start:.0f} s')
    sys.exit(bool(failed))


if __name__ == '__main__':
    main()
