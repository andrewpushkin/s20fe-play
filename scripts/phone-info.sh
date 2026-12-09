#!/usr/bin/env bash
# Read model / bootloader / AVB state from Android over adb and say what to do next.
. "$(dirname "$0")/lib.sh"
export HOME=$WORK/.adb; mkdir -p "$HOME"
adb start-server >/dev/null 2>&1 || true
log "waiting for the phone over adb (accept 'Allow USB debugging?' on the phone)"
timeout 120 adb wait-for-device || die "no adb device. Is the USB bridge running (make usb) and USB debugging on?"
for i in $(seq 60); do adb get-state 2>/dev/null | grep -q device && break; sleep 2; done
p() { adb shell getprop "$1" 2>/dev/null | tr -d '\r'; }
MODEL=$(p ro.product.model); DEVICE=$(p ro.product.device)
LOCKED=$(p ro.boot.flash.locked); VB=$(p ro.boot.verifiedbootstate)
OEM=$(p sys.oem_unlock_allowed); BL=$(p ro.bootloader)
cat <<INFO
  model             $MODEL
  device            $DEVICE
  bootloader        $BL
  android           $(p ro.build.version.release) ($(p ro.build.PDA))
  flash.locked      ${LOCKED:-?}      (0 = unlocked)
  verifiedboot      ${VB:-?}   (orange = unlocked)
  oem_unlock_allowed ${OEM:-?}     (1 = "OEM unlocking" toggle is on)
  warranty_bit      $(p ro.boot.warranty_bit)
  KG/RMM state      $(p ro.boot.kg_state)$(p ro.boot.kg)
INFO
[ "$DEVICE" = r8q ] || die "this is not an r8q (Galaxy S20 FE Snapdragon). Exynos (r8s) is not supported."
case "$MODEL" in SM-G781U*|SM-G781V*|SM-G781W*) die "$MODEL (US/Canada) has a permanently locked bootloader." ;; esac
if [ "$LOCKED" = 0 ] || [ "$VB" = orange ]; then
  log "bootloader is UNLOCKED. Next: make flash"
else
  warn "bootloader is LOCKED. Unlocking wipes the phone (it is wiped anyway)."
  echo "STATE=locked"
fi
