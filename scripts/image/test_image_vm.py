#!/usr/bin/env python3
"""The virtual machine of test-image.sh: starts QEMU, presses keys, and checks the installed system over the serial port.

  test_image_vm.py <work dir> <ESP partition UUID> first|menu|rescue|de|cut <disk>
  test_image_vm.py --self-check <work dir> <ESP partition UUID>

test-image.sh calls it and says what each run is. Passwords here are made up and printed.
"""
from itertools import groupby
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
import zlib

EDK2 = next((path for path in (Path(shutil.which('qemu-system-aarch64') or '/usr/bin/qemu').resolve().parents[1] / 'share/qemu/edk2-aarch64-code.fd',
                              Path('/usr/share/AAVMF/AAVMF_CODE.no-secboot.fd')) if path.is_file()), None)  # Homebrew, Fedora; Debian, Ubuntu
if sys.platform == 'darwin':
    ACCEL, SLOW = ['-accel', 'hvf', '-cpu', 'host', '-smp', '4'], 1
elif os.access('/dev/kvm', os.W_OK):
    ACCEL, SLOW = ['-accel', 'kvm', '-cpu', 'host', '-smp', '4'], 1
else:  # every limit below is multiplied: a time limit that passes means a hang, not a slow machine. Ubuntu's EDK2 hangs on `-cpu max`.
    ACCEL, SLOW = ['-accel', 'tcg', '-cpu', 'cortex-a76', '-smp', '2'], 20
USER, HOST, GERMAN = 'wtest', 'wtesthost', 'de-mac'
AURORA_GERMAN = 'de-latin1-nodeadkeys'  # for an image without our screens
# The physical key (QEMU's name, after the US label) of each character that is not on the same key everywhere. Fixed here and not
# read from the image: a wrong keymap in the image must fail. no-mac: @ is right of æ, as on a Norwegian Mac.
KEYS = {
    'no-mac': {'@': ['backslash'], 'ø': ['semicolon'], '-': ['slash'], 'æ': ['apostrophe'], 'å': ['bracket_left'], ' ': ['spc'], ':': ['shift', 'dot']},
    GERMAN: {'@': ['alt_r', 'l'], 'z': ['y'], 'y': ['z'], '-': ['slash'], ' ': ['spc']},
    AURORA_GERMAN: {'@': ['alt_r', 'q'], 'z': ['y'], 'y': ['z'], '-': ['slash']},
    'us': {'@': ['shift', '2'], '-': ['minus']},
}
PASSWORDS = {'no-mac': 'walla@ø42', GERMAN: 'walzer@42', AURORA_GERMAN: 'walzer@42', 'us': 'walla@-42'}
NEW = {'no-mac': 'nyere@ø-43', 'us': 'newer@-43'}   # what the rescue run changes the password to
SCREEN = tuple(os.environ.get('IMAGE_SCREEN', '3024x1890').split('x'))  # the size of the panel: the splash is another one on a small screen
SECOND = 'wallace.test=second'  # test-image.sh adds this entry
FIRST = '/var/lib/aurora/firstboot'
DISK = "d=/dev/disk/by-partuuid/$(sed -n 's/^partition=//p' /boot/omarchy/encrypt.state); "
MENU_CHECK = ("c=/boot/efi/limine.conf; cat $c; grep -qx 'editor_enabled: no' $c && [ $(grep '^/' $c | tail -1) = /Rescue ] && [ $(grep -cx /Rescue $c) = 1 ] && [ $(grep -cx /Wallace $c) = 1 ] && "
              "tail -2 $c | grep -q 'cmdline: root=.* plymouth.enable=0 systemd.unit=multi-user.target$'")
NO_HIBERNATION = ("grep -w nohibernate /proc/cmdline && grep disabled /sys/power/disk && ! grep cmdline: /boot/efi/limine.conf | grep -v nohibernate && "
            "for s in hibernate hybrid-sleep suspend-then-hibernate; do ! systemctl $s || exit 1; done")
LOGGED_IN = f'for i in $(seq {20 * SLOW}); do loginctl list-sessions --no-legend | grep -w {USER} && exit 0; sleep 1; done; exit 1'
RECOVERY = re.compile(r'\b(?:[A-Z2-9]{4}-){5}[A-Z2-9]{4}\b')


class Failed(Exception):
    pass


def keys_for(character, layout):
    if character in KEYS[layout]:
        return KEYS[layout][character]
    if not re.fullmatch('[A-Za-z0-9]', character):
        raise ValueError(f'no key for {character!r} in {layout}')
    if character.isupper():
        return ['shift', *keys_for(character.lower(), layout)]
    return [character]


