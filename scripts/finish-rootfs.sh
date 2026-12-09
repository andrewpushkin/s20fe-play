#!/usr/bin/env bash
# Add the kernel modules to the base rootfs:
#   work/out/rootfs-base.tar.zst + modules.tar.zst -> work/out/rootfs.tar.zst
# Runs in the builder container as root (keeps file owners). Needs no emulation:
# the host depmod indexes the arm64 modules.
. "$(dirname "$0")/lib.sh"
[ "$(id -u)" = 0 ] || die "run as root in the container"
for f in rootfs-base.tar.zst modules.tar.zst kernel.release; do
  [ -s "$OUTD/$f" ] || die "missing work/out/$f (make rootfs-base kernel)"
done
KREL="$(cat "$OUTD/kernel.release")"
R=/tmp/rootfs-final
rm -rf "$R"; mkdir -p "$R"
TAR=(--numeric-owner --xattrs --xattrs-include='*' --acls)
zstd -dc "$OUTD/rootfs-base.tar.zst" | tar -C "$R" "${TAR[@]}" -xpf -
log "kernel modules ($KREL)"
zstd -dc "$OUTD/modules.tar.zst" | tar -C "$R/usr" -xf -
depmod -b "$R" -a "$KREL"
[ -s "$R/usr/lib/modules/$KREL/modules.dep" ] || die "depmod produced no modules.dep"
echo "KERNEL=$KREL" >> "$R/etc/s20fe-release"
cp "$R/etc/s20fe-release" "$OUTD/s20fe-release"
log "packing rootfs"
tar -C "$R" "${TAR[@]}" -cf - . | zstd -q -T0 -10 -f -o "$OUTD/rootfs.tar.zst"
rm -rf "$R"
chown "${HOST_UID:-0}:${HOST_GID:-0}" "$OUTD/rootfs.tar.zst" "$OUTD/s20fe-release"
log "rootfs ready: work/out/rootfs.tar.zst ($(ls -sh "$OUTD/rootfs.tar.zst" | cut -d' ' -f1))"
