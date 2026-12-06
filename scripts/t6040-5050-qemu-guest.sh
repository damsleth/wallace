#!/bin/sh
# Offline 5050 QEMU rehearsal. Called in a read-only target-root chroot; writes only /tmp.
# Usage: sh /tmp/payload/t6040-5050-qemu-guest.sh. No rig lease, network or devices.
set -u
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
cd /tmp/payload || exit 1
printf 'KERNEL '; uname -r
printf 'PAGES '; getconf PAGESIZE
printf 'ROOT_MOUNT '; findmnt -no OPTIONS / || :
printf 'DRM_NODES '; if [ -d /dev/dri ]; then ls /dev/dri; else echo none; fi
printf 'ICD_LOADER '; pacman -Q vulkan-icd-loader llvm-libs 2>&1
sha256sum -c SHA256SUMS || exit 1
mkdir -m 700 /tmp/gnupg; export GNUPGHOME=/tmp/gnupg
gpg --no-options --batch --import /usr/share/pacman/keyrings/archlinuxarm.gpg || exit 1
for p in swrast llvm glmark2 mesa-utils vulkan-tools; do
    echo "SIGNATURE $p"
    gpg --no-options --batch --verify "$p.pkg.tar.xz.sig" "$p.pkg.tar.xz" || exit 1
done
mkdir -p /tmp/software /tmp/tools
for p in swrast llvm; do tar -xJf "$p.pkg.tar.xz" -C /tmp/software usr || exit 1; done
for p in glmark2 mesa-utils vulkan-tools; do tar -xJf "$p.pkg.tar.xz" -C /tmp/tools usr || exit 1; done
printf 'ROOT_MESA_BEFORE\n'; for f in /usr/lib/libEGL_mesa.so.0 /usr/lib/libgbm.so.1 /usr/lib/libvulkan_asahi.so; do [ ! -e "$f" ] || sha256sum "$f"; done
printf 'REAL_5050_PREP\n'
PATH="/tmp/tools/usr/bin:$PATH" PKG=/tmp/payload MESA_PREFIX=/tmp/asahi DEQP_BIN=/tmp/payload/deqp-adapted DEQP_SHA256=e48a9c9336b62ade8847bf9364c53289752d56d69f8363060bd06510ff5836cb VK_RENDER_BIN=/tmp/payload/sustained-vk VK_RENDER_SHA256=b45b6fd16127bd027d9f0b37c1d8b209a81124a9b0ee0eb0d0aea0d60a04c84b bash /tmp/payload/t6040-gpu-smoke.sh prep || exit 1
printf 'NATIVE_CTS_LOADER\n'; readelf -l deqp-khronos | grep 'Requesting program interpreter'; ldd ./deqp-khronos
printf 'ADAPTED_CTS_LOADER\n'; readelf -l deqp-adapted | grep 'Requesting program interpreter'; ldd ./deqp-adapted
printf 'ASAHI_EGL_DEPENDENCIES\n'; LD_LIBRARY_PATH=/tmp/asahi/usr/lib ldd /tmp/asahi/usr/lib/libEGL_mesa.so.0
printf 'ASAHI_VULKAN_DEPENDENCIES\n'; LD_LIBRARY_PATH=/tmp/asahi/usr/lib ldd /tmp/asahi/usr/lib/libvulkan_asahi.so
printf 'SOFTWARE_VULKAN_DEPENDENCIES\n'; LD_LIBRARY_PATH=/tmp/software/usr/lib ldd /tmp/software/usr/lib/libvulkan_lvp.so
export LD_LIBRARY_PATH=/tmp/software/usr/lib
export VK_DRIVER_FILES=/tmp/software/usr/share/vulkan/icd.d/lvp_icd.json
for binary in deqp-khronos deqp-adapted; do
    echo "SOFTWARE_TRIANGLE $binary"
    timeout 30 "./$binary" -n dEQP-VK.api.smoke.triangle --deqp-log-filename="/tmp/$binary.qpa" --deqp-log-images=disable --deqp-log-shader-sources=disable
    echo "TRIANGLE_EXIT=$?"
    grep -E 'deviceName|<Result StatusCode=' "/tmp/$binary.qpa" 2>/dev/null || :
done
if [ -x ./sustained-vk ]; then
    echo SUSTAINED_SOFTWARE
    timeout 40 ./sustained-vk --seconds 2
    echo "SUSTAINED_EXIT=$?"
else echo SUSTAINED_UNAVAILABLE; fi
export LD_LIBRARY_PATH=/tmp/asahi/usr/lib
export LIBGL_DRIVERS_PATH=/tmp/asahi/usr/lib/dri GBM_BACKENDS_PATH=/tmp/asahi/usr/lib/gbm
export __EGL_VENDOR_LIBRARY_FILENAMES=/tmp/asahi/usr/share/glvnd/egl_vendor.d/50_mesa.json
export VK_DRIVER_FILES=/tmp/asahi/usr/share/vulkan/icd.d/asahi_icd.json
printf 'ASAHI_RUNTIME_LOADER\n'; LD_DEBUG=libs timeout 15 /tmp/tools/usr/bin/vulkaninfo --summary >/tmp/asahi-loader.out 2>&1; grep -E '/tmp/asahi/usr/lib/.*(libvulkan_asahi|libEGL_mesa|libgbm)' /tmp/asahi-loader.out || :
printf 'ASAHI_EGL_VENDOR\n'; cat "$__EGL_VENDOR_LIBRARY_FILENAMES"
printf 'ASAHI_VULKAN_ICD\n'; cat "$VK_DRIVER_FILES"
printf 'ASAHI_VULKANINFO\n'; timeout 15 /tmp/tools/usr/bin/vulkaninfo --summary; echo "VULKANINFO_EXIT=$?"
printf 'ASAHI_EGLINFO\n'; timeout 15 /tmp/tools/usr/bin/eglinfo -B; echo "EGLINFO_EXIT=$?"
printf 'GLMARK_GBM\n'; timeout 15 /tmp/tools/usr/bin/glmark2-es2-drm --off-screen; echo "GLMARK_EXIT=$?"
printf 'ROOT_MESA_AFTER\n'; for f in /usr/lib/libEGL_mesa.so.0 /usr/lib/libgbm.so.1 /usr/lib/libvulkan_asahi.so; do [ ! -e "$f" ] || sha256sum "$f"; done
printf 'REHEARSAL_FINISHED\n'