def machine(work, esp_part):
    """QEMU's arguments; its own device tree with the partition that Stage 1 names on a Mac."""
    base = ['qemu-system-aarch64', *ACCEL, '-m', '4G', '-nic', 'none', '-display', 'none', '-no-reboot',
            '-device', 'qemu-xhci', '-device', 'usb-kbd', '-device', 'virtio-gpu-pci,xres=%s,yres=%s' % SCREEN, '-monitor', 'none']
    kind, tree = 'virt,gic-version=3,acpi=off', work / 'machine.dtb'
    subprocess.run([*base, '-machine', f'{kind},dumpdtb={tree}'], check=True, capture_output=True, timeout=30)
    for name in ('aurora,efi-system-partition', 'asahi,efi-system-partition'):
        subprocess.run(['fdtput', '-t', 's', tree, '/chosen', name, esp_part], check=True)
    return [*base, '-machine', kind, '-dtb', str(tree)]


class VM:
    asks = 'Type your password to unlock Wallace|Unlock Aurora root'   # what the disk prompt says

    def __init__(self, work, esp_part, disk, log, menu=False, drive='', words='', extra=()):
        self.log, self.output, self.seen = work / f'{log}.log', queue.Queue(), ''
        self.sockets = Path(tempfile.mkdtemp(prefix='wti.', dir='/tmp'))  # macOS allows 104 bytes for a socket's path
        command = machine(work, esp_part) + [
            '-drive', f'if=none,id=disk,format={"qcow2" if str(disk).endswith(".qcow2") else "raw"},file={disk}{drive}',
            '-device', 'nvme,serial=wallace-test,drive=disk,logical_block_size=4096,physical_block_size=4096',
            '-qmp', f'unix:{self.sockets}/qmp,server=on,wait=off', '-serial', 'stdio', *extra]
        if menu:
            command += ['-drive', f'if=pflash,format=raw,readonly=on,file={EDK2}']
        else:
            line = next(e['cmdline'] for e in entries(work / 'limine.conf') if e['title'] == 'Rescue' or e.get('protocol') == 'linux')
            line = line.removesuffix(' plymouth.enable=0 systemd.unit=multi-user.target')   # ours has no other entry with a command line
            command += ['-kernel', str(work / 'Image'), '-initrd', str(work / 'initrd'), '-append', line + words]
        self.process = subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        threading.Thread(target=self.read, daemon=True).start()

    def __enter__(self):
        return self

    def __exit__(self, kind, error, _):
        if error and self.process.poll() is None:
            self.picture()
            print(f'  serial log and screenshot: {self.log.with_suffix("")}.*', flush=True)
        self.kill()
        shutil.rmtree(self.sockets)

    def picture(self, name=''):
        file = self.log.with_suffix(f'.{name}.png' if name else '.png')
        self.qmp('screendump', filename=str(file), format='png')
        return file.read_bytes()

    def bands(self):
        """How many things there are on the screen from top to bottom, with nothing but background between them."""
        file, line = self.log.with_suffix('.ppm'), int(SCREEN[0]) * 3
        self.qmp('screendump', filename=str(file), format='ppm')
        pixels = file.read_bytes()[-line * int(SCREEN[1]):]
        file.unlink()
        return sum(drawn for drawn, _ in groupby(pixels[n:n + line] != pixels[:line] for n in range(0, len(pixels), line)))

    def read(self):
        with self.log.open('wb') as log:
            while data := self.process.stdout.read1(65536):
                log.write(data)
                log.flush()
                self.output.put(data.decode(errors='replace').replace('\r', ''))
        self.output.put(None)

    def kill(self):
        self.process.kill()
        self.process.wait()

    def wait(self, pattern, seconds, what):
        """Wait for a regular expression on the serial port; what came before it is used up."""
        seconds *= SLOW
        end = time.monotonic() + seconds
        while not (match := re.search(pattern, self.seen)):
            if '@@failed@@' in self.seen:
                raise Failed(f'the initramfs gave up while the test waited for {what}; see the screenshot')
            try:
                data = self.output.get(timeout=max(0.01, end - time.monotonic()))
            except queue.Empty:
                raise Failed(f'no {what} after {seconds} s') from None
            if data is None:
                raise Failed(f'QEMU stopped while waiting for {what}')
            self.seen += data
        self.seen = self.seen[match.end():]
        return match

    def qmp(self, command, **arguments):
        with socket.socket(socket.AF_UNIX) as link:
            link.settimeout(20)
            link.connect(f'{self.sockets}/qmp')
            stream = link.makefile('rw')
            stream.readline()
            for name, values in (('qmp_capabilities', {}), (command, arguments)):
                stream.write(json.dumps({'execute': name, 'arguments': values}) + '\n')
                stream.flush()
                while 'return' not in (answer := json.loads(stream.readline())):
                    if 'error' in answer:
                        raise Failed(f'QEMU refuses {name}: {answer["error"]["desc"]}')

    def press(self, *keys):
        self.qmp('send-key', keys=[{'type': 'qcode', 'data': key} for key in keys], **{'hold-time': 40})
        time.sleep(0.09 if SLOW == 1 else 0.3)

    def open_menu(self):
        """The menu is hidden, but in older images; a key opens it. This one does nothing in the open menu."""
        for _ in range(40):
            self.press('x')
            try:
                self.wait(r'B\x1b\[[0-9;]+Ho', 0.4 / SLOW, 'boot menu')   # Limine sets the cursor for every letter
                return time.sleep(0.5)
            except Failed:
                pass
        raise Failed('no key opened the boot menu')

    def type(self, text, layout):
        for character in text:
            self.press(*keys_for(character, layout))
        self.press('ret')

    def shell(self, command, seconds=60):
        """(exit status, output) of one line in the root shell."""
        assert '\n' not in command and len(command.encode()) < 4000
        self.seen = ''
        self.process.stdin.write(command.encode() + b'\n')
        self.process.stdin.flush()
        match = self.wait(r'(?s)^(.*?)@@done (\d+)@@\n', seconds, f'answer to: {command[:60]}')
        return int(match[2]), match[1].strip()

    def screen(self, console):
        return re.sub(r'[^ -~]', '.', self.shell(f'cat /dev/vcs{console}')[1]).rstrip()

    def prompt(self, text, console=1, seconds=60):
        """Wait until the console's last text is this prompt."""
        seconds *= SLOW
        end = time.monotonic() + seconds
        while not self.screen(console).endswith(text.rstrip()):
            if time.monotonic() > end:
                raise Failed(f'no "{text}" on console {console}; it ends with: {self.screen(console)[-160:]!r}')
            time.sleep(1)

    def unlock(self, answer, layout, wrong=0):
        """Open the disk, after this many wrong passwords: from the second question on, it has to say so."""
        for number, text in enumerate([*['feil42'] * wrong, answer]):
            says = 'Wrong password. ' if number else ''
            self.wait(f'@@ask {says}({self.asks}):@@', 180, f'disk prompt "{says}..."')
            time.sleep(2 if SLOW == 1 else 10)  # the splash draws it after systemd asks
            if wrong and self.bands() < 3:   # with our splash
                raise Failed('the splash does not show the logo, the field and the words of the question')
            # QEMU's keyboard keeps 16 events and drops the rest: type on only when the first key has its dot.
            before, end = self.picture('wrong' if number else 'prompt'), time.monotonic() + 30 * SLOW
            self.press(*keys_for(text[0], layout))
            while self.picture('typed') == before:
                if time.monotonic() > end:
                    raise Failed('the disk prompt does not take keys')
                time.sleep(0.2)
            if SLOW > 1:   # the guest draws a dot for seconds and loses the keys of that time. A full field (27 dots) looks the same: 10 s
                for character in text[1:]:
                    before, end = self.picture('typed'), time.monotonic() + 10
                    self.press(*keys_for(character, layout))
                    while self.picture('typed') == before and time.monotonic() < end:
                        time.sleep(0.2)
                self.press('ret')
            else:
                self.type(text[1:], layout)
        if self.wait('@@(root|ask)', 60, 'root file system after the disk password')[1] == 'ask':
            raise Failed('the disk prompt refused what the keys typed')

    def console_login(self, password, layout, console):
        self.prompt('login:', console)
        self.type(USER, layout)
        self.prompt('Password:', console)
        self.type(password, layout)

    def off(self):
        self.shell('systemctl --no-block poweroff')
        try:
            self.process.wait(180 * SLOW)
        except subprocess.TimeoutExpired:
            raise Failed('the system did not power off') from None


