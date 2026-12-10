#!/usr/bin/env bash
# Build the Ubuntu arm64 root filesystem for the phone, without the kernel modules
# -> work/out/rootfs-base.tar.zst (finish-rootfs.sh adds the modules -> rootfs.tar.zst).
# Needs no kernel, so CI builds it in parallel with the kernel.
# Runs in the builder container as root (--privileged: binfmt + chroot).
. "$(dirname "$0")/lib.sh"
[ "$(id -u)" = 0 ] || die "run as root in the container"
fetch_r8q_arch

# qemu-aarch64 for the arm64 chroot. F flag = the interpreter is opened now, so it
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

PKGS=(
  systemd systemd-sysv systemd-resolved systemd-timesyncd udev dbus libpam-systemd kmod
  ubuntu-keyring apt-utils locales tzdata sudo ca-certificates
  openssh-server netplan.io wpasupplicant iw wireless-regdb rfkill
  iproute2 iputils-ping netbase curl wget avahi-daemon libnss-mdns
  i2c-tools pciutils usbutils dosfstools e2fsprogs zstd lm-sensors
  kbd console-setup-linux
  nano vim-tiny less htop tmux bash-completion unattended-upgrades
  mesa-opencl-icd mesa-vulkan-drivers ocl-icd-libopencl1 clinfo vulkan-tools
  # libOpenCL.so (unversioned): MNN's OpenCL backend dlopen()s that name, and without
  # it MNN silently falls back to the CPU
  ocl-icd-opencl-dev
)
R=/tmp/rootfs
rm -rf "$R"
log "mmdebstrap Ubuntu $UBUNTU_SUITE arm64"
mmdebstrap --mode=root --arch=arm64 --variant=minbase \
  --components="main restricted universe multiverse" \
  --include="$(IFS=,; echo "${PKGS[*]}")" \
  --aptopt='Acquire::Retries "3"' \
  "$UBUNTU_SUITE" "$R" \
  "deb $UBUNTU_MIRROR $UBUNTU_SUITE main restricted universe multiverse" \
  "deb $UBUNTU_MIRROR $UBUNTU_SUITE-updates main restricted universe multiverse" \
  "deb $UBUNTU_MIRROR $UBUNTU_SUITE-security main restricted universe multiverse"

mount_chroot() { for d in proc sys dev dev/pts; do mount --bind "/$d" "$R/$d"; done; }
umount_chroot() { for d in dev/pts dev sys proc; do umount -l "$R/$d" 2>/dev/null || true; done; }
trap umount_chroot EXIT
mount_chroot
in_root() { chroot "$R" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin LANG=C.UTF-8 "$@"; }

log "Wi-Fi firmware"
FW="$R/usr/lib/firmware/ath11k/QCA6390/hw2.0"
mkdir -p "$FW"
for f in amss.bin board-2.bin m3.bin; do
  [ -s "$WORK/fw/$f" ] || curl -fsSL --create-dirs -o "$WORK/fw/$f" "$LINUX_FIRMWARE_URL/ath11k/QCA6390/hw2.0/$f"
  install -m644 "$WORK/fw/$f" "$FW/$f"
done

log "GPU firmware (the Samsung-signed zap shader is copied from apnhlos on the phone)"
for f in a650_sqe.fw a650_gmu.bin; do
  [ -s "$WORK/fw/$f" ] || curl -fsSL --create-dirs -o "$WORK/fw/$f" "$LINUX_FIRMWARE_URL/qcom/$f"
  install -Dm644 "$WORK/fw/$f" "$R/usr/lib/firmware/qcom/$f"
done

log "r8q device services (from r8q-arch) + server overlay"
RO="$R8Q/rootfs"
install -Dm644 "$RO/etc/systemd/system/r8q-wifi.service"       "$R/etc/systemd/system/r8q-wifi.service"
install -Dm644 "$RO/etc/systemd/system/r8q-usb-gadget.service" "$R/etc/systemd/system/r8q-usb-gadget.service"
install -Dm755 "$RO/usr/local/sbin/r8q-usb-gadget-up.sh"       "$R/usr/local/sbin/r8q-usb-gadget-up.sh"
install -Dm644 "$RO/etc/modprobe.d/r8q-wifi-blacklist.conf"    "$R/etc/modprobe.d/r8q-wifi-blacklist.conf"
install -Dm644 "$RO/etc/modprobe.d/r8q-camera-blacklist.conf"  "$R/etc/modprobe.d/r8q-camera-blacklist.conf"
install -Dm644 "$RO/etc/tmpfiles.d/50-r8q-cpuidle.conf"        "$R/etc/tmpfiles.d/50-r8q-cpuidle.conf"
install -Dm644 "$RO/etc/sysctl.d/50-r8q-printk.conf"           "$R/etc/sysctl.d/50-r8q-printk.conf"
install -Dm644 "$RO/etc/systemd/journald.conf.d/r8q-sync.conf" "$R/etc/systemd/journald.conf.d/r8q-sync.conf"
install -Dm644 "$RO/etc/systemd/network/20-usb0.network"       "$R/etc/systemd/network/20-usb0.network"
install -Dm755 "$RO/usr/local/sbin/r8q-noidle.sh"              "$R/usr/local/sbin/r8q-noidle.sh"
install -Dm644 "$RO/etc/systemd/system/r8q-noidle.service"     "$R/etc/systemd/system/r8q-noidle.service"
# Ubuntu paths / ordering
sed -i 's|/usr/bin/modprobe|/usr/sbin/modprobe|g; s|^After=r8q-battery.service r8q-touch.service|After=r8q-battery.service|' \
  "$R/etc/systemd/system/r8q-wifi.service"
