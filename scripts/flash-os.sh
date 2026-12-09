#!/usr/bin/env bash
# Write the ESP (CACHE) and Ubuntu (USERDATA) in download mode. ERASES userdata.
. "$(dirname "$0")/lib.sh"
for f in esp.simg userdata.simg; do [ -f "$OUTD/$f" ] || die "missing work/out/$f (make images)"; done
log "waiting for the phone in DOWNLOAD mode"
for i in $(seq 90); do heimdall detect >/dev/null 2>&1 && break; sleep 2; done
heimdall detect >/dev/null 2>&1 || die "no download-mode device found"
log "flashing CACHE (ESP + kernel) and USERDATA (Ubuntu)"
# By PIT identifier: the bootloader reports the name as CACHE or cache depending on its
# state, and heimdall matches names case-sensitively. 32 = cache (600 MiB @ block
# 2932992), 36 = USERDATA (rest of the UFS), checked against the r8q PIT.
heimdall flash --32 "$OUTD/esp.simg" --36 "$OUTD/userdata.simg"
log "done; the phone reboots: UEFI -> kernel -> Ubuntu"
