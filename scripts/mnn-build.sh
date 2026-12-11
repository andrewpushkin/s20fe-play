#!/usr/bin/env bash
# Build MNN, the LLM engine that runs models on the phone's Adreno GPU (OpenCL), and install it.
# Runs on the host, everything in Docker:
#   - the phone runtime (arm64 cross build, Ubuntu 26.04 like the phone) -> work/mnn/build-arm64
#   - MNNConvert for this host, from the same source  -> work/mnn/build-x86 (used by llm-convert.sh)
#   - the s20fe-mnn-export image (python, torch, transformers) for llm-convert.sh
# then copies the runtime and llm-chat.sh to ~/mnn on the phone.
#
#   scripts/mnn-build.sh               build and install
#   scripts/mnn-build.sh --no-install  build only
#
# MNN is pinned here (not in versions.env, which would rebuild the kernel); the patches in
# scripts/mnn/ are applied on top.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
MNN_REPO=https://github.com/alibaba/MNN.git
MNN_COMMIT=052fca7c26dc63138d83aabf77a94a99e4f4f4ae
M="$HERE/work/mnn"
INSTALL=1; [ "${1:-}" = "--no-install" ] && INSTALL=0
CROSS_IMAGE=s20fe-mnn-cross
EXPORT_IMAGE=s20fe-mnn-export
UG="$(id -u):$(id -g)"
log() { printf '\033[1;32m[*]\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

# ---- source at the pinned commit, patches applied ----
mkdir -p "$M"
if [ ! -d "$M/src/.git" ]; then
  log "fetching MNN ${MNN_COMMIT:0:12}"
  git init -q "$M/src"
  git -C "$M/src" remote add origin "$MNN_REPO"
fi
if ! git -C "$M/src" cat-file -e "$MNN_COMMIT^{commit}" 2>/dev/null; then
  git -C "$M/src" fetch -q --depth 1 origin "$MNN_COMMIT"
fi
git -C "$M/src" checkout -q -f "$MNN_COMMIT"
for p in "$HERE"/scripts/mnn/*.patch; do
  log "applying $(basename "$p")"
  git -C "$M/src" apply "$p"
done

# ---- build images ----
log "docker image $CROSS_IMAGE (aarch64 cross toolchain)"
docker build -q -t "$CROSS_IMAGE" - >/dev/null <<'EOF'
FROM ubuntu:26.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
      g++-aarch64-linux-gnu cmake ninja-build >/dev/null && rm -rf /var/lib/apt/lists/*
EOF
log "docker image $EXPORT_IMAGE (model export: torch, transformers, MNN python tools)"
docker build -q -t "$EXPORT_IMAGE" - >/dev/null <<'EOF'
FROM python:3.12-slim
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
      g++ cmake ninja-build >/dev/null && rm -rf /var/lib/apt/lists/*
RUN pip install --no-cache-dir torch --index-url https://download.pytorch.org/whl/cpu && \
    pip install --no-cache-dir transformers safetensors accelerate MNN onnx onnxslim onnxruntime \
      peft Pillow requests sentencepiece tqdm yaspin numpy datasets patchelf
# the MNN wheel's native modules ask for an executable stack, which current glibc refuses
RUN for f in /usr/local/lib/python3.12/site-packages/_*.so /usr/local/lib/python3.12/site-packages/MNN*/*.so; do \
      if [ -f "$f" ]; then patchelf --clear-execstack "$f"; fi; done
EOF

# ---- phone runtime ----
log "building the phone runtime (arm64, OpenCL, LLM with multimodal support)"
docker run --rm -u "$UG" -v "$M:/m" "$CROSS_IMAGE" sh -ec '
  cmake -S /m/src -B /m/build-arm64 -G Ninja -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_SYSTEM_NAME=Linux -DCMAKE_SYSTEM_PROCESSOR=aarch64 \
    -DCMAKE_C_COMPILER=aarch64-linux-gnu-gcc -DCMAKE_CXX_COMPILER=aarch64-linux-gnu-g++ \
    -DMNN_BUILD_LLM=ON -DMNN_BUILD_LLM_OMNI=ON -DMNN_LOW_MEMORY=ON -DMNN_CPU_WEIGHT_DEQUANT_GEMM=ON \
    -DMNN_SUPPORT_TRANSFORMER_FUSE=ON -DMNN_ARM82=ON -DMNN_OPENCL=ON \
    -DMNN_BUILD_TOOLS=OFF -DMNN_BUILD_CONVERTER=OFF >/m/cmake-arm64.log
  cmake --build /m/build-arm64 -j"$(nproc)" >/m/build-arm64.log' \
  || die "arm64 build failed, see work/mnn/build-arm64.log"

# ---- converter for this host (must match the exporter: the PyPI MNNConvert is older and
#      silently truncates llm.mnn.weight for the fused graphs the current exporter writes) ----
log "building MNNConvert for this host"
docker run --rm -u "$UG" -v "$M:/m" "$EXPORT_IMAGE" sh -ec '
  cmake -S /m/src -B /m/build-x86 -G Ninja -DCMAKE_BUILD_TYPE=Release -DMNN_BUILD_CONVERTER=ON \
    -DMNN_BUILD_TOOLS=OFF -DMNN_BUILD_LLM=OFF -DMNN_PORTABLE_BUILD=ON >/m/cmake-x86.log
  cmake --build /m/build-x86 -j"$(nproc)" --target MNNConvert >/m/build-x86.log' \
  || die "converter build failed, see work/mnn/build-x86.log"

# ---- stage and install ----
B="$M/build-arm64"
rm -rf "$M/phone" && mkdir -p "$M/phone"
cp "$B"/llm_demo "$B"/llm_bench "$B"/libllm.so "$B"/libMNN.so "$B"/express/libMNN_Express.so \
   "$B"/tools/cv/libMNNOpenCV.so "$B"/tools/audio/libMNNAudio.so \
   "$B"/source/backend/opencl/libMNN_CL.so "$HERE/scripts/llm-chat.sh" "$M/phone/"
log "runtime staged in work/mnn/phone: $(ls "$M/phone" | tr '\n' ' ')"
if [ "$INSTALL" = 1 ]; then
  log "installing to ~/mnn on the phone"
  tar -C "$M/phone" -cf - . | "$HERE/scripts/ssh.sh" 'mkdir -p ~/mnn && tar -C ~/mnn -xf - && ls ~/mnn'
fi
