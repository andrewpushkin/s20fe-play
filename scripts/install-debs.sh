#!/usr/bin/env bash
# Install this checkout's packages on the running phone over ssh, without waiting for CI:
#   install-debs.sh [DEB...]     default: every package in work/out/debs
# apt installs their dependencies from Ubuntu. s20fe-kernel puts the new kernel on the
# boot partition (the old one stays as *.bak); it starts after a reboot.
# Runs on the host.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
set -a; . "$HERE/config.env"; set +a
[ $# -gt 0 ] || set -- "$HERE"/work/out/debs/*.deb
for f; do [ -s "$f" ] || { echo "no package $f: run make debs first" >&2; exit 1; }; done
PW="${SUDO_PASSWORD:-$PHONE_PASSWORD}"
S() { "$HERE/scripts/ssh.sh" "$@"; }
S 'rm -rf ~/.s20fe-debs && mkdir -p ~/.s20fe-debs'
for f; do
  echo "[*] uploading $(basename "$f") ($(du -h "$f" | cut -f1))"
  S "cat > ~/.s20fe-debs/$(basename "$f")" < "$f"
done
# $HOME is expanded before sudo (whose ~ is root's)
printf '%s\n' "$PW" | S "sudo -k -S -p '' sh -euc \"apt-get install -y --allow-downgrades \$HOME/.s20fe-debs/*.deb\""
S 'rm -rf ~/.s20fe-debs'
echo "[+] installed: $(for f; do basename "$f"; done | tr '\n' ' ')"
