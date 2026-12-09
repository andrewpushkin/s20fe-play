#!/usr/bin/env bash
# Start the elevated Windows usbipd bridge (one UAC prompt) that keeps the phone
# attached to WSL in every mode. Runs on the WSL host, not in Docker.
set -euo pipefail
HERE="$(cd "$(dirname "$0")/.." && pwd)"
USBIPD="/mnt/c/Program Files/usbipd-win/usbipd.exe"
[ -x "$USBIPD" ] || { echo "!! usbipd-win not found. Install it on Windows: winget install usbipd"; exit 1; }
command -v powershell.exe >/dev/null || { echo "!! Windows interop not available (powershell.exe)"; exit 1; }

# Ports the phone is currently on (any Samsung device), so the helper also follows
# unknown USB IDs (e.g. the UEFI mass-storage device) on the same port.
BUSIDS="$("$USBIPD" list 2>/dev/null | tr -d '\r' | awk '$2 ~ /^(04e8|1d6b):/ {print $1}' | paste -sd, -)"

WINTEMP="$(cmd.exe /c 'echo %TEMP%' 2>/dev/null | tr -d '\r')"
DST="$(wslpath -u "$WINTEMP")/s20fe-usb-helper.ps1"
cp "$HERE/windows/usb-helper.ps1" "$DST"
WINPS1="$(wslpath -w "$DST")"

echo "[*] Starting the USB bridge on Windows (approve the UAC prompt). Phone ports: ${BUSIDS:-none yet}"
powershell.exe -NoProfile -Command \
  "Start-Process powershell -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File','\"$WINPS1\"','-Distro','$WSL_DISTRO_NAME','-BusIds','$BUSIDS'"
