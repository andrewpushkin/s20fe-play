#!/usr/bin/env bash
# Build the Mu-Silicium UEFI for r8q (sitsirK's r8q branch: SD-card support and the
# display-fix device tree already embedded). Output: work/out/Mu-r8q.img, which is
# flashed to the BOOT partition. Runs in the builder container as the invoking user.
. "$(dirname "$0")/lib.sh"

if [ ! -d "$MUSIL/.git" ]; then
  log "cloning Mu-Silicium (r8q branch, ~5 GB with submodules)"
  git clone -q -b r8q "$MUSIL_REPO" "$MUSIL"
fi
if [ "$(git -C "$MUSIL" rev-parse HEAD)" != "$MUSIL_COMMIT" ]; then
  git -C "$MUSIL" fetch -q origin
  git -C "$MUSIL" checkout -q "$MUSIL_COMMIT"
fi
log "updating submodules"
git -C "$MUSIL" submodule update --init --recursive --jobs 8 -q

log "building UEFI (python3 build_uefi.py -d r8q)"
cd "$MUSIL"
rm -f Mu-r8q.img
# build_uefi.py skips stuart setup/update whenever Build/ exists; after a failed
# first attempt that leaves the dependencies missing, so start clean until one succeeds.
[ -f .s20fe-env-ok ] || rm -rf Build
python3 build_uefi.py -d r8q
[ -f Mu-r8q.img ] || die "build finished but Mu-r8q.img is missing"
cp Mu-r8q.img "$OUTD/Mu-r8q.img"
touch .s20fe-env-ok
log "UEFI ready: work/out/Mu-r8q.img ($(ls -sh "$OUTD/Mu-r8q.img" | cut -d' ' -f1))"
