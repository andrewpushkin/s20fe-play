#!/usr/bin/env bash
# Show which phone USB devices are visible on Windows and attached to WSL.
"/mnt/c/Program Files/usbipd-win/usbipd.exe" list 2>/dev/null | tr -d '\r' | sed -n '1,/^$/p'
echo "--- attached to WSL:"
for d in /sys/bus/usb/devices/*; do
  [ -f "$d/idVendor" ] || continue
  printf '%s:%s  %s %s\n' "$(cat $d/idVendor)" "$(cat $d/idProduct)" "$(cat $d/manufacturer 2>/dev/null)" "$(cat $d/product 2>/dev/null)"
done | grep -v ':0002\|:0003' || true
