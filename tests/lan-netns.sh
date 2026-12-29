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

# What is sent to everybody on the LAN (a broadcast address, a multicast group) is addressed to the machine too, and
# is looked at like what is sent to its own address. What the network itself needs comes through for every device:
# neighbour discovery, DHCP, and the pair's VRRP.
udp='import socket, sys
# serve PORT: answers every datagram to its sender | ask HOST PORT FROM: one datagram, then a second to whoever answered
if sys.argv[1] == "serve":
    s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0); s.bind(("::", int(sys.argv[2])))
    while True:
        d, a = s.recvfrom(100); s.sendto(b"re:" + d, a)
host, port, frm = sys.argv[2], int(sys.argv[3]), sys.argv[4]
fam = socket.AF_INET6 if ":" in host else socket.AF_INET
s = socket.socket(fam, socket.SOCK_DGRAM); s.settimeout(1.5)
if fam == socket.AF_INET:
    s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1); s.bind((frm, 0)); to = (host, port)
else:
    idx = socket.if_nametoindex("eth0"); s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_MULTICAST_IF, idx); s.bind((frm, 0, 0, idx)); to = (host, port, 0, idx)
try:
    s.sendto(b"one", to); d, a = s.recvfrom(100)
    s.sendto(b"two", a); d, _ = s.recvfrom(100)
except OSError:
    sys.exit(1)
sys.exit(0 if d == b"re:two" else 1)'
vrrp='import socket, sys
# hear: a datagram of protocol 112 to 224.0.0.18 arrives within 3 s | say FROM: sends one
if sys.argv[1] == "hear":
    s = socket.socket(socket.AF_INET, socket.SOCK_RAW, 112); s.settimeout(3)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, socket.inet_aton("224.0.0.18") + socket.inet_aton(sys.argv[2]))
    try: s.recvfrom(100)
    except OSError: sys.exit(1)
    sys.exit(0)
s = socket.socket(socket.AF_INET, socket.SOCK_RAW, 112); s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, socket.inet_aton(sys.argv[2]))
s.bind((sys.argv[2], 0)); s.sendto(b"advert", ("224.0.0.18", 0))'
python3 -c "$udp" serve 5000 &
sleep 0.4
dll=$("${D[@]}" ip -6 -o addr show dev eth0 scope link | awk '{sub(/\/.*/, "", $4); print $4; exit}')
talks() { "${D[@]}" python3 -c "$udp" ask "$@"; }       # HOST PORT FROM: the device gets an answer, and a second one directly
rules "192.168.20.0/24 all"
check "without a limit the device is answered at the group's broadcast address and at all nodes" eval 'talks 192.168.20.255 5000 192.168.20.5 && talks ff02::1 5000 "$dll"'
rules "192.168.20.0/24 none"
check "a group that may open nothing is not answered at its broadcast address" no talks 192.168.20.255 5000 192.168.20.5
check "nor at the address of every network (255.255.255.255)" no talks 255.255.255.255 5000 192.168.20.5
check "nor at all nodes over IPv6 (ff02::1)" no talks ff02::1 5000 "$dll"
check "nor at the machine's own addresses" eval '! talks 192.168.20.1 5000 192.168.20.5 && ! talks fd00:20::1 5000 fd00:20::5'
check "a device in no group is answered at its broadcast address, as before" talks 192.168.2.255 5000 192.168.2.50
check "neighbour discovery: the device finds the machine anew over IPv6" eval '"${D[@]}" ip -6 neigh flush dev eth0; "${D[@]}" ping -6 -q -c 1 -W 2 fd00:20::1 >/dev/null'
check "and the machine finds the device" eval 'ip -6 neigh flush dev lan; ping -6 -q -c 1 -W 2 fd00:20::5 >/dev/null'
python3 -c "$vrrp" hear 192.168.20.1 & hear=$!
sleep 0.4; "${D[@]}" python3 -c "$vrrp" say 192.168.20.5
check "the pair's VRRP from an address inside the group arrives" wait "$hear"
rules "192.168.20.0/24 udp:5000"
check "a group that may open the port is answered at its broadcast address" talks 192.168.20.255 5000 192.168.20.5
check "and over IPv6 at all nodes, as every group may open it" talks ff02::1 5000 "$dll"
# What the machine sends to everybody itself comes back to its own programs through the same hooks, with the LAN card as
# its interface and its own address, which is inside the group, as its source: that is no group's. A device that only
# claims the machine's address is not the machine.
own='import socket, struct, sys
# hear PORT WORD CARD: a datagram WORD arrives at PORT within 2 s, at a broadcast address or at mDNS'"'"'s groups on CARD
# say HOST PORT FROM CARD WORD: sends one, from the address FROM, through CARD
if sys.argv[1] == "hear":
    port, word, idx = int(sys.argv[2]), sys.argv[3].encode(), socket.if_nametoindex(sys.argv[4])
    s4 = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s4.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s4.bind(("", port))
    s4.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP, struct.pack("4s4si", socket.inet_aton("224.0.0.251"), socket.inet_aton("0.0.0.0"), idx))
    s6 = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); s6.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 1); s6.bind(("::", port))
    s6.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_JOIN_GROUP, socket.inet_pton(socket.AF_INET6, "ff02::fb") + struct.pack("@I", idx))
    import select, time
    end = time.time() + 2
    while time.time() < end:
        for s in select.select([s4, s6], [], [], 0.2)[0]:
            if s.recvfrom(100)[0] == word: sys.exit(0)
    sys.exit(1)
