# shellcheck shell=bash
# Helpers for the arm64 chroots of the rootfs build (sourced after lib.sh). Kept out of
# lib.sh, which is an input of the kernel build: changing it would rebuild the kernel.
# qemu-aarch64 for arm64 chroots (the rootfs build, dpkg in finish-rootfs). Needs root
# in a --privileged container.
register_qemu_binfmt() {
  # F flag = the interpreter is opened now, so it
  # also works inside the chroot. Registered in the (WSL) kernel until it reboots.
  [ -e /proc/sys/fs/binfmt_misc/register ] || mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc
  if [ ! -e /proc/sys/fs/binfmt_misc/qemu-aarch64 ]; then
    QEMU="$(command -v qemu-aarch64-static || command -v qemu-aarch64)"
    file -L "$QEMU" | grep -q 'static' || die "$QEMU is not static"
    # The \x escapes must reach the kernel as literal text (it decodes them itself).
    # Never let printf/echo -e expand them: a \x00 would truncate the magic, the entry
    # would then match EVERY 64-bit ELF (qemu included) and all exec()s fail with ELOOP.
    REG=':qemu-aarch64:M::\x7fELF\x02\x01\x01\x00\x00\x00\x00\x00\x00\x00\x00\x00\x02\x00\xb7\x00:\xff\xff\xff\xff\xff\xff\xff\x00\xff\xff\xff\xff\xff\xff\xff\xff\xfe\xff\xff\xff:'"$QEMU"':F'
    printf '%s\n' "$REG" > /proc/sys/fs/binfmt_misc/register
    # sanity: the entry must be for aarch64 only (e_machine 0xb7)
    grep -q '^magic 7f454c460201010000000000000000000200b700$' /proc/sys/fs/binfmt_misc/qemu-aarch64 \
      || { echo -1 > /proc/sys/fs/binfmt_misc/qemu-aarch64; die "binfmt registration malformed, removed"; }
    log "registered qemu-aarch64 binfmt"
  fi
}

# bind the kernel filesystems into a chroot at $1, and undo it
mount_chroot()  { local d; for d in proc sys dev dev/pts; do mount --bind "/$d" "$1/$d"; done; }
umount_chroot() { local d; for d in dev/pts dev sys proc; do umount -l "$1/$d" 2>/dev/null || true; done; }
