#!/bin/sh
# Apply/remove the mihomo transparent-gateway rules (legacy iptables).
# nft redir/dnat modules are missing from the 6.2 pmOS kernel, but the
# legacy xt_REDIRECT/xt_MASQUERADE targets are available.
set -eu

IPT=${IPT:-/usr/bin/iptables-legacy}
CHAIN_PRE=MIHOMO_GW_PREROUTING
CHAIN_POST=MIHOMO_GW_POSTROUTING

add_jump() {
	table_chain=$1
	target_chain=$2
	if ! "$IPT" -t nat -C "$table_chain" -j "$target_chain" 2>/dev/null; then
		"$IPT" -t nat -A "$table_chain" -j "$target_chain"
	fi
}

up() {
	/usr/bin/sysctl -q -w net.ipv4.ip_forward=1
	/usr/bin/modprobe -a ip_tables iptable_nat iptable_filter \
		xt_REDIRECT xt_MASQUERADE xt_addrtype 2>/dev/null || true

	"$IPT" -t nat -N "$CHAIN_PRE" 2>/dev/null || true
	"$IPT" -t nat -N "$CHAIN_POST" 2>/dev/null || true
	"$IPT" -t nat -F "$CHAIN_PRE"
	"$IPT" -t nat -F "$CHAIN_POST"

	add_jump PREROUTING "$CHAIN_PRE"
	add_jump POSTROUTING "$CHAIN_POST"

	for iface in wlan0 usb0; do
		ip_route=$(/usr/bin/ip -4 route show dev "$iface" proto kernel scope link 2>/dev/null || true)
		net=$(printf '%s\n' "$ip_route" | awk 'NR == 1 { print $1 }')
		[ -n "$net" ] || continue
		# DNS goes to mihomo's DNS listener, including queries sent to the
		# phone's own address (systemd-resolved only listens on loopback).
		"$IPT" -t nat -A "$CHAIN_PRE" -i "$iface" -s "$net" -p udp --dport 53 \
			-j REDIRECT --to-ports 1053
		"$IPT" -t nat -A "$CHAIN_PRE" -i "$iface" -s "$net" -p tcp --dport 53 \
			-j REDIRECT --to-ports 1053
		# Other TCP from the LAN goes to mihomo's redir-port; traffic for
		# the phone's own services is excluded.
		"$IPT" -t nat -A "$CHAIN_PRE" -i "$iface" -s "$net" \
			-m addrtype ! --dst-type LOCAL -p tcp \
			-j REDIRECT --to-ports 9797
		"$IPT" -t nat -A "$CHAIN_POST" -o wlan0 -s "$net" -j MASQUERADE
	done
}

down() {
	"$IPT" -t nat -D PREROUTING -j "$CHAIN_PRE" 2>/dev/null || true
	"$IPT" -t nat -D POSTROUTING -j "$CHAIN_POST" 2>/dev/null || true
	"$IPT" -t nat -F "$CHAIN_PRE" 2>/dev/null || true
	"$IPT" -t nat -F "$CHAIN_POST" 2>/dev/null || true
	"$IPT" -t nat -X "$CHAIN_PRE" 2>/dev/null || true
	"$IPT" -t nat -X "$CHAIN_POST" 2>/dev/null || true
}

case "${1:-}" in
	up)
		up
		;;
	down)
		down
		;;
	*)
		echo "usage: $0 up|down" >&2
		exit 1
		;;
esac