def entries(limine):
    """The entries of a limine.conf, in the order of the menu."""
    found = []
    for line in limine.read_text().splitlines():
        if line.startswith('/'):
            found.append({'title': line[1:].strip()})
        elif found and ':' in line:
            key, _, value = line.strip().partition(':')
            found[-1].setdefault(key, value.strip())
    return found


class Checks:
    def __init__(self, vm):
        self.vm, self.bad = vm, 0

    def __call__(self, what, command, seconds=60):
        status, output = self.vm.shell(command, seconds)
        print(f'  {"ok" if status == 0 else "FAIL"}: {what}' + ('' if status == 0 else f': {output[-600:]}'), flush=True)
        self.bad += status != 0


def screen(vm):
    return vm.shell('iconv -f UTF-32LE -t UTF-8 /dev/vcsu1')[1]


def see(vm, text, seconds=60):
    """Wait until console 1 shows this."""
    end = time.monotonic() + seconds * SLOW
    while text not in (now := screen(vm)):
        if time.monotonic() > end:
            raise Failed(f'no "{text}" on the screen; it shows: {" ".join(now.split())[-500:]!r}')
        time.sleep(0.3)
    time.sleep(0.3 if SLOW == 1 else 3)  # gum reads keys a moment after it has drawn
    return now


