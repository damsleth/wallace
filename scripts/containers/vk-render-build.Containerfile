# Build and software-test image for t6040-vk-render (podman, 2026-12-17): localhost/wallace-vkrender:trixie.
# gcc, Vulkan headers + loader, glslang and lavapipe (mesa-vulkan-drivers) for scripts/t6040-{build,test}-vk-render.sh.
# Build: podman build -t localhost/wallace-vkrender:trixie -f vk-render-build.Containerfile .
FROM docker.io/library/debian:trixie@sha256:5f7804931eafcc35b5b18ed000c1858c88a5773ff78e1316e6bb6d10d0615fa0
ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update -qq && apt-get install -y -qq --no-install-recommends \
        gcc libc6-dev libvulkan-dev glslang-tools mesa-vulkan-drivers binutils && \
    rm -rf /var/lib/apt/lists/* && gcc --version | head -1 && glslangValidator --version | head -1
