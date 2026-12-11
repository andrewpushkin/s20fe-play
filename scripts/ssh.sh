#!/usr/bin/env bash
# ssh to the phone: USB address if reachable, else the last known Wi-Fi address,
# else <hostname>.local. Runs on the host.
HERE="$(cd "$(dirname "$0")/.." && pwd)"
set -a; . "$HERE/config.env"; set +a
KEY="$HERE/work/ssh/id_ed25519"
OPTS=(-i "$KEY" -o StrictHostKeyChecking=accept-new -o UserKnownHostsFile="$HERE/work/ssh/known_hosts" -o ConnectTimeout=5)
TARGET="${PHONE_IP:-}"
if [ -z "$TARGET" ]; then
  if ping -c1 -W1 172.16.42.1 >/dev/null 2>&1; then TARGET=172.16.42.1
  elif [ -s "$HERE/work/phone-ip" ] && ping -c1 -W1 "$(cat "$HERE/work/phone-ip")" >/dev/null 2>&1; then TARGET=$(cat "$HERE/work/phone-ip")
  else TARGET="$PHONE_HOSTNAME.local"; fi
fi
# SSH_ARGS: extra ssh options, e.g. SSH_ARGS=-t for an interactive program
# shellcheck disable=SC2086
exec ssh "${OPTS[@]}" ${SSH_ARGS:-} "$PHONE_USER@$TARGET" "$@"