def enter(vm, question, text='', layout='no-mac', clear=0):
    see(vm, question)
    for _ in range(clear):
        vm.press('backspace')
    vm.type(text, layout)


def keyboard(vm, down=0, layout='no-mac', proof='æøå'):
    see(vm, 'Which keyboard do you have?')
    for _ in range(down):
        vm.press('down')
    vm.press('ret')
    see(vm, 'Try it')
    for character in proof:
        vm.press(*keys_for(character, layout))
    see(vm, proof)
    vm.press('ret')


def screens(vm, layout='no-mac', down=0, proof='æøå', name='Ada Lovelace'):
    """Screens 1 to 4."""
    keyboard(vm, down, layout, proof)
    enter(vm, 'System language')
    enter(vm, 'Time zone')
    enter(vm, 'Your name', name, layout)
    enter(vm, 'Username')  # filled in: ada, from the first name
    enter(vm, 'Name of this Mac')


def password(vm, text, layout):
    enter(vm, 'Password (8 characters', text, layout)
    enter(vm, 'Type it again', text, layout)


def recovery_key(vm):
    key = RECOVERY.search(see(vm, 'Press Enter once you have written it down.', 300))
    if not key:
        raise Failed('no recovery key on the screen')
    vm.press('ret')
    if vm.shell(f'for i in $(seq {120 * SLOW}); do [ -e {FIRST}/pending ] || exit 0; sleep 1; done; exit 1', 130)[0]:
        raise Failed('setup did not finish')
    return key[0]


def opens(text, options=''):
    return DISK + f"printf %s '{text}' | cryptsetup open --test-passphrase {options} --key-file=- $d"


def lit(picture):
    """How many lines of a screenshot are not black (a filtered line that only repeats counts as black, which is fine for text)."""
    data, at, packed = picture.read_bytes(), 8, b''
    while at < len(data):
        size = int.from_bytes(data[at:at + 4], 'big')
        if data[at + 4:at + 8] == b'IHDR':
            width = int.from_bytes(data[at + 8:at + 12], 'big')
        if data[at + 4:at + 8] == b'IDAT':
            packed += data[at + 8:at + 8 + size]
        at += size + 12
    rows, line = zlib.decompress(packed), width * 3 + 1
    return sum(any(rows[n + 1:n + line]) for n in range(0, len(rows), line))


def setup(vm, layout, ours):
    """The first boot after the disk is encrypted: the questions on console 1, ours or Aurora's. Returns the recovery key."""
    vm.wait('@@root@@', 1800, 'encrypted root file system')
    see(vm, 'Which keyboard do you have?' if ours else 'Linux username:', 300)
    ok, random_key = Checks(vm), vm.shell('base64 -w0 /boot/omarchy/luks-key')[1]
    random_opens = DISK + f'echo {random_key} | base64 -d | cryptsetup open --test-passphrase --key-file=- $d'
    ok('control: until now the random key opens the disk', random_opens)
    if ours:
        vm.picture('questions')
        if not lit(vm.log.with_suffix('.questions.png')):
            raise Failed('the questions are there, but the screen is black')
        screens(vm, layout, *((5, 'zy') if layout == GERMAN else ()), name=USER)
        password(vm, PASSWORDS[layout], layout)
    else:
        aurora_questions(vm, layout)
    key = recovery_key(vm)
    if layout == AURORA_GERMAN:
        status, output = vm.shell('/usr/lib/aurora/aurora-firstboot --sync-initrd-keymap', 300)
        if status:
            raise Failed(f'the initramfs did not get the German keymap: {output}')
    ok('the password is in slot 1', opens(PASSWORDS[layout], '--key-slot 1'))
    ok('the recovery key opens the disk too', opens(key))
    ok('the random key no longer does', random_opens + '; [ $? = 2 ]')
    if ok.bad:
        raise Failed(f'{ok.bad} check(s) failed')
    return key


def aurora_questions(vm, layout):
    if layout == AURORA_GERMAN:  # Aurora does not ask for the keyboard. Not only KEYMAP=: the splash reads the XKB lines
        status, output = vm.shell(f'localectl set-keymap {layout} && systemctl restart systemd-vconsole-setup.service && cat /etc/vconsole.conf && grep -q ^XKBLAYOUT=de /etc/vconsole.conf')
        if status:
            raise Failed(f'cannot set the German keymap: {output}')
    vm.type(USER, layout)
    vm.prompt('Computer name [aurora]:')
    vm.type(HOST, layout)
    vm.prompt('Linux password (also unlocks an encrypted root):')
    vm.type(PASSWORDS[layout], layout)
    vm.prompt('Retype password:')
    vm.type(PASSWORDS[layout], layout)


