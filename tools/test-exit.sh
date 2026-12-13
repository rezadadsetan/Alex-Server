#!/bin/bash
# Run only in a disposable network namespace.
set -euo pipefail
[[ $(readlink /proc/self/ns/net) != "$(readlink /proc/1/ns/net)" ]]
d=$(mktemp -d)
trap 'rm -f "$d"/{routes,ssh-ports,wg-exit.conf,state,state.lock,state.pending}; rmdir "$d"' EXIT
sed -e "s|/run/rdnet-exit|$d/state|g;s|/etc/rdnet-egress|$d|g;s|/etc/wireguard|$d|g" tools/rdnet-exit >"$d/routes"
systemctl(){ [[ $1 != is-active ]]; }
resolvectl(){ :; }
export -f systemctl resolvectl
echo '22 9022' > "$d/ssh-ports"
ip link set lo up
for dev in uplink wg-exit; do
  ip link add "$dev" type dummy
  ip link set "$dev" up
done
ip addr add 192.0.2.10/24 dev uplink
ip addr add 10.1.1.2/32 dev wg-exit
ip route add default dev uplink
ip -6 addr add 2001:db8::1/64 dev uplink nodad
ip -6 route add default dev uplink
for mode in v4 dual; do
  echo "$mode" > "$d/wg-exit.conf"
  if [[ $mode == dual ]]; then echo '::/0' >> "$d/wg-exit.conf"; fi
  bash "$d/routes" up
  for port in 22 9022 443 2053; do
    ip route get 198.51.100.1 from 192.0.2.10 ipproto tcp sport "$port" dport 40000 | grep -qw uplink
  done
  ip route get 198.51.100.1 mark 51888 | grep -qw uplink
  ip route get 198.51.100.1 | grep -qw wg-exit
  if [[ $mode == dual ]]; then
    ip -6 route get 2001:db8:1::1 | grep -qw wg-exit
  else
    ! ip -6 route get 2001:db8:1::1 2>/dev/null || exit 1
  fi
  touch "$d/state.pending"
  bash "$d/routes" rollback
  bash "$d/routes" check
  ip route get 198.51.100.1 | grep -qw uplink
  echo "$mode SSH + rollback PASS"
done
