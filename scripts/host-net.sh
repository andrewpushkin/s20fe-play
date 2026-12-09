#!/usr/bin/env bash
# Give WSL the PC side of the phone's USB network (phone 172.16.42.1, PC 172.16.42.14).
# With "tether": also NAT the phone's traffic out through WSL (internet over USB).
# Runs in the builder container: --privileged --net=host.
. "$(dirname "$0")/lib.sh"
modprobe cdc_ncm 2>/dev/null || true
log "waiting for the phone's USB network interface"
DEV=""
for i in $(seq 90); do
  for n in /sys/class/net/*; do
    d=$(basename "$(readlink -f "$n/device/driver" 2>/dev/null)")
    case "$d" in cdc_ncm|cdc_ether) DEV=$(basename "$n");; esac
  done
  [ -n "$DEV" ] && break; sleep 2
done
[ -n "$DEV" ] || die "no USB network interface. Is Ubuntu booted and the USB bridge running?"
ip addr replace 172.16.42.14/24 dev "$DEV"
ip link set "$DEV" up
log "$DEV = 172.16.42.14/24"
for i in $(seq 30); do ping -c1 -W1 172.16.42.1 >/dev/null 2>&1 && break; sleep 1; done
ping -c1 -W1 172.16.42.1 >/dev/null 2>&1 && log "phone answers at 172.16.42.1" || warn "phone not answering yet"
if [ "${1:-}" = tether ]; then
  UP=$(ip route get 1.1.1.1 | grep -oP 'dev \K\S+')
  sysctl -qw net.ipv4.ip_forward=1
  iptables -t nat -C POSTROUTING -s 172.16.42.0/24 -o "$UP" -j MASQUERADE 2>/dev/null || iptables -t nat -A POSTROUTING -s 172.16.42.0/24 -o "$UP" -j MASQUERADE
  iptables -C FORWARD -i "$DEV" -o "$UP" -j ACCEPT 2>/dev/null || iptables -I FORWARD -i "$DEV" -o "$UP" -j ACCEPT
  iptables -C FORWARD -i "$UP" -o "$DEV" -m state --state RELATED,ESTABLISHED -j ACCEPT 2>/dev/null || iptables -I FORWARD -i "$UP" -o "$DEV" -m state --state RELATED,ESTABLISHED -j ACCEPT
  log "NAT: phone internet via $UP"
fi