def finished(vm):
    """Wait for the whole system. The root shell is there long before: "sshd is off" is always true then, and the login screen takes
    the keys, because logind misses a change to console 3."""
    if vm.shell('for i in $(seq %d); do systemctl is-system-running 2>/dev/null | grep -qE "running|degraded" && exit 0; sleep 1; done; exit 1' % (300 * SLOW), 310)[0]:
        raise Failed('the system did not finish starting')


def installed(vm, layout, profile, image_bytes):
    """The checks of the installed system, from the root shell."""
    finished(vm)
    ok, password = Checks(vm), PASSWORDS[layout]
    if SLOW > 1:   # their own limits (20 s for sleep, udev for zram) are too short in slow emulation, so once more, without them.
        # Sleep by its command: a restart of the unit has the same limit.
        ok('sleep and zram, too slow at the start, work now; no other unit of ours failed',
           'wallace-sleep boot && systemctl reset-failed wallace-sleep && systemctl restart wallace-zram && ! systemctl --failed --plain --no-legend | grep "^wallace-"')
    disk = "d=$(cryptsetup status root | sed -n 's/^ *device: *//p'); "
    ok('the root is encrypted', disk + '[ -b "$d" ] && cryptsetup isLuks "$d"')
    ok('the disk password is the text the keys mean', disk + f"printf %s '{password}' | cryptsetup open --test-passphrase --key-file=- \"$d\"")
    ok('two key slots: password and recovery key', disk + 'cryptsetup luksDump --dump-json-metadata "$d" | python3 -c "import json,sys; k=json.load(sys.stdin)[\'keyslots\']; print(len(k)); sys.exit(len(k) != 2)"')
    ok('the temporary key is gone', '! ls /boot/omarchy/luks-key /var/lib/aurora/firstboot/luks-key 2>/dev/null')
    ok('the root file system has grown', f'n=$(df -B1 --output=size / | tail -1); echo $n; [ "$n" -gt {image_bytes} ]')
    wanted = ['root', 'home'] + (['snapshots', 'log', 'pkg'] if profile in ('public', 'cj') else [])
    ok('subvolumes', f'l=$(btrfs subvolume list / | sed "s/.* path //"); echo $l; for s in {" ".join(wanted)}; do echo "$l" | grep -qx $s || exit 1; done')
    ok(*('sudo needs no password', f'runuser -u {USER} -- sudo -kn true') if profile == 'cj' else ('sudo asks for the password', f'! runuser -u {USER} -- sudo -kn true'))
    ok('sudo takes the password', f"printf '%s\\n' '{password}' | runuser -u {USER} -- sudo -kS true")
    ok('sshd is ' + ('on' if profile == 'cj' else 'off'), ('' if profile == 'cj' else '! ') + 'systemctl is-active -q sshd.service sshd.socket')
    ok('automatic login is ' + ('on' if profile == 'cj' else 'off'),
       ('' if profile == 'cj' else '! ') + 'systemctl show -P ExecStart getty@tty1.service getty@tty2.service | grep -- --autologin')
    ok('check-basics.py', f'python3 -I /run/wallace-test/check-basics.py --profile {profile.removeprefix("arch-")} --root /', 300)
    if profile in ('public', 'cj'):
        ok('the owner is known', f'cat /etc/wallace/owner.conf; grep -qx OWNER={USER} /etc/wallace/owner.conf')
        ok('zram is the only swap', 'grep -q "^/dev/zram" /proc/swaps && ! grep -E "^/dev" /proc/swaps | grep -v "^/dev/zram"')
        ok('the boot menu has no editor and a rescue entry', MENU_CHECK)
        ok('no hibernation, by the command line and by systemctl', NO_HIBERNATION)
        if profile == 'public':
            ok('no speaker service runs', '! systemctl list-units --type=service --plain --no-legend --state=active,activating,failed | grep -i speaker && ! pgrep -a speaker')
        xkb = {'no-mac': 'no', GERMAN: 'de'}[layout]
        ok('console and desktop have the chosen keyboard', f'cat /etc/vconsole.conf; for l in KEYMAP={layout} XKBLAYOUT={xkb} XKBVARIANT=mac XKBOPTIONS=lv3:alt_switch; do tr -d "\\"" < /etc/vconsole.conf | grep -qx "$l" || exit 1; done')
    if profile in ('public', 'cj') and layout == 'no-mac':
        ok("pacman trusts Wallace's key", 'gpg --homedir /etc/pacman.d/gnupg --no-permission-warning --batch --with-colons --list-keys $(cut -d: -f1 /usr/share/pacman/keyrings/wallace-trusted) | grep "^pub:[fu]:"', 60)
        ok('Norwegian keyboard at every layer', '[ ! -e /run/wallace-test/t6040-image-preflight.sh ] || bash /run/wallace-test/t6040-image-preflight.sh --root /', 120)
    if profile != 'cj':
        vm.shell('chvt 3')
        vm.console_login(password, layout, 3)
        ok('console login with the same keys', LOGGED_IN, 30)
    print('  units that failed (a virtual machine has no Apple hardware): ' + (vm.shell('systemctl --failed --plain --no-legend | cut -d" " -f1')[1].replace('\n', ' ') or 'none'))
    if ok.bad:
        raise Failed(f'{ok.bad} check(s) failed')


