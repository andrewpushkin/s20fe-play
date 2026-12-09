#!/usr/bin/env bash
# Update kernel/DTB/modules on a running phone over ssh (no mass storage, no flashing).
# Runs on the host. Keeps the previous kernel as BOOTAA64.EFI.bak on the ESP.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
set -a; . "$HERE/config.env"; set +a
O="$HERE/work/out"; S="$HERE/scripts/ssh.sh"
KREL=$(cat "$O/kernel.release")
"$S" "mkdir -p /tmp/k"
for f in Image "r8q-${DTB_VARIANT:-simpledrm}.dtb" modules.tar.zst; do
  "$S" "cat > /tmp/k/$f" < "$O/$f"
done
"$S" "echo '$PHONE_PASSWORD' | sudo -S -p '' sh -ec '
  zstd -dc /tmp/k/modules.tar.zst | tar -C /usr -xf - && depmod -a $KREL
  mount /boot/efi 2>/dev/null || true
  cp /boot/efi/EFI/BOOT/BOOTAA64.EFI /boot/efi/EFI/BOOT/BOOTAA64.EFI.bak
  cp /boot/efi/r8q.dtb /boot/efi/r8q.dtb.bak
  cp /tmp/k/Image /boot/efi/EFI/BOOT/BOOTAA64.EFI
  cp /tmp/k/r8q-${DTB_VARIANT:-simpledrm}.dtb /boot/efi/r8q.dtb
  sync; rm -rf /tmp/k'"
echo "[+] kernel $KREL deployed; reboot the phone to use it (make ssh CMD='sudo reboot')"
