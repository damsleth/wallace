"""Self-check of leak-check.py (run it with leak-check.py --self-check).

Builds a small clean installation, plants one made-up item at a time, and requires the right class in the right place. The clean
one must pass. Everything here is invented. The part with real ext4, btrfs and FAT images needs root on Linux.
"""
import base64
import contextlib
import gzip
import hashlib
import io
from pathlib import Path
import shutil
import struct
import subprocess
import tempfile
import zipfile

from compression import zstd

DENY = {'name': 'Ola Prøvesen', 'email': 'ola.testperson@example.com', 'serial': 'QX7TESTSN1', 'mac': '02:9b:3e:c7:51:4e',
        'ssid': 'Testnett42', 'host': 'prøvemaskin.lan', 'lan': '192.0.2.77', 'uuid': '0f1e2d3c-4b5a-4978-8a9b-acbdcedfe0f1',
        'path': '/' + 'Users/olatest', 'login': 'AAAAC3NzaC1lZDI1NTE5AAAAIMadeUpForThisTestOnlyNobodysKey00000000000000'}
EVERY_MAC = '/' + 'Users/'  # the rule for any Mac's home directories; in two parts, because this repository is searched for it too
HASH = '$6$abcdefgh$' + 'x' * 86
PUBLIC_KEY = b'-----BEGIN PRIVATE KEY-----\n' + base64.b64encode(hashlib.shake_256(b'made up').digest(300)) + b'\n-----END PRIVATE KEY-----\n'
KEY = b'-----BEGIN OPENSSH PRIVATE KEY-----\n' + b'b3BlbnNzaC1rZXktdjEAAAAABG5vbmUAAAAEbm9uZQ' * 2 + b'\n-----END OPENSSH PRIVATE KEY-----\n'
BLOB = b'made-up firmware ' * 99


def cpio(files):
    out = b''
    for number, (name, data) in enumerate([*files.items(), ('TRAILER!!!', b'')], 1):
        fields = (number, 0o100644, 0, 0, 1, 0, len(data), 0, 0, 0, 0, len(name.encode()) + 1, 0)
        out += b'070701' + b''.join(b'%08X' % field for field in fields) + name.encode() + b'\0'
        out += bytes(-len(out) % 4) + data
        out += bytes(-len(out) % 4)
    return out


def initramfs(extra=None, pack=zstd.compress):
    """An uncompressed archive, then a compressed one, as mkinitcpio writes it."""
    return cpio({'kernel/early': b'x'}) + pack(cpio({'init': b'#!/bin/sh\n', 'usr/bin/hello': b'hello\n', **(extra or {})}))


def uki(cmdline=b'root=UUID=1234 quiet', initrd=None):
    parts = {b'.cmdline': cmdline, b'.linux': b'made-up kernel', b'.initrd': initrd or initramfs()}
    head = b'MZ' + bytes(58) + struct.pack('<I', 64) + b'PE\0\0' + struct.pack('<HHIIIHH', 0xaa64, len(parts), 0, 0, 0, 0, 0)
    start, table, body = 1024, b'', b''
    for name, data in parts.items():
        padded = data + bytes(-len(data) % 512)
        table += struct.pack('<8sIIIIIIHHI', name, len(data), 0, len(padded), start + len(body), 0, 0, 0, 0, 0)
        body += padded
    return (head + table).ljust(start, b'\0') + body