# A Mac whose Stage 1 has the CTXR window starts kernels as UKIs only, and says so in its device tree, which QEMU's lacks.
AS_ON_A_MAC = ('d=/run/wallace-test/tree; mkdir -p $d/chosen; printf "apple,j614s\\0apple,t6040\\0" > $d/compatible; echo window > $d/chosen/aurora,ctxr-exec-window; '
               'export AURORA_LIMINE_COMPATIBLE=$d/compatible; ')
# A package that brings a file beside the kernel: pacman then runs the hooks of a kernel update.
TOUCH_KERNEL = ('t=$(mktemp -d); cd $t; m=usr/lib/modules/$(uname -r); mkdir -p $m; echo x > $m/dtb-wallace-test; mkdir -p usr/lib/initcpio; echo x > usr/lib/initcpio/wallace-test; '
                'printf "pkgname = wallace-test\\npkgver = 1-1\\narch = any\\nsize = 2\\n" > .PKGINFO; bsdtar -czf /tmp/wallace-test-1-1-any.pkg.tar.gz .PKGINFO usr; '
                'pacman -U --noconfirm --overwrite "*" /tmp/wallace-test-1-1-any.pkg.tar.gz')


def like_a_mac(vm):
    """Write the menu again as a kernel update on a Mac does, by both ways, and check it each time."""
    finished(vm)   # /boot and /boot/efi are mounted later than the root shell comes
    for what, command in (('mkinitcpio -P', 'mkinitcpio -P'), ('a pacman transaction with the kernel hooks', TOUCH_KERNEL)):
        status, output = vm.shell(AS_ON_A_MAC + 'echo "# old menu" >> /boot/efi/limine.conf; ' + command, 600)
        for check in (MENU_CHECK, "! grep -E 'protocol: linux|# old menu' /boot/efi/limine.conf"):
            bad, menu = vm.shell(check)
            if status or bad:
                raise Failed(f'after {what} ({status}) the menu is wrong: {menu or vm.shell("cat /boot/efi/limine.conf")[1]}\n{output[-1500:]}')
        print(f'  ok: {what}: kernels as UKIs, the rescue entry last, no editor', flush=True)
    status, output = vm.shell(f'/usr/lib/wallace/wallace-snapshot take && {MENU_CHECK} && grep -q subvol=snapshots/1 /boot/efi/limine.conf', 600)
    if status:
        raise Failed(f'no copy of the system before an update: {output}')
    print('  ok: "wallace update" can keep a copy of the encrypted system, and it is in the menu', flush=True)


def rescue(vm, layout, profile, recovery):
    """The rescue entry has started: a forgotten password first, with the recovery key; then a text console with a login, and there
    the password can be changed."""
    forgotten = NEW[layout] + '2'
    vm.prompt('>', 1, 300)
    vm.picture('question')
    vm.type('new', layout)
    for text, answer in (('New password:', forgotten), ('The same again:', forgotten), ('or the recovery key:', recovery.replace('-', '').lower())):
        vm.prompt(text)
        vm.type(answer, layout)
    see(vm, 'Done. The new password also opens the disk', 180)
    vm.prompt('>')
    vm.picture('forgotten')
    vm.press('ret')
    print('  ok: a new password with the recovery key alone, in small letters and without dashes', flush=True)
    if vm.shell('for i in $(seq %d); do systemctl is-active -q multi-user.target && exit 0; sleep 1; done; exit 1' % (300 * SLOW), 310)[0]:
        raise Failed('the rescue system did not finish starting')
    ok = Checks(vm)
    ok('no root shell without a password', 'passwd -S root | grep -q "^root L" && ! systemctl is-active debug-shell.service rescue.service emergency.service' +
       ('' if profile == 'cj' else ' && ! systemctl show -P ExecStart "getty@*" "serial-getty@*" | grep -- --autologin'))
    ok('no desktop, no login screen, no splash', '! systemctl is-active graphical.target greetd.service display-manager.service plymouth-start.service && ! pgrep -x plymouthd')
    if profile != 'cj':   # its private files log in by themselves
        vm.console_login(forgotten, layout, 1)
        ok('login on the text console with that password', LOGGED_IN, 30)
        ok('sudo asks for the password', f'! runuser -u {USER} -- sudo -kn true')
        vm.type('clear', layout)
        vm.type('wallace-passwd', layout)
        for text, answer in (('Present password:', forgotten), ('New password:', NEW[layout]), ('The same again:', NEW[layout])):
            vm.prompt(text)
            vm.type(answer, layout)
        see(vm, 'Done. The new password also opens the disk', 180)
        vm.picture('passwd')
    if ok.bad:
        raise Failed(f'{ok.bad} check(s) failed')


