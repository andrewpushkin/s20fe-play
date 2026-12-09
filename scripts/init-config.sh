#!/usr/bin/env bash
# Create/complete config.env with sensible generated defaults. Runs on the host.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
CFG="$HERE/config.env"
[ -f "$CFG" ] || cp "$HERE/config.env.example" "$CFG"
chmod 600 "$CFG"

setvar() {  # setvar NAME VALUE -- only fills it if currently empty
  local cur; cur="$(sed -n "s/^$1=\([^ #]*\).*/\1/p" "$CFG")"
  [ -n "$cur" ] && return 0
  if grep -q "^$1=" "$CFG"; then sed -i "s|^$1=[^#]*|$1=$2   |" "$CFG"; else echo "$1=$2" >> "$CFG"; fi
}
setvar PHONE_PASSWORD "$(openssl rand -base64 18 | tr -d '/+=' | cut -c1-16)"
tz="$(cat /etc/timezone 2>/dev/null || timedatectl show -p Timezone --value 2>/dev/null || true)"
[ -n "$tz" ] && sed -i "s|^TIMEZONE=Etc/UTC|TIMEZONE=$tz|" "$CFG"
setvar WIFI_MAC "$(printf '02:%02x:%02x:%02x:%02x:%02x' $((RANDOM%256)) $((RANDOM%256)) $((RANDOM%256)) $((RANDOM%256)) $((RANDOM%256)))"
if [ -z "$(sed -n 's/^SSH_AUTHORIZED_KEYS_FILE=\([^ #]*\).*/\1/p' "$CFG")" ]; then
  for k in "$HOME/.ssh/id_ed25519.pub" "$HOME/.ssh/id_rsa.pub"; do
    [ -f "$k" ] && { sed -i "s|^SSH_AUTHORIZED_KEYS_FILE=[^#]*|SSH_AUTHORIZED_KEYS_FILE=$k   |" "$CFG"; break; }
  done
fi
mkdir -p "$HERE/work/ssh"
[ -f "$HERE/work/ssh/id_ed25519" ] || ssh-keygen -q -t ed25519 -N '' -C "s20fe-admin" -f "$HERE/work/ssh/id_ed25519"
# sed above may leave trailing spaces before comments; normalise
sed -i 's/[[:space:]]*$//' "$CFG"
echo "[+] $CFG ready"
