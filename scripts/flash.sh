#!/usr/bin/env bash
# Flash vbmeta (verification off) and the Mu-Silicium UEFI (BOOT) in download mode.
. "$(dirname "$0")/lib.sh"
for f in vbmeta.img Mu-r8q.img; do [ -f "$OUTD/$f" ] || die "missing work/out/$f (make build)"; done
log "waiting for the phone in DOWNLOAD mode (blue screen)"
for i in $(seq 90); do heimdall detect >/dev/null 2>&1 && break; sleep 2; done
heimdall detect >/dev/null 2>&1 || die "no download-mode device found"
log "reading the partition table (PIT)"
heimdall print-pit --no-reboot > "$WORK/pit.txt" 2>&1 || die "could not read PIT: $(tail -3 "$WORK/pit.txt")"
for part in BOOT VBMETA; do
  grep -q "Partition Name: $part\$" "$WORK/pit.txt" || die "partition $part not in PIT (see work/pit.txt)"
done
sleep 3   # heimdall needs a moment before the next session
log "flashing VBMETA + BOOT"
heimdall flash --resume --VBMETA "$OUTD/vbmeta.img" --BOOT "$OUTD/Mu-r8q.img"
log "done; the phone reboots into the Mu-Silicium UEFI"
