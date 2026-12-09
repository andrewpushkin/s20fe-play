#!/usr/bin/env bash
# Build the mainline kernel (Image with embedded initramfs), the r8q device trees
# and the modules. Runs in the builder container as the invoking user.
. "$(dirname "$0")/lib.sh"
export ARCH=arm64 LLVM=1

fetch_r8q_arch

if [ ! -f "$KSRC/Makefile" ]; then
  log "downloading linux-$KERNEL_VERSION"
  major="${KERNEL_VERSION%%.*}"
  curl -fL "https://cdn.kernel.org/pub/linux/kernel/v${major}.x/linux-$KERNEL_VERSION.tar.xz" | tar -xJ -C "$WORK"
fi

if [ ! -f "$KSRC/.r8q-patched" ]; then
  log "applying r8q patches + device tree"
  cp "$R8Q/patches/fts5cu56a.c" "$KSRC/drivers/input/touchscreen/"
  cp "$R8Q"/dts/*.dts "$R8Q"/dts/*.dtsi "$KSRC/arch/arm64/boot/dts/qcom/"
  for p in "$R8Q"/patches/*.patch; do
    echo "    $(basename "$p")"
    patch -s -p1 -N -d "$KSRC" < "$p"
  done
  echo "$R8Q_ARCH_COMMIT" > "$KSRC/.r8q-patched"
fi

# This project's own kernel patches (patches/*.patch), each applied once.
for p in "$SRC"/patches/*.patch; do
  [ -e "$p" ] || continue
  if patch -s -p1 -R -f --dry-run -d "$KSRC" < "$p" >/dev/null 2>&1; then continue; fi
  log "applying $(basename "$p")"
  patch -s -p1 -N -d "$KSRC" < "$p" || die "$(basename "$p") does not apply"
done

log "staging initramfs (r8q-arch init + static arm64 busybox)"
rm -rf "$WORK/initramfs"
mkdir -p "$WORK/initramfs"/{bin,dev,proc,sys,mnt/esp,newroot}
install -m755 /opt/arm64/busybox "$WORK/initramfs/bin/busybox"
install -m755 "$R8Q/initramfs/init" "$WORK/initramfs/init"
sed -i 's/r8q ARCH switch_root/r8q Ubuntu switch_root/; s/ARCH BOOT FAILED/UBUNTU BOOT FAILED/' "$WORK/initramfs/init"
# s20fe: install a rootfs staged by `make update` right after userdata is mounted
install -m644 "$SRC/initramfs/s20fe-update.sh" "$WORK/initramfs/s20fe-update.sh"
sed -i '/^if \[ -z "\$REASON" \] && \[ ! -x \/newroot\/usr\/lib\/systemd\/systemd \]/i [ -z "$REASON" ] \&\& . /s20fe-update.sh' "$WORK/initramfs/init"
grep -q '^\[ -z "\$REASON" \] && \. /s20fe-update.sh' "$WORK/initramfs/init" || die "could not hook s20fe-update into the initramfs init"
cp "$R8Q/initramfs/irfs.devnodes" "$WORK/initramfs.devnodes"

# fixed "built by" string: the build user often has no passwd entry in the container
export KBUILD_BUILD_USER=s20fe KBUILD_BUILD_HOST=s20fe-builder

log "configuring (arm64 defconfig + r8q_bringup.config + server.config)"
mkdir -p "$KOUT"
make -s -C "$KSRC" O="$KOUT" defconfig
"$KSRC/scripts/kconfig/merge_config.sh" -m -O "$KOUT" "$KOUT/.config" \
  "$R8Q/config/r8q_bringup.config" "$SRC/config/server.config" >/dev/null
make -s -C "$KSRC" O="$KOUT" olddefconfig
# Report fragment options that did not stick (missing deps etc.)
for frag in "$R8Q/config/r8q_bringup.config" "$SRC/config/server.config"; do
  grep -E '^CONFIG_[A-Z0-9_]+=[ym]$' "$frag" | while IFS== read -r k v; do
    got="$(grep -E "^$k=" "$KOUT/.config" | cut -d= -f2 || true)"
    [ "$got" = "$v" ] || [ "$v" = m -a "$got" = y ] && continue
    # r8q-arch asks for the simplefb framebuffer; it cannot coexist with simpledrm,
    # which drives the same display here
    [ "$k" = CONFIG_FB_SIMPLE ] && grep -q '^CONFIG_DRM_SIMPLEDRM=y' "$KOUT/.config" && continue
    warn "$k=$v requested, got '${got:-unset}'"
  done
done

log "building with $(nproc) jobs"
# kbuild's normal one-line-per-file output (CC/LD/...), so a long build shows
# progress; KBUILD_QUIET=1 hides it
make ${KBUILD_QUIET:+-s} -C "$KSRC" O="$KOUT" -j"$(nproc)" Image modules \
  qcom/sm8250-samsung-r8q.dtb qcom/sm8250-samsung-r8q-simpledrm.dtb

KREL="$(make -s -C "$KSRC" O="$KOUT" kernelrelease)"
log "installing modules for $KREL"
rm -rf "$WORK/modules"
make -s -C "$KSRC" O="$KOUT" INSTALL_MOD_PATH="$WORK/modules" INSTALL_MOD_STRIP=1 modules_install
rm -f "$WORK/modules/lib/modules/$KREL/build" "$WORK/modules/lib/modules/$KREL/source"

cp "$KOUT/arch/arm64/boot/Image" "$OUTD/Image"
cp "$KOUT/arch/arm64/boot/dts/qcom/sm8250-samsung-r8q.dtb" "$OUTD/r8q-msm.dtb"
cp "$KOUT/arch/arm64/boot/dts/qcom/sm8250-samsung-r8q-simpledrm.dtb" "$OUTD/r8q-simpledrm.dtb"
tar -C "$WORK/modules" -cf - lib | zstd -q -T0 -f -o "$OUTD/modules.tar.zst"
echo "$KREL" > "$OUTD/kernel.release"
log "kernel $KREL ready: $(ls -sh "$OUTD/Image" | cut -d' ' -f1) Image, dtbs, modules -> work/out/"
