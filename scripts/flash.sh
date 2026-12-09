#!/usr/bin/env bash
# Flash vbmeta (verification off) and the Mu-Silicium UEFI (BOOT) in download mode.
. "$(dirname "$0")/lib.sh"
for f in vbmeta.img Mu-r8q.img; do [ -f "$OUTD/$f" ] || die "missing work/out/$f (make build)"; done
log "waiting for the phone in DOWNLOAD mode (blue screen)"
for i in $(seq 90); do heimdall detect >/dev/null 2>&1 && break; sleep 2; done
heimdall detect >/dev/null 2>&1 || die "no download-mode device found"
# One session only: after a --no-reboot session (e.g. print-pit) Samsung's download
# mode refuses new sessions until it is restarted. heimdall flash checks the partition
# names against the phone's PIT itself.
log "flashing VBMETA + BOOT"
heimdall flash --VBMETA "$OUTD/vbmeta.img" --BOOT "$OUTD/Mu-r8q.img"
log "done; the phone reboots into the Mu-Silicium UEFI"