def step(work, *arguments):
    subprocess.run([Path(__file__).with_name('test-image.sh'), '--step', work, *arguments], check=True)


def run(work, esp_part, name, disk):
    image = json.loads((work / 'image.json').read_text())
    # The installer's one name for both; IMAGE_PROFILE=cj for that image, whose sshd and automatic login fail the checks for public.
    profile = os.environ.get('IMAGE_PROFILE') or image['installation_profile'].replace('wallace-niri', 'public')
    image_bytes = image['images']['root.img']['bytes']
    ours = profile in ('public', 'cj')  # they ask Wallace's questions; a stock image asks Aurora's
    layout = (GERMAN if ours else AURORA_GERMAN) if name == 'de' else (work / 'keymap').read_text().strip() or 'us'
    if layout not in KEYS:
        raise Failed(f'the image has the keymap {layout}, and this test does not know its keys')

    def boot(number, **options):
        if number > 1:
            step(work, 'refresh', Path(disk).name)
        return VM(work, esp_part, disk, f'{name}-boot{number}', **options)
    if name == 'cut':
        # A slow disk: at full speed a small root is encrypted before the cut.
        with boot(1, drive=',throttling.bps-total=200000000') as vm:
            vm.wait('@@reencrypt@@', 300, 'encryption')
            time.sleep(5)
            vm.picture('encrypting')
            vm.kill()
            if '@@idle@@' in vm.log.read_text(errors='replace').split('@@reencrypt@@')[1]:
                raise Failed('the encryption had ended before QEMU was killed, so nothing was tested')
        with boot(2) as vm:
            setup(vm, layout, ours)
            status, output = vm.shell("journalctl -b -o cat | grep -F 'resume finished in'")
            if status:
                raise Failed('the second boot did not resume the encryption')
            print(f'  ok: {output}')
            vm.off()
        with boot(3) as vm:
            vm.unlock(PASSWORDS[layout], layout)
            vm.off()
        return
    if name in ('menu', 'rescue'):
        if name == 'menu' and ours:
            with boot(2) as vm:
                vm.unlock(PASSWORDS[layout], layout)
                like_a_mac(vm)
                vm.off()
        step(work, 'menu', Path(disk).name)
        menu = entries(work / 'limine-menu.conf')
        default = int(re.search(r'(?m)^default_entry: *(\d+)', (work / 'limine-menu.conf').read_text())[1]) - 1
        numbers = [default] + [n for n in range(len(menu)) if n != default]
        if name == 'rescue':
            numbers = [n for n in numbers if menu[n]['title'] == 'Rescue']
            if len(numbers) != 1:
                raise Failed('not exactly one rescue entry in the menu')
        for number in numbers:
            if number != default:
                step(work, 'menu', Path(disk).name, '3600')
            entry = menu[number]
            with VM(work, esp_part, disk, f'{name}-{number}', menu=True) as vm:
                vm.wait(r'BdsDxe: starting Boot', 60, 'EDK2 starting the ESP')
                if number != default:
                    time.sleep(8 if SLOW == 1 else 60)
                    vm.press('x')   # the menu is hidden: any key opens it
                    time.sleep(1 if SLOW == 1 else 5)
                    for _ in range(abs(number - default)):
                        vm.press('down' if number > default else 'up')
                    time.sleep(1)
                    shown = vm.picture('menu')
                    if ours:
                        for key in ('e', 'b'):   # Limine's keys for the editor and a blank entry
                            vm.press(key)
                            time.sleep(1 if SLOW == 1 else 5)
                            if vm.picture(key) != shown:
                                raise Failed(f'the key {key} did something in the boot menu')
                        print('  ok: the keys e and b do nothing in the menu')
                    vm.press('ret')
                vm.unlock(PASSWORDS[layout], layout)
                command = vm.shell('cat /proc/cmdline')[1]
                stub = vm.shell('ls /sys/firmware/efi/efivars/StubInfo-*')[0] == 0  # only a UKI's stub sets it
                if stub != (entry['protocol'] == 'efi') or (SECOND in command) != (SECOND in entry.get('cmdline', '')):
                    raise Failed(f'"{entry["title"]}" was wanted, and this started: UKI {stub}, {command}')
                if ours and 'nohibernate' not in command.split():
                    raise Failed(f'"{entry["title"]}" could hibernate: {command}')
                root = vm.shell('findmnt -nvo FSROOT /')[1]
                wanted = re.search(r'subvol=(\S+)', entry.get('cmdline', ''))
                if root != '/' + (wanted[1] if wanted else 'root'):
                    raise Failed(f'"{entry["title"]}" started from the subvolume {root}')
                print(f'  ok: {entry["title"]}, ' + ('by itself' if number == default else 'chosen with the keyboard'), flush=True)
                if name == 'rescue':
                    rescue(vm, layout, profile, (work / 'recovery').read_text())
                    if profile != 'cj':
                        continue   # the plug is pulled right after "Done.", and the next start must know the new password
                vm.off()
        if name == 'rescue' and profile != 'cj':
            step(work, 'menu', Path(disk).name, '3')
            with VM(work, esp_part, disk, 'rescue-after', menu=True) as vm:
                vm.unlock(NEW[layout], layout)
                ok = Checks(vm)
                ok('the old password no longer opens the disk', DISK + f"printf %s '{PASSWORDS[layout]}' | cryptsetup open --test-passphrase --key-file=- $d; [ $? = 2 ]")
                ok('the recovery key still does', opens((work / 'recovery').read_text()))
                ok('two key slots', DISK + 'cryptsetup luksDump --dump-json-metadata $d | python3 -c "import json,sys; sys.exit(len(json.load(sys.stdin)[\'keyslots\']) != 2)"')
                if ok.bad:
                    raise Failed(f'{ok.bad} check(s) failed')
                finished(vm)
                vm.shell('chvt 3')
                vm.console_login(NEW[layout], layout, 3)
                if vm.shell(LOGGED_IN, 30)[0]:
                    raise Failed('no login with the new password')
                print('  ok: after wallace-passwd the new password opens the disk and logs in')
                vm.off()
        return
    with boot(1) as vm:
        recovery = setup(vm, layout, ours)
        vm.off()
    with boot(2) as vm:
        vm.unlock(PASSWORDS[layout], layout, 4 if ours and name == 'first' else 0)   # Aurora itself stops after three
        installed(vm, layout, profile, image_bytes)
        vm.shell('systemctl start sshdgenkeys.service; true')
        identity = vm.shell('cat /etc/machine-id /etc/ssh/ssh_host_ed25519_key.pub | cut -d" " -f1,2')[1].splitlines()
        vm.off()
    if name == 'first':
        (work / 'recovery').write_text(recovery)
        with boot(3) as vm:
            vm.unlock(recovery, layout)
            print('  ok: the recovery key opens the disk')
            vm.off()
    if name == 'de' and ours:
        with boot(3, words=' plymouth.enable=0 systemd.unit=multi-user.target') as vm:
            vm.unlock(PASSWORDS[layout], layout)
            print('  ok: the same keys at the disk prompt without the splash')
            vm.off()
    (work / f'{name}-identity.json').write_text(json.dumps(identity))
    others = [json.loads(p.read_text()) for p in work.glob('*-identity.json') if p.name != f'{name}-identity.json']
    if len(identity) != 2 or any(set(identity) & set(other) for other in others):
        raise Failed('two installations have the same machine-id or SSH host key, or one is missing')
    print(f'  ok: machine-id and SSH host key are its own ({len(others)} other installation(s) compared)')


