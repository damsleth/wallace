#!/bin/sh
# Offline exact-root QEMU GL rehearsal; root is read-only and writes stay in /tmp.
# Executed as /tmp/payload/t6040-5050-qemu-guest.sh by t6040-5050-qemu-init.
set -u
export PATH=/usr/bin:/usr/sbin:/bin:/sbin
cd /tmp/payload || exit 1
sha256sum -c SHA256SUMS || exit 1
. ./pins
printf 'KERNEL '; uname -r
printf 'PAGES '; getconf PAGESIZE
printf 'ROOT_MOUNT '; findmnt -no OPTIONS / || :
printf 'DRM_NODES '; if [ -d /dev/dri ]; then ls /dev/dri; else echo none; fi
printf 'ROOT_PACKAGES '; pacman -Q llvm-libs vulkan-icd-loader
mkdir -p /tmp/tools /tmp/cache
for p in glmark2 mesa-utils vulkan-tools; do tar -xJf "$p.pkg.tar.xz" -C /tmp/tools usr || exit 1; done
printf 'ROOT_MESA_BEFORE\n'; for f in /usr/lib/libEGL_mesa.so.0 /usr/lib/libgbm.so.1; do sha256sum "$f"; done
printf 'REAL_5050_PREP\n'
PATH="/tmp/tools/usr/bin:$PATH" PKG=/tmp/payload MESA_PREFIX=/tmp/asahi DEQP_BIN=/tmp/payload/deqp-vk DEQP_SHA256="$DEQP_SHA256" VK_RENDER_BIN=/tmp/payload/t6040-vk-render VK_RENDER_SHA256="$VK_RENDER_SHA256" GL_RENDER_BIN=/tmp/payload/t6040-gl-render GL_RENDER_SHA256="$GL_RENDER_SHA256" bash /tmp/payload/t6040-gpu-smoke.sh prep || exit 1
printf 'GL_RENDER_LOADER\n'; readelf -l ./t6040-gl-render | grep 'Requesting program interpreter'; ldd ./t6040-gl-render
export HOME=/tmp XDG_CACHE_HOME=/tmp/cache LD_LIBRARY_PATH=/tmp/asahi/usr/lib
export LIBGL_DRIVERS_PATH=/tmp/asahi/usr/lib/dri GBM_BACKENDS_PATH=/tmp/asahi/usr/lib/gbm
export __EGL_VENDOR_LIBRARY_FILENAMES=/tmp/asahi/usr/share/glvnd/egl_vendor.d/50_mesa.json
printf 'SOFTWARE_GL_RENDER\n'; LD_DEBUG=libs LD_DEBUG_OUTPUT=/tmp/gl-loader timeout 30 ./t6040-gl-render --software --seconds 2; gl_rc=$?; echo "GL_RENDER_EXIT=$gl_rc"
printf 'EGL_PREFIX_RUNTIME\n'; grep -hE 'calling init: /tmp/asahi/usr/lib/(libEGL|libgbm|libgallium)' /tmp/gl-loader.* || :
printf 'ROOT_MESA_AFTER\n'; for f in /usr/lib/libEGL_mesa.so.0 /usr/lib/libgbm.so.1; do sha256sum "$f"; done
printf 'GL_REHEARSAL_FINISHED\n'
exit "$gl_rc"
