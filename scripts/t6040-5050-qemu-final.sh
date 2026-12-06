#!/bin/sh
# Offline follow-up on the read-only exact-root QEMU guest; writes only /tmp.
# Usage: executed as /tmp/payload/t6040-5050-qemu-guest.sh by t6040-5050-qemu-init.
set -u
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
cd /tmp/payload || exit 1
sha256sum -c SHA256SUMS || exit 1
printf 'KERNEL '; uname -r
printf 'PAGES '; getconf PAGESIZE
printf 'ROOT_MOUNT '; findmnt -no OPTIONS / || :
printf 'DRM_NODES '; if [ -d /dev/dri ]; then ls /dev/dri; else echo none; fi
mkdir -m 700 /tmp/gnupg; export GNUPGHOME=/tmp/gnupg
gpg --no-options --batch --import /usr/share/pacman/keyrings/archlinuxarm.gpg || exit 1
for p in swrast llvm; do gpg --no-options --batch --verify "$p.pkg.tar.xz.sig" "$p.pkg.tar.xz" || exit 1; done
mkdir -p /tmp/software /tmp/cache
for p in swrast llvm; do tar -xJf "$p.pkg.tar.xz" -C /tmp/software usr || exit 1; done
export HOME=/tmp XDG_CACHE_HOME=/tmp/cache LD_LIBRARY_PATH=/tmp/software/usr/lib
export VK_DRIVER_FILES=/tmp/software/usr/share/vulkan/icd.d/lvp_icd.json
printf 'FINAL_RENDERER_LOADER\n'; readelf -l sustained-vk-v2 | grep 'Requesting program interpreter'; ldd ./sustained-vk-v2
printf 'FINAL_RENDERER_SOFTWARE\n'; timeout 40 ./sustained-vk-v2 --seconds 2; echo "FINAL_RENDERER_EXIT=$?"
printf 'NATIVE_CTS_WRITABLE_CACHE\n'; timeout 30 ./deqp-khronos -n dEQP-VK.api.smoke.triangle --deqp-log-filename=/tmp/native-cache.qpa --deqp-log-images=disable --deqp-log-shader-sources=disable; echo "NATIVE_CTS_EXIT=$?"
grep -E 'deviceName|<Result StatusCode=' /tmp/native-cache.qpa 2>/dev/null || :
printf 'FINAL_REHEARSAL_FINISHED\n'
