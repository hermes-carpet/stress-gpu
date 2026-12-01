# syntax=docker/dockerfile:1
#
# Slim Debian + only the CUDA pieces needed for GPU testing + Claude Code.
# The NVIDIA driver, nvidia-smi and libcuda are NOT in the image: the
# NVIDIA container runtime on the host (Unraid Nvidia Driver plugin) injects them.

ARG DEBIAN_TAG=bookworm-slim
# CUDA version in NVIDIA apt package form (12-8 = CUDA 12.8). Your driver
# supports up to CUDA 13.x, so 13-0 also works if you want newer.
ARG CUDA_VER=12-8
# RTX 3060 = compute capability 8.6
ARG CUDA_ARCH=86

############################
# Stage 1: build gpu-burn  #
############################
FROM debian:${DEBIAN_TAG} AS build
ARG CUDA_VER
ARG CUDA_ARCH

RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg git make g++ \
 && curl -fsSLo /tmp/cuda-keyring.deb \
        https://developer.download.nvidia.com/compute/cuda/repos/debian12/x86_64/cuda-keyring_1.1-1_all.deb \
 && dpkg -i /tmp/cuda-keyring.deb \
 && apt-get update && apt-get install -y --no-install-recommends \
        cuda-nvcc-${CUDA_VER} \
        cuda-cudart-dev-${CUDA_VER} \
        libcublas-dev-${CUDA_VER} \
 && rm -rf /var/lib/apt/lists/*

RUN git clone --depth 1 https://github.com/wilicc/gpu-burn.git /src/gpu-burn \
 && cd /src/gpu-burn \
 && CUDA_DIR="$(ls -d /usr/local/cuda-* | head -n1)" \
 && make CUDAPATH="$CUDA_DIR" COMPUTE=${CUDA_ARCH}

############################
# Stage 2: runtime image   #
############################
FROM debian:${DEBIAN_TAG}
ARG CUDA_VER

# Enable contrib/non-free (nvtop lives there on some releases)
RUN sed -i 's/^Components: main$/Components: main contrib non-free/' \
        /etc/apt/sources.list.d/debian.sources

# Base tools + CUDA *runtime* libs only (no compiler, no dev headers)
RUN apt-get update && apt-get install -y --no-install-recommends \
        ca-certificates curl gnupg git procps less jq tini nvtop \
 && curl -fsSLo /tmp/cuda-keyring.deb \
        https://developer.download.nvidia.com/compute/cuda/repos/debian12/x86_64/cuda-keyring_1.1-1_all.deb \
 && dpkg -i /tmp/cuda-keyring.deb && rm /tmp/cuda-keyring.deb \
 && apt-get update && apt-get install -y --no-install-recommends \
        cuda-cudart-${CUDA_VER} \
        libcublas-${CUDA_VER} \
 && rm -rf /var/lib/apt/lists/*

# Make the CUDA libs findable regardless of the exact version directory
RUN ln -sfn "$(ls -d /usr/local/cuda-* | head -n1)" /usr/local/cuda \
 && echo "/usr/local/cuda/lib64" > /etc/ld.so.conf.d/cuda.conf && ldconfig

# gpu-burn build output. Copy the whole folder: depending on the gpu-burn
# version the compare kernel is a separate file (compare.ptx) or built in,
# and the binary must run from this directory either way.
COPY --from=build /src/gpu-burn/ /opt/gpu-burn/
RUN printf '#!/bin/sh\ncd /opt/gpu-burn && exec ./gpu_burn "$@"\n' > /usr/local/bin/gpu-burn \
 && chmod +x /usr/local/bin/gpu-burn

# Docker CLI only (no daemon), for when you mount the host docker socket
COPY --from=docker:cli /usr/local/bin/docker /usr/local/bin/docker

# Claude Code (native installer). Binary lives in the image; config/login
# goes to /config (mount a volume there) via CLAUDE_CONFIG_DIR.
RUN curl -fsSL https://claude.ai/install.sh | bash
ENV PATH="/root/.local/bin:${PATH}" \
    CLAUDE_CONFIG_DIR=/config \
    DISABLE_AUTOUPDATER=1 \
    NVIDIA_VISIBLE_DEVICES=all \
    NVIDIA_DRIVER_CAPABILITIES=compute,utility

WORKDIR /work

# tini = PID 1: forwards signals so `docker stop` is instant and reaps zombies.
# ENTRYPOINT only wraps; CMD is the part you override (compose `command:`
# or `docker run <image> <your command>`).
ENTRYPOINT ["/usr/bin/tini", "--"]
CMD ["sleep", "infinity"]
