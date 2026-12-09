#!/usr/bin/env bash
# A vbmeta image with verification disabled (flags=2), so Samsung's bootloader will
# start a non-Samsung image from BOOT once the bootloader is unlocked.
. "$(dirname "$0")/lib.sh"
avbtool make_vbmeta_image --flags 2 --padding_size 4096 --output "$OUTD/vbmeta.img"
log "vbmeta ready: work/out/vbmeta.img"