host, port, frm, idx, word = sys.argv[2], int(sys.argv[3]), sys.argv[4], socket.if_nametoindex(sys.argv[5]), sys.argv[6].encode()
if ":" in host:
    s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_MULTICAST_IF, idx)
    s.bind((frm, 0, 0, idx)); s.sendto(word, (host, port, 0, idx))
else:
    s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    s.setsockopt(socket.IPPROTO_IP, socket.IP_MULTICAST_IF, struct.pack("4s4si", socket.inet_aton("0.0.0.0"), socket.inet_aton(frm), idx))
    s.bind((frm, 0)); s.sendto(word, (host, port))'
hears() {       # WORD COMMAND...: a program on the machine that listens at port 5353 gets the datagram WORD the command sends
    local h; python3 -c "$own" hear 5353 "$1" lan & h=$!; sleep 0.4; "${@:2}" || true; wait "$h"
}
says() { python3 -c "$own" say "$@"; }                  # HOST PORT FROM CARD WORD: the machine sends it
claims() { "${D[@]}" python3 -c "$own" say "$@"; }      # the device sends it
nft delete table inet kiwi_lan
"${D[@]}" ip addr add 192.168.20.1/24 dev eth0; "${D[@]}" ip -6 addr add "$ll/64" dev eth0 nodad; sleep 0.3      # (the device takes the machine's addresses too)
check "without the table the kernel refuses an IPv4 datagram that claims the machine's address, and takes one over IPv6" eval '! hears a1 claims 192.168.20.255 5353 192.168.20.1 eth0 a1 && hears a2 claims ff02::fb 5353 "$ll" eth0 a2'
rules "192.168.20.0/24 none"
check "the machine hears its own broadcast, from its address inside the group" hears b1 says 192.168.20.255 5353 192.168.20.1 lan b1
check "and what it sends to a multicast group itself (mDNS)" hears b2 says 224.0.0.251 5353 192.168.20.1 lan b2
check "and over IPv6" hears b3 says ff02::fb 5353 "$ll" lan b3
check "a device that claims the machine's IPv4 address is not heard" no hears b4 claims 192.168.20.255 5353 192.168.20.1 eth0 b4
check "nor one that claims its IPv6 address" no hears b5 claims ff02::fb 5353 "$ll" eth0 b5
check "neighbour discovery still works, also for an address somebody else claims" eval '"${D[@]}" ip -6 neigh flush dev eth0; "${D[@]}" ping -6 -q -c 1 -W 2 -I fd00:20::5 fd00:20::1 >/dev/null'
"${D[@]}" ip addr del 192.168.20.1/24 dev eth0; "${D[@]}" ip -6 addr del "$ll/64" dev eth0