sed -i 's|^After=multi-user.target|After=r8q-battery.service\nWants=r8q-battery.service|' \
  "$R/etc/systemd/system/r8q-usb-gadget.service"
printf '\n[Link]\nRequiredForOnline=no\n' >> "$R/etc/systemd/network/20-usb0.network"
# root owns everything: the checkout's owner (the PC user, uid 1000 = the phone user)
# must not own /etc, /usr or root-run scripts
cp -a --no-preserve=ownership "$SRC/overlay/." "$R/"

log "system configuration"
echo "$PHONE_HOSTNAME" > "$R/etc/hostname"
cat > "$R/etc/hosts" <<HOSTS
127.0.0.1 localhost
127.0.1.1 $PHONE_HOSTNAME
::1 localhost ip6-localhost ip6-loopback
HOSTS
cat > "$R/etc/fstab" <<FSTAB
# <fs>            <mount>    <type> <options>                                  <dump> <pass>
PARTLABEL=userdata /          ext4  defaults,noatime,errors=remount-ro,x-systemd.growfs 0 1
PARTLABEL=cache    /boot/efi  vfat  umask=0077,noauto,nofail,x-systemd.automount 0 0
FSTAB
mkdir -p "$R/boot/efi"
rm -f "$R/etc/apt/sources.list"
cat > "$R/etc/apt/sources.list.d/ubuntu.sources" <<APT
Types: deb
URIs: $UBUNTU_MIRROR
Suites: $UBUNTU_SUITE $UBUNTU_SUITE-updates $UBUNTU_SUITE-backports
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg

Types: deb
URIs: $UBUNTU_MIRROR
Suites: $UBUNTU_SUITE-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
APT

# locale + timezone
sed -i "s/^# *\($LOCALE\)/\1/" "$R/etc/locale.gen"
grep -q "^$LOCALE" "$R/etc/locale.gen" || echo "$LOCALE ${LOCALE#*.}" >> "$R/etc/locale.gen"
in_root locale-gen >/dev/null
echo "LANG=$LOCALE" > "$R/etc/default/locale"
ln -sf "/usr/share/zoneinfo/$TIMEZONE" "$R/etc/localtime"
echo "$TIMEZONE" > "$R/etc/timezone"

# admin user (render: the GPU's /dev/dri/renderD128)
in_root groupadd -f -r render
in_root useradd -m -s /bin/bash -G sudo,adm,dialout,plugdev,render,video "$PHONE_USER"
echo "$PHONE_USER:$PHONE_PASSWORD" | in_root chpasswd
in_root passwd -l root >/dev/null
SSHD="$R/home/$PHONE_USER/.ssh"
install -d -m700 "$SSHD"
: > "$SSHD/authorized_keys"
# the project key (make config); absent in CI builds
[ -f "$WORK/ssh/id_ed25519.pub" ] && cat "$WORK/ssh/id_ed25519.pub" >> "$SSHD/authorized_keys"
if [ -n "${SSH_AUTHORIZED_KEYS_FILE:-}" ] && [ -f "/hostkeys/$(basename "$SSH_AUTHORIZED_KEYS_FILE")" ]; then
  cat "/hostkeys/$(basename "$SSH_AUTHORIZED_KEYS_FILE")" >> "$SSHD/authorized_keys"
fi
chmod 600 "$SSHD/authorized_keys"
in_root chown -R "$PHONE_USER:$PHONE_USER" "/home/$PHONE_USER/.ssh"
printf "PasswordAuthentication %s\nKbdInteractiveAuthentication %s\n" "${SSH_PASSWORD_AUTH:-yes}" "${SSH_PASSWORD_AUTH:-yes}" >> "$R/etc/ssh/sshd_config.d/10-s20fe.conf"
# fresh host keys for this build
rm -f "$R"/etc/ssh/ssh_host_*
in_root ssh-keygen -A >/dev/null

# networking: systemd-networkd via netplan (Wi-Fi) + r8q's static usb0 gadget
ln -sf ../run/systemd/resolve/stub-resolv.conf "$R/etc/resolv.conf"
if [ -n "${WIFI_SSID:-}" ]; then
  # netplan's networkd backend cannot match Wi-Fi by driver, so a .link file gives
  # the QCA6390 a fixed name and a fixed MAC (ath11k picks a random one per boot
  # on this phone, which would change the DHCP address every boot).
  cat > "$R/etc/systemd/network/10-r8q-wlan.link" <<LINK
[Match]
Driver=ath11k_pci

[Link]
Name=wlan0
MACAddress=$WIFI_MAC
LINK
  python3 - "$R/etc/netplan/50-wifi.yaml" <<'PY'
