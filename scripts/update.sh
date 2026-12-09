#!/usr/bin/env bash
# Replace the phone's Ubuntu (rootfs + kernel + dtb) with the freshly built one over
# ssh: no download mode, no buttons, no Samsung menus. Runs on the host.
#
#  1. uploads rootfs.tar.zst, Image and the dtb (USB cable or Wi-Fi)
#  2. unpacks the rootfs into /.s20fe-update/root next to the running system and
#     puts the new kernel on the ESP (the previous one stays as *.bak)
#  3. reboots; the initramfs swaps the trees before systemd starts
#     (initramfs/s20fe-update.sh) and keeps the old system in /.s20fe-old
#
# Kept across the update: what /etc/s20fe/preserve on the phone lists (home dirs,
# ssh host keys, machine-id, ...) and all passwords. NO_REBOOT=1 only stages it.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
set -a; . "$HERE/config.env"; set +a
O="$HERE/work/out"
DTB="r8q-${DTB_VARIANT:-simpledrm}.dtb"
for f in rootfs.tar.zst Image "$DTB"; do
  [ -s "$O/$f" ] || { echo "missing work/out/$f: run make build first" >&2; exit 1; }
done
# sudo password on the phone (if you changed it there, pass SUDO_PASSWORD=...)
PW="${SUDO_PASSWORD:-$PHONE_PASSWORD}"

# pin one address for the upload (after the reboot any address will do)
ASKED_IP="${PHONE_IP:-}"
if [ -z "${PHONE_IP:-}" ]; then
  if ping -c1 -W1 172.16.42.1 >/dev/null 2>&1; then PHONE_IP=172.16.42.1
  elif [ -s "$HERE/work/phone-ip" ]; then PHONE_IP=$(cat "$HERE/work/phone-ip")
  else PHONE_IP="$PHONE_HOSTNAME.local"; fi
fi
export PHONE_IP
S() { "$HERE/scripts/ssh.sh" "$@"; }
as_root() { printf '%s\n' "$PW" | S "sudo -k -S -p '' sh -eu $1"; }

echo "[*] phone: $PHONE_USER@$PHONE_IP ($(S 'cat /etc/s20fe-release 2>/dev/null | tr "\n" " "' || true))"
S 'rm -rf ~/.s20fe-upload && mkdir -p ~/.s20fe-upload'
for f in rootfs.tar.zst Image "$DTB"; do
  echo "[*] uploading $f ($(du -h "$O/$f" | cut -f1))"
  S "cat > ~/.s20fe-upload/$f" < "$O/$f"
done
S 'cat > ~/.s20fe-upload/stage.sh' <<STAGE
U=/home/$PHONE_USER/.s20fe-upload
echo "[phone] removing the system replaced by the previous update"
rm -rf /.s20fe-old /.s20fe-update
mkdir -p /.s20fe-update/root
echo "[phone] unpacking the new rootfs"
zstd -dc \$U/rootfs.tar.zst | tar -C /.s20fe-update/root --numeric-owner --xattrs --xattrs-include='*' --acls -xpf -
test -x /.s20fe-update/root/usr/lib/systemd/systemd
echo "[phone] installing kernel and dtb on the ESP"
ls /boot/efi/EFI/BOOT/BOOTAA64.EFI >/dev/null
cp /boot/efi/EFI/BOOT/BOOTAA64.EFI /boot/efi/EFI/BOOT/BOOTAA64.EFI.bak
cp /boot/efi/r8q.dtb /boot/efi/r8q.dtb.bak
cp \$U/Image /boot/efi/EFI/BOOT/BOOTAA64.EFI
cp \$U/$DTB /boot/efi/r8q.dtb
touch /.s20fe-update/READY
rm -rf \$U
sync
echo "[phone] staged"
STAGE
as_root '~/.s20fe-upload/stage.sh'

if [ "${NO_REBOOT:-0}" = 1 ]; then
  echo "[+] staged; it is installed on the next reboot (make ssh CMD='sudo reboot')"
  exit 0
fi
echo "[*] rebooting the phone"
as_root '-c "systemd-run --quiet --on-active=2 systemctl reboot"'
sleep 20
for i in $(seq 1 36); do
  # USB networking needs `make net` again after a reboot, so let ssh.sh fall back to Wi-Fi
  if rel=$(PHONE_IP="$ASKED_IP" timeout 10 "$HERE/scripts/ssh.sh" 'cat /etc/s20fe-release' 2>/dev/null); then
    echo "[+] phone is back with the new system:"; echo "$rel" | sed 's/^/    /'
    exit 0
  fi
  printf '.'; sleep 5
done
echo
echo "[!] phone did not come back over ssh within ~3 min (IP may have changed:" >&2
echo "    check its screen, or plug in USB and run make net && make ssh)" >&2
exit 1