def clean():
    """The files of a clean installation. It holds things that look like a leak and are not one."""
    owned = {
        'usr/bin/hello': b'hello\n', 'usr/share/demo/data': b'public data\n',
        'usr/share/man/man5/net.5.gz': gzip.compress(b'psk=an example in a manual\n'),
        'usr/lib/libdemo.so': b'\x7fELF -----BEGIN PRIVATE KEY----- \0',  # the marker without a key, as in OpenSSL
        'usr/share/aura/stage1/aura-boot.macho': b'\xcf\xfa\xed\xfe\x0c\0\0\x01',
        'etc/demo.conf': b'#psk=commented out\naddress = 192.0.2.771\n',
        'etc/sudoers': b'%wheel ALL=(ALL:ALL) ALL\n# %wheel ALL=(ALL:ALL) NOPASSWD: ALL\n',
        'usr/share/polkit-1/rules.d/demo.rules': b'// return polkit.Result.YES;\nreturn polkit.Result.AUTH_ADMIN;\n',
        'usr/lib/systemd/system/getty@.service': b'[Service]\nExecStart=-/usr/bin/agetty --noclear %I\n',
        'usr/lib/systemd/system/sshd.service': b'[Service]\nExecStart=/usr/bin/sshd -D\n',
        # Found in stock Arch packages:
        'usr/lib/libtest.so': b'\x7fELF' + PUBLIC_KEY, 'usr/lib/tmpfiles.d/provision.conf': b'd /root :0700\n',
        'usr/share/doc/sudo/examples/sudoers': b'%wheel ALL=(ALL:ALL) NOPASSWD: ALL\n',
        'usr/share/polkit-1/rules.d/demo.rules.example': b'return polkit.Result.YES;\n',
        'usr/share/demo/links': b'https://wireless.example/en/us' b'ers/x and ' + EVERY_MAC.encode() + b'akim/src and C:' + EVERY_MAC.encode() + b'x and ' + EVERY_MAC.encode() + b'$usr\n'
                                 + EVERY_MAC.encode() + b'${(q)usr} UserShell\n',
        # 512 bytes before the end, where a disk image has its mark: the end of a Czech "protokoly"
        'usr/share/locale/cs/LC_MESSAGES/demo.mo': b'\xde\x12\x04\x95 proto' + b'koly.\0'.ljust(512, b'x'),
        'usr/share/factory/etc/gshadow': b'root:::root\n',
        'etc/avahi/avahi-daemon.conf': b'#publish-dns-servers=' + DENY['lan'].encode() + b', 192.0.2.78\n',
    }
    return owned | {
        'etc/machine-id': b'uninitialized\n', 'etc/hostname': b'wallace\n',
        'etc/passwd': b'root:x:0:0::/root:/usr/bin/bash\nnobody:x:65534:65534::/:/usr/bin/nologin\n',
        'etc/shadow': b'root:!*:20000::::::\nnobody:!*:20000::::::\n', 'etc/gshadow': b'root:::root\nwheel:!*::\n',
        'etc/os-release': '../usr/lib/os-release', 'etc/default/grub': b'GRUB_TIMEOUT=3\n',
        'var/lib/pacman/local/demo-1-1/files': '\n'.join(['%FILES%', 'usr/', *owned]).encode() + b'\n\n%BACKUP%\netc/demo.conf\t0\n',
        'var/lib/aurora/firstboot/pending': b'',
        'boot/initramfs-linux-wallace.img': initramfs(), 'boot/vmlinuz-linux-wallace': b'made-up kernel',
        'boot/efi/Aurora/limine/linux-wallace/linux.efi': uki(), 'boot/efi/limine.conf': b'timeout: 3\n',
        'boot/efi/aurora/stage1.macho': b'\xcf\xfa\xed\xfe\x0c\0\0\x01',
    }