# A machine that forwards IPv6 has one more address in each of its subnets: the subnet's router address (PREFIX::, an
# anycast address). What is sent there is addressed to the machine, and looked at like what is sent to its own address.
if echo 1 > /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null && grep -q '^[0-9]* *lan *fd000020000000000000000000000000 ' /proc/net/anycast6; then
    rules "192.168.20.0/24 all"
    check "the machine forwards IPv6: without a limit it answers at its subnet's router address (fd00:20::)" talks fd00:20:: 5000 fd00:20::5
    "${D[@]}" ip -6 addr add fd00:20::1/64 dev eth0 nodad; sleep 0.3
    check "and hears a device that claims the machine's address" hears c1 claims fd00:20:: 5353 fd00:20::1 eth0 c1
    rules "192.168.20.0/24 none"
    check "a group that may open nothing is not answered there" no talks fd00:20:: 5000 fd00:20::5
    check "nor heard when it claims the machine's address" no hears c2 claims fd00:20:: 5353 fd00:20::1 eth0 c2
else
    echo "LEFT OUT the subnet's router address (IPv6 forwarding cannot be turned on in this namespace)"
fi
# Two stack networks. A VPN or a linked site enters through a container on podman1,
# keeping its own source address. The second bridge has a custom name.
echo 1 > /proc/sys/net/ipv4/ip_forward
for n in 1 2; do
    unshare -n sleep 600 & peer=$!
    for _ in $(seq 50); do [[ $(readlink "/proc/$peer/ns/net") != "$(readlink /proc/self/ns/net)" ]] && break; sleep 0.1; done
    card=podman1
    if [[ $n == 2 ]]; then card=stack2; fi
    C=(nsenter -t "$peer" -n)
    ip link add "$card" type veth peer name eth0 netns "$peer"
    ip addr add "172.20.$n.1/24" dev "$card"; ip link set "$card" up
    "${C[@]}" ip addr add "172.20.$n.2/24" dev eth0; "${C[@]}" ip link set eth0 up
    "${C[@]}" ip route add default via "172.20.$n.1"
    if [[ $n == 1 ]]; then first=$peer; fi
done
"${D[@]}" ip route add 172.20.0.0/16 via 192.168.20.1
"${C[@]}" ip addr add 10.8.0.4/32 dev eth0
ip route add 10.8.0.4 via 172.20.2.2
for source in 10.9.0.4 192.168.88.5; do
    nsenter -t "$first" -n ip addr add "$source/32" dev eth0
    ip route add "$source" via 172.20.1.2
done
routed() { "${D[@]}" ping -q -c 1 -W 1 -I 192.168.20.5 "$1" >/dev/null; }
check "before limiting the group both bridges are reachable" eval 'routed 172.20.1.2 && routed 172.20.2.2'
# shellcheck disable=SC1090,SC2034
( . "$lib"; KS_STACK_RUNTIME=podman KS_STACK_MESH_SUBNET=10.8.0.0/16 KS_STACK_LAN_RULES=("0.0.0.0/0 tcp:443")
  ks_stack_subnets() { printf '%s\n' 172.20.1.0/24 172.20.2.0/24; }
  ks_lan_nft ) | nft -f -
for n in 1 2; do check "a limited group cannot route directly to stack $n" no routed "172.20.$n.2"; done
reaches() { nsenter -t "$1" -n ping -q -c 1 -W 1 -I "$2" "$3" >/dev/null; }
for source in 10.9.0.4 192.168.88.5 172.20.1.2; do
    check "$source through the stack bridge reaches the second subnet" reaches "$first" "$source" 172.20.2.2
done
check "a container on the second subnet reaches the first" reaches "$peer" 172.20.2.2 172.20.1.2
check "the VPN mesh reaches the first subnet" reaches "$peer" 10.8.0.4 172.20.1.2
# a published port: the device's connection has DNAT's bit and others set by the time it is forwarded
"${C[@]}" python3 -c "$listen" 8080 &
nft -f - <<'EOF'
table ip published {
    chain pre { type nat hook prerouting priority -100; fib daddr type local tcp dport { 443, 8444 } dnat to 172.20.2.2:8080; }
}
EOF
for _ in $(seq 30); do python3 -c "$probe" 172.20.2.2 8080 && break; sleep 0.1; done
check "a limited group opens the published port it may use" device 192.168.20.1 443 192.168.20.5
check "and no other published port" no device 192.168.20.1 8444 192.168.20.5
check "nor the container behind it" no device 172.20.2.2 8080 192.168.20.5
nft delete table ip published
check "a limited device answers a container's TCP connection" "${C[@]}" python3 -c "$probe" 192.168.20.5 8000
echo "$fails wrong"
[[ $fails == 0 ]]
