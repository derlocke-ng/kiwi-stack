#!/usr/bin/env bash
# The groups of the home network on this kernel: the table ks_lan_nft makes, loaded in a network
# namespace that stands for the machine, and a device beside it that tries the machine's ports over
# IPv4 and IPv6. To run as the root of a network namespace of its own; tests/check.sh does that
# where it can:
#   unshare -rn bash tests/lan-netns.sh        (or: sudo unshare -n bash tests/lan-netns.sh)
# KS_LIB: another lib.sh to try. Needs ip, nft, nsenter, ping and python3.
set -euo pipefail
cd "$(dirname "$0")/.."
lib=${KS_LIB:-$PWD/lib.sh}
fails=0
check() { local what=$1; shift; if "$@"; then echo "PASS $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }
no() { ! "$@"; }

# the device: a namespace of its own on the machine's LAN card, with an address in the group
# 192.168.20.0/24, one in no group (192.168.2.50) and an IPv6 address
unshare -n sleep 600 & dev=$!
trap 'kill $(jobs -p) 2>/dev/null || true' EXIT
for _ in $(seq 50); do [[ $(readlink "/proc/$dev/ns/net") != "$(readlink /proc/self/ns/net)" ]] && break; sleep 0.1; done
D=(nsenter -t "$dev" -n)
ip link set lo up; "${D[@]}" ip link set lo up
ip link add lan type veth peer name eth0 netns "$dev"
for a in 192.168.20.1/24 192.168.2.30/24; do ip addr add "$a" dev lan; done
ip addr add fd00:20::1/64 dev lan nodad; ip link set lan up
for a in 192.168.20.5/24 192.168.2.50/24; do "${D[@]}" ip addr add "$a" dev eth0; done
"${D[@]}" ip addr add fd00:20::5/64 dev eth0 nodad; "${D[@]}" ip link set eth0 up
for _ in $(seq 50); do        # the link-local addresses, once the kernel has checked them
    [[ -z $(ip -6 addr show dev lan tentative; "${D[@]}" ip -6 addr show dev eth0 tentative) && -n $(ip -6 -o addr show dev lan scope link) ]] && break; sleep 0.1
done
ll=$(ip -6 -o addr show dev lan scope link | awk '{sub(/\/.*/, "", $4); print $4; exit}')

listen='import socket, sys, threading, time
def tcp(port):
    s = socket.socket(socket.AF_INET6); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0); s.bind(("::", port)); s.listen(8)
    while True:
        c, _ = s.accept(); c.sendall(b"ok"); c.close()
for p in sys.argv[1:]: threading.Thread(target=tcp, args=(int(p),), daemon=True).start()
time.sleep(600)'
python3 -c "$listen" 22 443 & "${D[@]}" python3 -c "$listen" 8000 &
probe='import socket, sys
try:
    s = socket.create_connection((sys.argv[1], int(sys.argv[2])), 2, source_address=(sys.argv[3], 0) if len(sys.argv) > 3 else None)
    sys.exit(0 if s.recv(8) == b"ok" else 1)
except OSError: sys.exit(1)'
here() { python3 -c "$probe" "$@"; }                    # HOST PORT [FROM]: the machine itself opens it
device() { "${D[@]}" python3 -c "$probe" "$@"; }         # the device opens it
# shellcheck disable=SC1090,SC2034     # (the library under test; its function reads the rules)
rules() { ( . "$lib"; KS_STACK_LAN_RULES=("$@"); ks_lan_nft ) | nft -f -; }
for _ in $(seq 30); do here ::1 22 && device ::1 8000 && break; sleep 0.1; done

check "without the table the device opens 22 over IPv4 and IPv6" eval 'device 192.168.20.1 22 192.168.20.5 && device fd00:20::1 22 && device "$ll%eth0" 22'
rules "192.168.20.0/24 none"
check "a group that may open nothing: its device does not open 22 over IPv4" no device 192.168.20.1 22 192.168.20.5
check "nor over IPv6, at the machine's address" no device fd00:20::1 22
check "nor at the machine's link-local address" no device "$ll%eth0" 22
check "a device in no group opens 22 over IPv4, as before" device 192.168.2.30 22 192.168.2.50
check "ping over IPv6 is answered" eval '"${D[@]}" ping -6 -q -c 1 -W 2 fd00:20::1 >/dev/null'
check "what the machine itself opens over IPv6 is answered" here fd00:20::5 8000
check "the machine reaches itself at ::1" here ::1 22
check "and at its own address in the group's range" here 192.168.20.1 22
rules "192.168.20.0/24 tcp:443,tcp:80" "192.168.30.0/24 tcp:443,udp:5000"
check "443, which every group may open, opens over IPv6" device fd00:20::1 443
check "22, which no group may open, does not" no device fd00:20::1 22
check "over IPv4 the group opens 443 and not 22, as before" eval 'device 192.168.20.1 443 192.168.20.5 && ! device 192.168.20.1 22 192.168.20.5'
rules "192.168.20.0/24 tcp:443" "192.168.30.0/24 none"
check "one group may open nothing: nothing opens over IPv6" no device fd00:20::1 443
rules "192.168.20.0/24 all"
check "every group may open everything: IPv6 is not looked at" device fd00:20::1 22
echo "$fails wrong"
[[ $fails == 0 ]]
