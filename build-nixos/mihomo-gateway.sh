#!/bin/sh
# Apply/remove the mihomo transparent-gateway rules (legacy iptables).
# The NixOS kernel keeps iptables-legacy support; use xt_REDIRECT and
# xt_MASQUERADE instead of nftables redir/dnat.
set -eu

IPT=${IPT:-iptables-legacy}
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
	sysctl -q -w net.ipv4.ip_forward=1
	modprobe -a ip_tables iptable_nat iptable_filter \
		xt_REDIRECT xt_MASQUERADE xt_addrtype 2>/dev/null || true

	"$IPT" -t nat -N "$CHAIN_PRE" 2>/dev/null || true
	"$IPT" -t nat -N "$CHAIN_POST" 2>/dev/null || true
	"$IPT" -t nat -F "$CHAIN_PRE"
	"$IPT" -t nat -F "$CHAIN_POST"

	add_jump PREROUTING "$CHAIN_PRE"
	add_jump POSTROUTING "$CHAIN_POST"

	lan_ifaces=""
	wan_ifaces=""
	for path in /sys/class/net/usb0 /sys/class/net/wlan*; do
		[ -e "$path" ] || continue
		iface=${path##*/}
		lan_ifaces="$lan_ifaces $iface"
		case "$iface" in
			wlan*) wan_ifaces="$wan_ifaces $iface" ;;
		esac
	done

	for iface in $lan_ifaces; do
		# DNS goes to mihomo's DNS listener on port 53, including queries sent
		# to the phone's own address.
		"$IPT" -t nat -A "$CHAIN_PRE" -i "$iface" -p udp --dport 53 \
			-j REDIRECT --to-ports 53
		"$IPT" -t nat -A "$CHAIN_PRE" -i "$iface" -p tcp --dport 53 \
			-j REDIRECT --to-ports 53
		# Other TCP from the LAN goes to mihomo's redir-port; traffic for
		# the phone's own services is excluded.
		"$IPT" -t nat -A "$CHAIN_PRE" -i "$iface" \
			-m addrtype ! --dst-type LOCAL -p tcp \
			-j REDIRECT --to-ports 9797
	done
	for wan in $wan_ifaces; do
		"$IPT" -t nat -A "$CHAIN_POST" -o "$wan" -j MASQUERADE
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