def cases():
    """(what is planted, {path: bytes, or a link target as text}, class, part of the place, part of the finding)."""
    packed = uuid_bytes = bytes.fromhex(DENY['uuid'].replace('-', ''))
    gpt = packed[3::-1] + packed[5:3:-1] + packed[7:5:-1] + packed[8:]
    archive = io.BytesIO()
    with zipfile.ZipFile(archive, 'w', zipfile.ZIP_DEFLATED) as stream:
        stream.writestr('inner.txt', DENY['email'] * 3)
    data, demo = 'usr/share/demo/data', 'usr/share/demo/data'
    wants = 'etc/systemd/system/multi-user.target.wants/'
    image, efi = 'boot/initramfs-linux-wallace.img', 'boot/efi/Aurora/limine/linux-wallace/linux.efi'
    yield 'damaged initramfs', {image: initramfs()[:-9]}, 0, image, 'ends early'
    yield 'garbage after an initramfs', {image: initramfs() + b'junk'}, 0, image, 'unknown data'
    yield 'a container the check cannot open', {data: b'hsqs' + bytes(99)}, 0, data, 'squashfs'
    yield 'damaged gzip', {data: gzip.compress(b'abc' * 99)[:-6]}, 0, data, 'ends early'
    yield 'a program no package owns', {'usr/bin/stray': b'x'}, 1, 'usr/bin/stray', 'no package'
    yield 'a file in /opt', {'opt/wallace/x': b'x'}, 1, 'opt/wallace/x', 'no package'
    yield 'a hand-made unit', {'etc/systemd/system/mine.service': b'[Service]\n'}, 1, 'mine.service', 'no package'
    yield 'a stray file in the initramfs', {image: initramfs({'opt/net.conf': b'x'})}, 1, image + '!opt/net.conf', 'initramfs'
    yield 'authorized_keys', {'root/.ssh/authorized_keys': b'ssh-ed25519 AAAA'}, 2, 'authorized_keys', 'login keys'
    yield 'an SSH host key', {'etc/ssh/ssh_host_ed25519_key': b'x'}, 2, 'ssh_host', 'host key'
    yield 'a private key in a config file', {'etc/demo.conf': b'key:\n' + KEY}, 2, 'etc/demo.conf', 'private key'
    yield 'a private key in the initramfs', {image: initramfs({'usr/bin/hello': KEY})}, 2, image + '!usr/bin/hello', 'private key'
    yield 'a private key after a public test key', {data: PUBLIC_KEY + KEY}, 2, data, 'private key'
    yield 'a key of gpg-agent', {data: b'Created: 20200101T000000\nKey: ' b'(private-key (rsa (n #00AB#)))\n'}, 2, data, 'GnuPG private key'
    yield 'an access token', {data: b'token ghp_' + b'a1B2' * 9 + b'\n'}, 2, data, 'token'
    yield "pacman's master key", {'etc/pacman.d/gnupg/pubring.gpg': b'x'}, 2, 'gnupg', 'GnuPG'
    yield 'a NetworkManager connection', {'etc/NetworkManager/system-connections/a.nmconnection': b'x'}, 2, 'system-connections', 'networks'
    yield "NetworkManager's secret_key", {'var/lib/NetworkManager/secret_key': b'x'}, 2, 'secret_key', 'networks'
    yield 'a Wi-Fi password', {'etc/demo.conf': b'network={\n\tpsk="made up"\n}\n'}, 2, 'etc/demo.conf', 'Wi-Fi password'
    yield 'a disk key on /boot', {'boot/omarchy/luks-key': b'x' * 64}, 2, 'luks-key', 'encryption'
    yield 'vendorfw on the ESP', {'boot/efi/vendorfw/firmware.cpio': b'x'}, 2, 'vendorfw', "owner's Mac"
    yield 'the .wallace directory', {'boot/efi/.wallace/note': b'x'}, 2, '.wallace', '.wallace'
    yield 'a shell history', {'root/.bash_history': b'ls\n'}, 2, '.bash_history', 'history'
    yield 'a journal', {'var/log/journal/0/system.journal': b'x'}, 2, 'system.journal', 'journal'
    yield 'a file in /home', {'home/somebody/x': b'x'}, 2, 'home/somebody', '/home'
    yield 'a password hash', {'etc/shadow': f'root:{HASH}:1::::::\n'.encode()}, 2, 'etc/shadow', 'password hash'
    yield 'the hash of a locked password', {'etc/shadow': f'root:!{HASH}:1::::::\n'.encode()}, 2, 'etc/shadow', 'password hash'
    yield 'an account without a password', {'etc/shadow': b'root::1::::::\n'}, 2, 'etc/shadow', 'empty password'
    yield 'a hash in the backup file', {'etc/shadow-': f'alarm:{HASH}:1::::::\n'.encode()}, 2, 'etc/shadow-', 'password hash'
    yield 'a user account', {'etc/passwd': b'somebody:x:1000:1000::/home/somebody:/bin/bash\n'}, 2, 'etc/passwd', 'user account'
    yield 'provision.conf', {'etc/speakerguardd/provision.conf': b'x'}, 2, 'provision.conf', 'calibration'
    yield 'sshd enabled', {wants + 'sshd.service': '/usr/lib/systemd/system/sshd.service'}, 2, 'sshd.service', 'enabled remote'
    yield 'automatic login on a console', {'etc/systemd/system/getty@.service.d/a.conf': b'[Service]\nExecStart=-/usr/bin/agetty --autologin x %I\n'}, 2, 'a.conf', 'automatic login'
    yield 'automatic login in greetd', {'etc/greetd/config.toml': b'[initial_session]\ncommand = "niri"\n'}, 2, 'config.toml', 'automatic login'
    yield 'NOPASSWD', {'etc/sudoers': b'%wheel ALL=(ALL:ALL) NOPASSWD: ALL\n'}, 2, 'etc/sudoers', 'passwordless'
    yield 'a polkit rule that says YES', {'etc/polkit-1/rules.d/49.rules': b'polkit.addRule(function() { return polkit.Result.YES; });\n'}, 2, '49.rules', 'YES'
    yield 'a machine-id', {'etc/machine-id': b'0123456789abcdef0123456789abcdef\n'}, 2, 'etc/machine-id', 'machine-id'
    yield 'no machine-id', {'etc/machine-id': None}, 2, 'etc/machine-id', 'missing'
    yield 'a disk image', {data: b'made-up' + b'koly\0\0\0\4\0\0\2\0'.ljust(512, b'\0')}, 3, data, 'disk image'
    yield 'an Apple file by its hash', {data: BLOB}, 3, data, 'SHA-256'
    yield 'an Apple file by its hash, compressed', {data: zstd.compress(BLOB)}, 3, data, 'SHA-256'
    yield 'an Apple file by its hash, in the initramfs', {image: initramfs({'usr/bin/hello': BLOB})}, 3, image, 'SHA-256'
    yield 'Wi-Fi firmware by name', {'usr/lib/firmware/brcm/brcmfmac0000-pcie.apple,x.bin': b'x'}, 3, 'brcm', 'name'
    yield 'a camera file by name', {'usr/lib/firmware/apple/isp_0000_01XX.dat': b'x'}, 3, 'isp_', 'name'
    yield 'trackpad firmware by name', {image: initramfs({'usr/lib/firmware/apple/tpmtfw-x.bin': b'x'})}, 3, 'tpmtfw', 'name'
    yield 'a disk image by name', {'usr/share/demo/Install.DMG': b'x'}, 3, 'Install.DMG', 'name'
    yield 'a Mach-O program', {data: b'\xcf\xfa\xed\xfe\x0c\0\0\x01' + bytes(99)}, 3, data, 'Mach-O'
    yield 'an IM4P firmware image', {data: b'\x30\x83\x01\x02\x03\x16\x04IM4P' + bytes(99)}, 3, data, 'firmware'
    for number, (kind, value) in enumerate(DENY.items(), 1):
        yield f'denied {kind}', {demo: b'text ' + value.upper().encode() + b' text' if kind != 'name' else b'by ' + value.encode()}, 4, demo, f'rule {number} ({kind})'
    yield "a path on somebody's Mac", {demo: b'built in ' + EVERY_MAC.encode() + b'somebody/x'}, 4, demo, f'rule {len(DENY) + 1} (path)'
    yield 'denied MAC as bytes', {demo: b'\1' + bytes.fromhex(DENY['mac'].replace(':', '')) + b'\1'}, 4, demo, '(mac)'
    yield 'denied UUID as bytes', {demo: b'\1' + uuid_bytes}, 4, demo, '(uuid)'
    yield 'denied UUID in GPT order', {demo: b'\1' + gpt}, 4, demo, '(uuid)'
    yield 'denied serial in UTF-16', {demo: DENY['serial'].encode('utf-16-le')}, 4, demo, '(serial)'
    yield 'denied SSID in a file name', {f'usr/share/demo/{DENY["ssid"]}.txt': b'x'}, 4, 'usr/share/demo/<deny', '(ssid) in the name'
    yield 'denied path in a link', {'usr/share/demo/link': DENY['path'] + '/x'}, 4, 'demo/link', '(path)'
    yield 'denied email in a zip', {demo: archive.getvalue()}, 4, demo, '(email)'
    yield 'denied email in a zstd initramfs', {image: initramfs({'usr/bin/hello': DENY['email'].encode()})}, 4, image + '!usr/bin/hello', '(email)'
    yield 'denied email in a gzip initramfs', {image: initramfs({'usr/bin/hello': DENY['email'].encode()}, gzip.compress)}, 4, image + '!usr/bin/hello', '(email)'
    yield "denied UUID in a UKI's command line", {efi: uki(b'root=UUID=' + DENY['uuid'].encode())}, 4, efi + '!.cmdline', '(uuid)'
    yield "denied SSID in a UKI's initramfs", {efi: uki(initrd=initramfs({'usr/bin/hello': b'ssid=' + DENY['ssid'].encode()}))}, 4, efi + '!.initrd!usr/bin/hello', '(ssid)'
    yield "denied host name in a kernel's packed configuration", {'boot/vmlinuz-linux-wallace': b'MZ' + bytes(200) + gzip.compress(b'CONFIG_BUILD_HOST="' + DENY['host'].encode() + b'"')}, 4, 'vmlinuz', '(host)'