def self_check(work, esp_part):
    tree = machine(work, esp_part)[-1]
    for name in ('aurora,efi-system-partition', 'asahi,efi-system-partition'):
        assert subprocess.run(['fdtget', '-t', 's', tree, '/chosen', name], check=True, capture_output=True, text=True).stdout == esp_part + '\n'
        raw = subprocess.run(['fdtget', '-t', 'bx', tree, '/chosen', name], check=True, capture_output=True, text=True).stdout.split()
        assert bytes(int(byte, 16) for byte in raw) == esp_part.encode() + b'\0'
    assert [e['cmdline'] for e in entries(work / 'limine-menu.conf')] == ['root=UUID=x quiet', f'{SECOND} root=UUID=x quiet']
    for layout, password in [*PASSWORDS.items(), *NEW.items()]:
        for text in (password, USER, HOST, 'AB23-WXYZ'):
            assert all(keys_for(character, layout) for character in text)
    assert keys_for('Z', GERMAN) == ['shift', 'y'] and RECOVERY.search('  ABCD-2345-EFGH-WXYZ-KLMN-6789  ')
    assert EDK2


if __name__ == '__main__':
    if sys.argv[1] == '--self-check':
        self_check(Path(sys.argv[2]), sys.argv[3])
        sys.exit()
    directory, part, chosen, image_disk = Path(sys.argv[1]), sys.argv[2], sys.argv[3], sys.argv[4]
    print(f'{chosen}:', flush=True)
    try:
        run(directory, part, chosen, image_disk)
    except Failed as failure:
        sys.exit(f'  FAIL: {failure}')
    print(f'{chosen}: passed', flush=True)