import json, os, sys
e = os.environ
y = f"""network:
  version: 2
  renderer: networkd
  wifis:
    wlan0:
      regulatory-domain: {json.dumps(e.get('WIFI_COUNTRY') or 'US')}
      dhcp4: true
      optional: true
      access-points:
        {json.dumps(e['WIFI_SSID'])}:
          password: {json.dumps(e['WIFI_PASSWORD'])}
"""
open(sys.argv[1], "w").write(y)
PY
  chmod 600 "$R/etc/netplan/50-wifi.yaml"
else
  warn "WIFI_SSID is empty: no Wi-Fi config (USB networking only). Set it in config.env and rebuild."
fi

# services
sed -i "/^\[Service\]/a Environment=SSH_USER=$PHONE_USER" "$R/etc/systemd/system/s20fe-ip-notify.service"
in_root systemctl enable systemd-networkd systemd-resolved systemd-timesyncd avahi-daemon \
  r8q-battery.service r8q-wifi.service r8q-usb-gadget.service s20fe-ip-notify.service \
  r8q-touch.service s20fe-screen.service s20fe-console.service s20fe-gpu.service >/dev/null 2>&1
in_root systemctl mask sleep.target suspend.target hibernate.target hybrid-sleep.target \
  suspend-then-hibernate.target >/dev/null 2>&1
mkdir -p "$R/var/log/journal"

# AMOLED: console off after SCREEN_OFF_MINUTES, on by touch / button (s20fe-screen)
cat > "$R/etc/s20fe/screen.conf" <<SCR
SCREEN_OFF_MINUTES=${SCREEN_OFF_MINUTES:-1}
SCREEN_ROTATE=${SCREEN_ROTATE:-1}
CONSOLE_FONT=${CONSOLE_FONT:-Uni2-TerminusBold24x12}
CONSOLE_FONT_DOUBLE=${CONSOLE_FONT_DOUBLE:-yes}
SCR

# swap file (created on first boot by s20fe-mkswap.service)
if [ "${SWAP_SIZE:-2G}" != 0 ]; then
  echo "SWAP_SIZE=${SWAP_SIZE:-2G}" > "$R/etc/s20fe/swap.conf"
  in_root systemctl enable swapfile.swap >/dev/null 2>&1
fi

# battery charge limit: initial values for the max77705_charger thresholds
# (changeable at runtime in /sys/class/power_supply/max77705-charger/)
CL=${CHARGE_LIMIT:-80}; [ "$CL" -ge 1 ] && [ "$CL" -le 100 ] || CL=100
CR=${CHARGE_RESUME:-$((CL - 5))}; [ "$CR" -lt "$CL" ] || CR=0
cat > "$R/etc/modprobe.d/s20fe-charge-limit.conf" <<MOD
# Stop charging at charge_end_threshold %, resume at charge_start_threshold %
# (set from CHARGE_LIMIT / CHARGE_RESUME in config.env). 100 = no limit.
options max77705_charger charge_end_threshold=$CL charge_start_threshold=$CR
MOD

# device settings and cloudupdate source
printf 'DTB_VARIANT=%s\nGPU=%s\n' "${DTB_VARIANT:-simpledrm}" "${GPU:-yes}" > "$R/etc/s20fe/device.conf"
echo "REPO=${CLOUDUPDATE_REPO:-andrewpushkin/s20fe-play}" > "$R/etc/s20fe/cloudupdate.conf"
# cloudupdate installs only releases signed with this key (ssh-keygen -Y verify)
SIGNPUB="$SRC/${RELEASE_SIGNING_PUBKEY:-keys/release-signing.pub}"
if [ -s "$SIGNPUB" ]; then
  printf 's20fe-release namespaces="s20fe-release" %s\n' "$(cut -d' ' -f1,2 "$SIGNPUB")" > "$R/etc/s20fe/release-signers"
else
  warn "no release signing key ($SIGNPUB): cloudupdate will refuse every release"
fi

# build stamp (lets `make update` / cloudupdate tell which build is running)
cat > "$R/etc/s20fe-release" <<REL
BUILD_DATE=$(date -u +%Y-%m-%dT%H:%M:%SZ)
BUILD_GIT=$(git -C "$SRC" describe --always --dirty 2>/dev/null || echo unknown)
REL

# first-boot identity + cleanup
: > "$R/etc/machine-id"
rm -f "$R/var/lib/dbus/machine-id"
in_root apt-get clean
rm -rf "$R/var/lib/apt/lists/"* "$R/tmp/"* "$R/root/.bash_history"

umount_chroot; trap - EXIT
log "packing rootfs"
tar -C "$R" --numeric-owner --xattrs --xattrs-include='*' --acls -cf - . | zstd -q -T0 -10 -f -o "$OUTD/rootfs-base.tar.zst"
rm -rf "$R"
chown "${HOST_UID:-0}:${HOST_GID:-0}" "$OUTD/rootfs-base.tar.zst"
log "base rootfs ready: work/out/rootfs-base.tar.zst ($(ls -sh "$OUTD/rootfs-base.tar.zst" | cut -d' ' -f1))"