def write(root, files):
    for path, data in files.items():
        file = root / path
        file.unlink(missing_ok=True)
        if data is None:
            continue
        file.parent.mkdir(parents=True, exist_ok=True)
        file.symlink_to(data) if isinstance(data, str) else file.write_bytes(data)


class Judge:
    def __init__(self, lc, scratch):
        self.lc, self.failures, self.counts = lc, 0, {}
        deny = scratch / 'deny.txt'
        deny.write_text(''.join(f'{kind} {value}\n' for kind, value in [*DENY.items(), ('path', EVERY_MAC)]))
        self.needles = lc.load_deny(deny)
        hashes = scratch / 'apple.sha256'
        hashes.write_text(f'{hashlib.sha256(BLOB).hexdigest()}  made-up.bin\n')
        lc.APPLE_HASHES = hashes

    def result(self, ok, what, group):
        good, total = self.counts.get(group, (0, 0))
        self.counts[group] = good + ok, total + 1
        self.failures += not ok
        if not ok:
            print(f'self-check FAILED: {group}: {what}')

    def expect(self, targets, what, cls=None, place='', finding=''):
        """Class cls must be found at place, or nothing at all without cls; and no denied value may be printed."""
        output = io.StringIO()
        with contextlib.redirect_stdout(output):
            status = self.lc.report(self.lc.check(targets, self.needles), self.needles)
        lines = output.getvalue().splitlines()
        group = 'clean' if cls is None else f'class {cls} ({self.lc.CLASSES[cls]})'
        if cls is None:
            ok = status == 0
        else:
            ok = status == 1 and any(line.startswith(f'FAIL class {cls} ') and place in line and finding in line for line in lines)
        self.result(ok, what + ('' if ok else ':\n  ' + '\n  '.join(lines[:8])), group)
        leaked = [kind for kind, value in DENY.items() if value.lower() in output.getvalue().lower()]
        self.result(not leaked, f'{what}: a denied {leaked} was printed', 'output shows no denied value')


