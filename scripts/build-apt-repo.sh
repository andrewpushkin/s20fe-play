#!/usr/bin/env bash
# Make a signed flat apt repository of the packages in work/out/debs:
#   build-apt-repo.sh DEBS_DIR OUT_DIR
# writes OUT_DIR/{Packages, Packages.gz, Release, InRelease, Release.gpg} and copies the
# .debs there. CI uploads all of it to the GitHub release; phones use the latest
# release as their apt source (/etc/apt/sources.list.d/s20fe.sources).
#
# Signs with the release signing key (the OpenSSH ed25519 key in $RELEASE_SIGNING_KEY,
# made into an OpenPGP key by ssh-to-openpgp.py, since apt only checks OpenPGP), and
# checks the result against keys/apt-signing.asc (the key phones trust). Without
# RELEASE_SIGNING_KEY it stops after Release (a local test repository).
# Needs dpkg-dev (dpkg-scanpackages), gpg and python3-cryptography: the builder image.
set -euo pipefail
IN=${1:?usage: build-apt-repo.sh DEBS_DIR OUT_DIR}; OUT=${2:?usage: build-apt-repo.sh DEBS_DIR OUT_DIR}
HERE="$(cd "$(dirname "$0")/.." && pwd)"
ls "$IN"/*.deb >/dev/null
mkdir -p "$OUT"
cp "$IN"/*.deb "$OUT/"
cd "$OUT"
# plain file names: the files are release assets, fetched from .../releases/latest/download/
dpkg-scanpackages --multiversion . 2>/dev/null | sed 's|^Filename: \./|Filename: |' > Packages
grep -q '^Package: ' Packages || { echo "no packages found" >&2; exit 1; }
gzip -9nkf Packages
{
  echo "Origin: s20fe-play"
  echo "Label: s20fe-play"
  echo "Suite: s20fe"
  echo "Codename: s20fe"
  echo "Date: $(LC_ALL=C date -Ru)"
  echo "Architectures: arm64 all"
  echo "Description: Galaxy S20 FE (r8q) packages for Ubuntu"
  echo "SHA256:"
  for f in Packages Packages.gz; do
    printf ' %s %s %s\n' "$(sha256sum "$f" | cut -d' ' -f1)" "$(stat -c%s "$f")" "$f"
  done
} > Release
[ -n "${RELEASE_SIGNING_KEY:-}" ] || { echo "RELEASE_SIGNING_KEY is not set: Release is not signed"; exit 0; }

G=$(mktemp -d); trap 'rm -rf "$G"' EXIT
export GNUPGHOME=$G/home; mkdir -m700 "$GNUPGHOME"
printf '%s\n' "$RELEASE_SIGNING_KEY" | python3 "$HERE/scripts/ssh-to-openpgp.py" --secret | gpg -q --batch --import
gpg -q --batch --yes --pinentry-mode loopback --passphrase '' --clearsign -o InRelease Release
gpg -q --batch --yes --pinentry-mode loopback --passphrase '' --armor --detach-sign -o Release.gpg Release
# must verify with the public key committed in the repository (= the one phones trust)
gpg --dearmor < "$HERE/keys/apt-signing.asc" > "$G/trusted.gpg"
gpgv -q --keyring "$G/trusted.gpg" InRelease >/dev/null 2>&1 || { echo "InRelease does not verify with keys/apt-signing.asc" >&2; exit 1; }
gpgv -q --keyring "$G/trusted.gpg" Release.gpg Release >/dev/null 2>&1 || { echo "Release.gpg does not verify with keys/apt-signing.asc" >&2; exit 1; }
echo "apt repository in $OUT, signed:"
grep -E '^(Package|Version):' Packages | paste - -
