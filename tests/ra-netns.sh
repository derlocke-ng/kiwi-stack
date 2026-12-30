#!/usr/bin/env bash
# Router advertisements on this kernel: the table ks_firewall_ra loads, in a network namespace that
# stands for the machine, and a second namespace on its LAN card that advertises itself as an IPv6
# router. To run as the root of a network namespace of its own; tests/check.sh does that where it can:
#   unshare -rn bash tests/ra-netns.sh        (or: sudo unshare -n bash tests/ra-netns.sh)
# KS_LIB: another lib.sh to try. Needs ip, nft, nsenter, ping and python3.
set -euo pipefail
if [[ /proc/self/ns/net -ef /proc/1/ns/net ]]; then
    echo "Run this test in its own network namespace. Use unshare -rn bash tests/ra-netns.sh." >&2
    exit 1
fi
cd "$(dirname "$0")/.."
lib=${KS_LIB:-$PWD/lib.sh}
tmp=$(mktemp -d)
fails=0
check() { local what=$1; shift; if "$@"; then echo "PASS $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }
no() { ! "$@"; }

unshare -n sleep 600 & other=$!
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$tmp"' EXIT
for _ in $(seq 50); do [[ $(readlink "/proc/$other/ns/net") != "$(readlink /proc/self/ns/net)" ]] && break; sleep 0.1; done
O=(nsenter -t "$other" -n)
ip link set lo up; "${O[@]}" ip link set lo up
ip link add lan type veth peer name eth0 netns "$other"
ip link set lan up; "${O[@]}" ip link set eth0 up
settled() { # both ends have their link-local address
    local _
    for _ in $(seq 50); do
        [[ -z $(ip -6 addr show dev lan tentative; "${O[@]}" ip -6 addr show dev eth0 tentative) && -n $(ip -6 -o addr show dev lan scope link) \
            && -n $("${O[@]}" ip -6 -o addr show dev eth0 scope link) ]] && return 0
        sleep 0.1
    done
}
again() { ip link set lan down; ip link set lan up; settled; }      # the machine forgets what it learnt
advertise() { # MAC PREFIX: the other one says "I am the router, and this is the network's prefix", as MAC
    "${O[@]}" ip link set eth0 down; "${O[@]}" ip link set eth0 address "$1"; "${O[@]}" ip link set eth0 up; settled
    "${O[@]}" python3 - "$1" "$2" <<'P'
import socket, struct, sys
mac = bytes.fromhex(sys.argv[1].replace(":", "")); i = socket.if_nametoindex("eth0")
s = socket.socket(socket.AF_INET6, socket.SOCK_RAW, socket.IPPROTO_ICMPV6); s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_MULTICAST_HOPS, 255)
ra = struct.pack("!BBHBBHII", 134, 0, 0, 64, 0, 1800, 0, 0)
ra += struct.pack("!BBBBIII", 3, 4, 64, 0xC0, 3600, 1800, 0) + socket.inet_pton(socket.AF_INET6, sys.argv[2])
ra += struct.pack("!BB", 1, 1) + mac
for _ in range(3): s.sendto(ra, ("ff02::1", 0, 0, i))
P
    sleep 0.5
}
took() { [[ -n $(ip -6 route show default dev lan) && -n $(ip -6 -o addr show dev lan | grep -F " $1") ]]; }   # PREFIX: a route and an address from it
# shellcheck disable=SC1090,SC2034     # (the library under test; its functions read KS_STACK_RA)
rule() { ( . "$lib"; KS_RA_FILE=$tmp/ra.nft; KS_SYSTEMD_DIR=$tmp; ks_say() { :; }; ks_unit() { cat > "$tmp/$1"; }; ks_enable() { :; }; ks_disable() { :; }
           KS_STACK_RA=("$@"); ks_firewall_ra ); }
A=02:00:00:00:00:aa B=02:00:00:00:00:bb

settled
ll=$(ip -6 -o addr show dev lan scope link | awk '{sub(/\/.*/, "", $4); print $4; exit}')
advertise $A 2001:db8:a::
check "without the table the machine takes anybody's advertisement: a default route and an address" took 2001:db8:a:
rule
check "not set: no table, no unit, nothing kept (the default changes no machine)" eval '! nft list table inet kiwi_ra >/dev/null 2>&1 && [[ ! -e $tmp/ra.nft && ! -e $tmp/kiwi-ra.service ]]'
rule 02:00:00:00:00:a not-a-mac; again
advertise $A 2001:db8:a::
check "a list in which nothing is a MAC address loads nothing: the advertisement is taken" eval 'took 2001:db8:a: && ! nft list table inet kiwi_ra >/dev/null 2>&1'
rule none; again
advertise $A 2001:db8:a::
check "none: the table is loaded, and kept for the next start" eval 'nft list table inet kiwi_ra >/dev/null 2>&1 && grep -q "ExecStart=.* -f $tmp/ra.nft" "$tmp/kiwi-ra.service"'
check "the machine takes no advertisement" no took 2001:db8:a:
reached() { "${O[@]}" ping -6 -q -c 1 -W 2 "$ll%eth0" >/dev/null; }
check "its neighbour still reaches it over IPv6 (neighbour discovery, ping)" reached
before=$(stat -c %Y "$tmp/ra.nft"); sleep 1; rule none
untouched() { [[ $(stat -c %Y "$tmp/ra.nft") == "$before" ]]; }
check "the same again changes nothing" untouched
nft flush table inet kiwi_ra; rule none
check "emptied by someone: loaded again" eval 'nft list table inet kiwi_ra | grep -q "nd-router-advert drop"'
rule $A; again
advertise $B 2001:db8:b::
check "the network names a router: another one's advertisement is not taken" no took 2001:db8:b:
advertise $A 2001:db8:a::
check "the named router's is" took 2001:db8:a:
rule; again
advertise $B 2001:db8:b::
check "not set any more: the table and its unit are gone, every advertisement is taken" eval 'took 2001:db8:b: && ! nft list table inet kiwi_ra >/dev/null 2>&1 && [[ ! -e $tmp/ra.nft && ! -e $tmp/kiwi-ra.service ]]'
# Only inside this test namespace. Reproduce the forwarding write that both runtimes make.
# shellcheck disable=SC1090,SC2034
( . "$lib"; KS_RA_SYSCTL_DIR=$tmp; ks_keep_ra )
echo 1 > /proc/sys/net/ipv6/conf/all/forwarding
check "The host keeps its advertised default route when forwarding starts." took 2001:db8:b:
advertise $B 2001:db8:c::
check "The host still learns an address and route while forwarding." took 2001:db8:c:
echo "$fails wrong"
[[ $fails == 0 ]]