def tree_part(judge, scratch):
    root = scratch / 'tree'
    write(root, clean())
    judge.expect([root], 'a clean tree')
    for what, files, cls, place, finding in cases():
        write(root, files)
        judge.expect([root], what, cls, place, finding)
        shutil.rmtree(root)
        write(root, clean())


def deny_part(judge, scratch):
    lines = [f'{kind} {value}' for kind, value in DENY.items()]
    for what, text in {'no deny file': None, 'an empty deny file': '# nothing\n', 'a deny file without MAC addresses': '\n'.join(line for line in lines if line[:3] != 'mac'),
                       'a rule of an unknown kind': '\n'.join([*lines, 'secret hunter2222']), 'a rule that matches everything': '\n'.join([*lines, 'name a'])}.items():
        file = scratch / 'other.txt'
        file.unlink(missing_ok=True)
        if text is not None:
            file.write_text(text)
        try:
            judge.lc.load_deny(file)
            judge.result(False, what, 'refuses to run')
        except judge.lc.CannotRun as error:
            judge.result('hunter' not in str(error), what, 'refuses to run')


def run_command(*command):
    return subprocess.run(command, check=True, text=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout.strip()


@contextlib.contextmanager
def writable(image, scratch, options='rw'):
    point = scratch / 'mnt'
    point.mkdir(exist_ok=True)
    loop = run_command('losetup', '--find', '--show', str(image))
    try:
        run_command('mount', '-o', options, loop, str(point))
        try:
            yield point
            run_command('sync', '-f', str(point))
        finally:
            run_command('umount', str(point))
    finally:
        run_command('losetup', '--detach', loop)


def image_part(judge, scratch):
    """The same with ext4, btrfs and FAT images, as finalize-image writes them, and with deleted files."""
    template, out = scratch / 'template', scratch / 'output'
    template.mkdir()
    files = clean()
    root = {path: data for path, data in files.items() if not path.startswith('boot/')}
    for name, size in (('root.img', 256), ('boot.img', 64)):
        with (template / name).open('wb') as stream:
            stream.truncate(size << 20)
    run_command('mkfs.btrfs', '-q', '-s', '4096', '-n', '16384', str(template / 'root.img'))
    run_command('mkfs.ext4', '-q', str(template / 'boot.img'))
    with writable(template / 'root.img', scratch, 'compress=zstd:1,nodiscard') as point:
        for name in ('root', 'home', 'log'):
            run_command('btrfs', 'subvolume', 'create', str(point / name))
        write(point / 'root', root)
    with writable(template / 'boot.img', scratch) as point:
        write(point, {path[5:]: data for path, data in files.items() if path.startswith('boot/') and not path.startswith('boot/efi/')})
    write(template / 'esp', {path[9:]: data for path, data in files.items() if path.startswith('boot/efi/')})
    write(template, {'image.json': b'{}\n', 'packages.txt': b'demo 1-1\n'})

    @contextlib.contextmanager
    def output():
        shutil.copytree(template, out)
        yield out
        shutil.rmtree(out)
    btrfs, big = 'compress=zstd:1,nodiscard', ('filler line\n' * 9000).encode()
    with output():
        judge.expect([out], 'clean images')
        write(out, {'notes.txt': b'x'})
        judge.expect([out], 'an unknown file beside the images', 1, 'notes.txt', 'no package')
    planted = [
        ('root.img', {'root/usr/share/demo/data': big + DENY['name'].encode()}, 4, 'root.img:/usr/share/demo/data', '(name)'),
        ('root.img', {'home/somebody/x': b'x'}, 2, 'root.img:/home/somebody', '/home'),
        ('root.img', {'log/journal/0/system.journal': b'x'}, 2, 'root.img:/var/log/journal', 'journal'),
        ('root.img', {'other/x': b'x'}, 1, 'root.img:/other', 'subvolume'),
        ('boot.img', {'initramfs-linux-wallace.img': initramfs({'usr/bin/hello': DENY['email'].encode()})}, 4, 'boot.img:/boot/initramfs-linux-wallace.img!usr/bin/hello', '(email)'),
        ('esp', {'Aurora/limine/linux-wallace/linux.efi': uki(initrd=initramfs({'usr/bin/hello': KEY}))}, 2, 'esp:/boot/efi/Aurora/limine/linux-wallace/linux.efi!.initrd!usr/bin/hello', 'private key'),
    ]
    for image, files, cls, place, finding in planted:
        with output():
            if image == 'esp':
                write(out / 'esp', files)
            else:
                with writable(out / image, scratch, btrfs if image == 'root.img' else 'rw') as point:
                    write(point, files)
            judge.expect([out], f'{finding} in {image}', cls, place, finding)
    # Deleted: written, synced, unmounted, then removed in a second mount.
    for image, name, data, cls, finding in [
            ('boot.img', 'gone', b'mail ' + DENY['email'].encode(), 4, '(email)'),
            ('boot.img', 'initramfs-old.img', initramfs({'net.conf': b'ssid=' + DENY['ssid'].encode()}), 4, '(ssid)'),
            ('boot.img', 'gone.pem', KEY, 2, 'private key'),
            ('root.img', 'root/gone-small', DENY['serial'].encode(), 4, '(serial)'),
            ('root.img', 'root/gone-compressed', big + DENY['lan'].encode() + b'\n' + big, 4, '(lan)')]:
        with output():
            options = btrfs if image == 'root.img' else 'rw'
            with writable(out / image, scratch, options) as point:
                write(point, {name: data})
            with writable(out / image, scratch, options) as point:
                (point / name).unlink()
            judge.expect([out], f'deleted {name} in {image}', cls, f'{image} raw bytes', finding)
    fat = scratch / 'esp.img'
    with fat.open('wb') as stream:
        stream.truncate(64 << 20)
    run_command('mkfs.vfat', '-F32', str(fat))
    with writable(fat, scratch) as point:
        write(point, {'limine.conf': b'x', 'gone.txt': b'mac ' + DENY['mac'].encode(), 'EFI/a.txt': DENY['host'].encode()})
    with writable(fat, scratch) as point:
        (point / 'gone.txt').unlink()
    judge.expect([fat], 'a file on a FAT image', 4, 'esp.img:/boot/efi/EFI/a.txt', '(host)')
    judge.expect([fat], 'a deleted file on a FAT image', 4, 'esp.img raw bytes', '(mac)')
    with output():
        with writable(out / 'root.img', scratch, btrfs) as point:
            write(point, {'root/usr/share/demo/data': DENY['name'].encode()})
        with writable(template / 'root.img', scratch, btrfs):  # a clean image with the same btrfs ID is already mounted
            try:
                judge.expect([out], 'the right one of two btrfs images with one ID', 4, 'root.img:/usr/share/demo/data', '(name)')
            except judge.lc.CannotRun:  # older kernels cannot mount both
                judge.result(True, '', 'refuses to run')


def run(lc):
    with tempfile.TemporaryDirectory(prefix='leak-check-self.') as scratch:
        scratch = Path(scratch).resolve()
        judge = Judge(lc, scratch)
        parts = [deny_part, tree_part] + ([image_part] if lc.can_mount() else [])
        for part in parts:
            part(judge, scratch)
    for group, (good, total) in sorted(judge.counts.items()):
        print(f'self-check: {group}: {good} of {total} as expected')
    print(f'self-check {"with" if lc.can_mount() else "without"} images: ' + (f'{judge.failures} FAILED' if judge.failures else 'passed'))
    return 1 if judge.failures else 0
