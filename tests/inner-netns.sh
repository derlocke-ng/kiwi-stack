#!/usr/bin/env bash
# The stack's own network on this kernel: the table ks_inner_nft makes, loaded in a network namespace that stands for the machine, with
# containers on two stack networks and one of a person's own, a virtual machine, a device on the LAN that has routes to all of them, a
# bridge of a LAN that is called br-lan, a master on the VPN, and a server on the Internet behind a router with a smaller MTU.
# Each check runs without the table and with it, and says what it expects of both. To run as the root of a network namespace of its
# own; tests/check.sh does that where it can:
#   unshare -rn bash tests/inner-netns.sh        (or: sudo unshare -n bash tests/inner-netns.sh)
# KS_LIB: another lib.sh to try. Needs ip, nft, nsenter and python3.
set -euo pipefail
if [[ /proc/self/ns/net -ef /proc/1/ns/net ]]; then
    echo "Run this test in its own network namespace. Use unshare -rn bash tests/inner-netns.sh." >&2
    exit 1
fi
cd "$(dirname "$0")/.."
lib=${KS_LIB:-$PWD/lib.sh}
tmp=$(mktemp -d)
fails=0
check() { local what=$1; shift; if "$@"; then echo "PASS $what"; else echo "FAIL $what"; fails=$((fails + 1)); fi; }
no() { ! "$@"; }
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$tmp"' EXIT

declare -A AT=()
space() { # NAME...: a network namespace each
    local n
    for n in "$@"; do
        unshare -n sleep 900 & AT[$n]=$!
        for _ in $(seq 50); do [[ $(readlink "/proc/${AT[$n]}/ns/net") != "$(readlink /proc/self/ns/net)" ]] && break; sleep 0.1; done
        at "$n" ip link set lo up
    done
}
at() { nsenter -t "${AT[$1]}" -n "${@:2}"; }
addr() { local a; for a in "${@:2}"; do if [[ $a == *:* ]]; then ip addr add "$a" dev "$1" nodad; else ip addr add "$a" dev "$1"; fi; done; }     # CARD ADDRESS/BITS...
plug() { # NAME BRIDGE GATEWAY4 GATEWAY6 ADDRESS/BITS...: NAME's eth0 at a bridge of the machine
    local n=$1 to=$2 g4=$3 g6=$4
    ip link add "v-$n" type veth peer name eth0 netns "${AT[$n]}"
    ip link set "v-$n" master "$to" up; at "$n" ip link set eth0 up
    for a in "${@:5}"; do if [[ $a == *:* ]]; then at "$n" ip addr add "$a" dev eth0 nodad; else at "$n" ip addr add "$a" dev eth0; fi; done
    at "$n" ip route add default via "$g4"; at "$n" ip -6 route add default via "$g6"
}
bridge() { ip link add "$1" type bridge; addr "$@"; ip link set "$1" up; }       # NAME ADDRESS/BITS...

space device internet master web data other own docked named vm guest late anew
ip link set lo up
for s in net.ipv4.ip_forward net.ipv6.conf.all.forwarding; do echo 1 > "/proc/sys/${s//.//}"; done
# the machine's LAN card, the device on that LAN, which is also the router to the Internet
ip link add lan type veth peer name eth0 netns "${AT[device]}"
addr lan 192.168.20.1/24 fd00:20::1/64; ip link set lan up
ip route add default via 192.168.20.5; ip -6 route add default via fd00:20::5
at device ip addr add 192.168.20.5/24 dev eth0; at device ip addr add fd00:20::5/64 dev eth0 nodad; at device ip link set eth0 up
at device bash -c 'echo 1 > /proc/sys/net/ipv4/ip_forward; echo 1 > /proc/sys/net/ipv6/conf/all/forwarding'
at device ip link add wan type veth peer name eth0 netns "${AT[internet]}"
at device ip addr add 203.0.113.1/24 dev wan; at device ip addr add 2001:db8::1/64 dev wan nodad; at device ip link set wan mtu 1300 up
at internet ip addr add 203.0.113.9/24 dev eth0; at internet ip addr add 2001:db8::9/64 dev eth0 nodad; at internet ip link set eth0 up
at internet ip route add default via 203.0.113.1; at internet ip -6 route add default via 2001:db8::1
# two networks of the stack: one as podman names its bridge, one as Kiwi's compose file names it. One of a person's own, libvirt's, and a LAN's bridge
bridge podman1 172.20.1.1/24 fd00:10:0:ffff::1/64
bridge knet-node 172.20.2.1/24 fd00:10:0:fffe::1/64
bridge podman2 10.89.0.1/24 fd00:89::1/64
bridge br-0123456789ab 172.18.0.1/16 fd00:18::1/64
bridge apps0 10.89.1.1/24 fd00:91::1/64
bridge virbr0 192.168.122.1/24 fd00:122::1/64
bridge br-lan 192.168.30.1/24 fd00:30::1/64
plug web podman1 172.20.1.1 fd00:10:0:ffff::1 172.20.1.2/24 fd00:10:0:ffff::2/64
plug data podman1 172.20.1.1 fd00:10:0:ffff::1 172.20.1.3/24 fd00:10:0:ffff::3/64
plug other knet-node 172.20.2.1 fd00:10:0:fffe::1 172.20.2.2/24 fd00:10:0:fffe::2/64
plug own podman2 10.89.0.1 fd00:89::1 10.89.0.2/24 fd00:89::2/64
plug docked br-0123456789ab 172.18.0.1 fd00:18::1 172.18.0.2/16 fd00:18::2/64
plug named apps0 10.89.1.1 fd00:91::1 10.89.1.2/24 fd00:91::2/64
plug vm virbr0 192.168.122.1 fd00:122::1 192.168.122.5/24 fd00:122::5/64
plug guest br-lan 192.168.30.1 fd00:30::1 192.168.30.5/24 fd00:30::5/64
# the VPN: the machine's own address on the tunnel to a master. The master's VPN clients ask from addresses of the VPN and of a linked network
ip link add kiwi-mesh-a type veth peer name eth0 netns "${AT[master]}"
addr kiwi-mesh-a 10.8.1.2/32 fd00:10::1:2/128; ip link set kiwi-mesh-a up
at master ip addr add 10.8.0.1/32 dev eth0; at master ip addr add fd00:10::1/128 dev eth0 nodad; at master ip link set eth0 up
ip route add 10.8.0.0/16 dev kiwi-mesh-a; ip -6 route add fd00:10::/64 dev kiwi-mesh-a
at master ip route add default dev eth0; at master ip -6 route add default dev eth0
ip neigh add 10.8.0.1 lladdr "$(at master ip -br link show eth0 | awk '{print $3}')" dev kiwi-mesh-a
ip neigh add fd00:10::1 lladdr "$(at master ip -br link show eth0 | awk '{print $3}')" dev kiwi-mesh-a
for a in 10.8.1.2 172.20.1.2 172.20.1.3 fd00:10::1:2 fd00:10:0:ffff::2 fd00:10:0:ffff::3; do at master ip neigh add "$a" lladdr "$(ip -br link show kiwi-mesh-a | awk '{print $3}')" dev eth0; done
# a VPN server's container passes on a client's packets with the client's own address, over the stack's bridge
at web ip addr add 10.9.0.4/32 dev lo; ip route add 10.9.0.4 via 172.20.1.2
# the device's routes to all that is behind the machine
for a in 172.20.0.0/16 10.89.0.0/23 172.18.0.0/16 192.168.122.0/24 192.168.30.0/24 10.8.0.0/16; do at device ip route add "$a" via 192.168.20.1; done
for a in fd00:10:0:fffe::/63 fd00:89::/64 fd00:91::/64 fd00:18::/64 fd00:122::/64 fd00:30::/64 fd00:10::/64; do at device ip -6 route add "$a" via fd00:20::1; done

talk='import socket, sys, threading, time
def fam(h): return socket.AF_INET6 if ":" in h else socket.AF_INET
def serve(ports):
    def tcp(p):
        s = socket.socket(socket.AF_INET6); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0)
        s.bind(("::", p)); s.listen(16)
        while True: threading.Thread(target=one, args=s.accept()[:1], daemon=True).start()
    def one(c):
        # "big": 300 kB come back. "more": they are taken, and "all" is said. Anything else comes back as it is
        try:
            while True:
                d = c.recv(4)
                if not d: return
                if d == b"big ": c.sendall(b"x" * 300000)
                elif d == b"more":
                    n = 0
                    while n < 300000: n += len(c.recv(65536))
                    c.sendall(b"all ")
                else: c.sendall(d)
        except OSError: pass
    def udp(p):
        s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); s.setsockopt(socket.IPPROTO_IPV6, socket.IPV6_V6ONLY, 0); s.bind(("::", p))
        while True:
            d, a = s.recvfrom(100)
            if d.startswith(b"wait"): threading.Timer(float(d[4:]), s.sendto, (b"first", a)).start()
            else: s.sendto(d, a)
    for p in ports: threading.Thread(target=tcp, args=(p,), daemon=True).start()
    for p in (51820, 7000) if 8080 in ports else (): threading.Thread(target=udp, args=(p,), daemon=True).start()
    time.sleep(900)
def full(s, n):
    d = b""
    while len(d) < n:
        x = s.recv(65536)
        if not x: break
        d += x
    return len(d)
def main(what, *a):
    if what == "serve": return serve([int(p) for p in a])
    host, port = a[0], int(a[1]); s = socket.socket(fam(host), socket.SOCK_DGRAM if what == "udp" or what == "deny" else socket.SOCK_STREAM)
    if len(a) > 2 and what == "ask" and a[2]: s.bind((a[2], 0))
    s.settimeout(1.5 if what == "ask" else 4); s.connect((host, port))
    if what == "ask": s.sendall(b"ask "); return full(s, 4) == 4
    if what == "get": s.sendall(b"big "); return full(s, 300000) == 300000
    if what == "put": s.sendall(b"more" + b"x" * 300000); return s.recv(4) == b"all "
    if what == "deny":          # a port nobody listens at: the other side says so (ICMP), and the program hears it
        s.sendall(b"x"); time.sleep(0.5)
        try: s.sendall(b"x"); s.recv(1)
        except ConnectionRefusedError: return True
        return False
    # open and udp: what stays open, one line on stdin for each thing to do, one on stdout for how it went
    s.settimeout(2)
    for line in sys.stdin:
        line = line.strip()
        try:
            if line.startswith("wait"): s.settimeout(8); s.send(line.encode()); ok = s.recv(100) == b"first"; s.settimeout(2)
            else: s.send(line.encode()); ok = s.recv(100) == line.encode()
        except OSError: ok = False
        print("yes" if ok else "no", flush=True)
    return True
try: sys.exit(0 if main(*sys.argv[1:]) is not False else 1)
except OSError: sys.exit(1)'
say() { at "$1" python3 -c "$talk" "${@:2}"; }              # NAME ask|get|put|deny HOST PORT [FROM]
for n in web data other own docked named vm guest internet device late anew; do nsenter -t "${AT[$n]}" -n python3 -c "$talk" serve 8080 & done
python3 -c "$talk" serve 8022 &                            # (the machine's own, as SSH)
# what a neighbour can try with a container's address as its source: a first packet that makes the machine take its next one for an answer.
# forge udp|tcp CONTAINER PORT ME MACHINE MAC MYPORT: does the container's own port answer? (tcp: its SYN/ACK is enough.) forge self: as if the
# machine itself had asked the container. MACHINE 127.0.0.1: no forged source, a packet for that address on the LAN card.
# STEP=1: only the first packet, STEP=2: only what follows it. Each try has a port of its own: the kernel remembers a connection for a while
forge='import os, socket, struct, sys, time
step = os.environ.get("STEP", "12"); kind, box, port, me, machine, mac, mine = sys.argv[1], sys.argv[2], int(sys.argv[3]), sys.argv[4], sys.argv[5], bytes.fromhex(sys.argv[6].replace(":", "")), int(sys.argv[7])
v6 = ":" in box; fam = socket.AF_INET6 if v6 else socket.AF_INET
raw = socket.socket(socket.AF_PACKET, socket.SOCK_RAW, socket.htons(3)); raw.bind(("eth0", 0)); own = raw.getsockname()[4]
def ck(b):
    b += bytes(len(b) % 2); n = sum(struct.unpack(">%dH" % (len(b) // 2), b)); n = (n >> 16) + (n & 0xffff); return ~(n + (n >> 16)) & 0xffff
def frame(src, sport, dst, dport, data=b""):
    a, b = socket.inet_pton(fam, src), socket.inet_pton(fam, dst); n = 6 if kind == "tcp" else 17
    l = struct.pack(">HHIIBBHHH", sport, dport, 1, 0, 0x50, 2, 64000, 0, 0) if n == 6 else struct.pack(">HHHH", sport, dport, 8 + len(data), 0) + data
    c = ck(a + b + struct.pack(">IHBB", len(l), 0, 0, n) + l) or 0xffff; at = 16 if n == 6 else 6; l = l[:at] + struct.pack(">H", c) + l[at + 2:]
    if v6: ip = struct.pack(">IHBB", 0x60000000, len(l), n, 64) + a + b
    else:
        ip = struct.pack(">BBHHHBBH4s4s", 0x45, 0, 20 + len(l), 7, 0, 64, n, 0, a, b); ip = ip[:10] + struct.pack(">H", ck(ip)) + ip[12:]
    raw.send(mac + own + (b"\x86\xdd" if v6 else b"\x08\0") + ip + l)
if kind == "self":
    kind = "udp"
    if "1" in step: frame(box, port, machine, mine, b"zero"); time.sleep(0.3)
    if "2" in step: frame(machine, mine, box, port, b"self")
    sys.exit(0)
if machine != "127.0.0.1" and "1" in step: frame(box, port, me, mine, b"zero"); time.sleep(0.3)
if "2" not in step: sys.exit(0)
frame(me, mine, machine, port, b"ask ")
raw.settimeout(0.5); end = time.time() + 2
while time.time() < end:
    try: d = raw.recv(2000)
    except OSError: continue
    if d[6:12] != mac: continue
    l = d[54 if v6 else 34:]; n = d[20] if v6 else d[23]
    if len(l) < 12 or struct.unpack(">HH", l[:4]) != (port, mine): continue
    if kind == "udp" and n == 17 and l[8:12] == b"ask " or kind == "tcp" and n == 6 and l[13] & 0x12 == 0x12: sys.exit(0)
sys.exit(1)'
# (the device does not tell the machine that it asked for nothing)
at device nft -f - <<'N'
table inet quiet { chain out { type filter hook output priority 0; tcp sport 4400-4499 tcp flags & rst == rst drop; }; }
N
tries=0
forged() { at device python3 -c "$forge" "$1" "$2" "$3" "$4" "$5" "$(ip -br link show lan | awk '{print $3}')" "${6:-$((4400 + ++tries))}"; }        # udp|tcp CONTAINER PORT ME MACHINE [MYPORT]
listens() { # PORT: the next datagram at the machine itself is a container's "self"
    python3 -c 'import socket, sys
s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); s.bind(("::", int(sys.argv[1]))); s.settimeout(2)
try:
    while s.recv(100) != b"self": pass
except OSError: sys.exit(1)' "$1"
}
itself() { # CONTAINER ME MACHINE: the container answers the machine for something the machine never asked
    local h port=$((6000 + ++tries)); listens "$port" & h=$!
    sleep 0.4; forged self "$1" 7000 "$2" "$3" "$port"; wait "$h"
}
lands() { # CONTAINER ADDRESS: one datagram to a port of the container's own arrives there, whatever becomes of an answer
    local h port=$((7100 + ++tries)); at "$1" python3 -c 'import socket, sys
s = socket.socket(socket.AF_INET6, socket.SOCK_DGRAM); s.bind(("::", int(sys.argv[1]))); s.settimeout(1.5)
try: s.recv(9)
except OSError: sys.exit(1)' "$port" & h=$!
    sleep 0.4; at device python3 -c 'import socket, sys
s = socket.socket(socket.AF_INET6 if ":" in sys.argv[1] else socket.AF_INET, socket.SOCK_DGRAM); s.sendto(b"x", (sys.argv[1], int(sys.argv[2])))' "$2" "$port"
    wait "$h"
}
# the ports the stack publishes, as podman and docker do it: 443 and the VPN's 51820, over both families, on every address of the machine
publish() { # CONTAINER4 CONTAINER6
    nft -f - <<N
table inet published
delete table inet published
table inet published {
    chain pre { type nat hook prerouting priority dstnat; fib daddr type local jump ports; }
    chain out { type nat hook output priority dstnat; fib daddr type local jump ports; }
    chain ports {
        meta nfproto ipv4 tcp dport 443 dnat ip to 172.20.1.2:8080
        ip daddr 127.0.0.1 tcp dport 8081 dnat ip to 172.20.1.2:8080
        meta nfproto ipv6 tcp dport 443 dnat ip6 to [fd00:10:0:ffff::2]:8080
        meta nfproto ipv4 udp dport 51820 dnat ip to $1:51820
        meta nfproto ipv6 udp dport 51820 dnat ip6 to [$2]:51820
    }
    chain post { type nat hook postrouting priority srcnat
        ct status dnat ip saddr { 127.0.0.0/8, 172.20.0.0/16 } masquerade
        ct status dnat ip6 saddr { fd00:10:0:fffc::/64, fd00:10:0:fffe::/63 } masquerade
        ip saddr { 172.20.0.0/16, 10.89.0.0/23, 172.18.0.0/16 } ip daddr != { 172.16.0.0/12, 10.0.0.0/8 } masquerade
        ip6 saddr { fd00:10:0:fffc::/64, fd00:10:0:fffe::/63, fd00:89::/64, fd00:18::/64, fd00:91::/64 } ip6 daddr != { fd00:10::/48, fd00:89::/64, fd00:18::/64, fd00:91::/64 } masquerade
    }
}
N
}
publish 172.20.1.2 fd00:10:0:ffff::2
echo 1 > /proc/sys/net/ipv4/conf/podman1/route_localnet         # (as both runtimes set it for a port at 127.0.0.1)
for n in web data other own docked named vm guest internet late anew; do for _ in $(seq 50); do at "$n" bash -c 'exec 3<>/dev/tcp/127.0.0.1/8080' 2>/dev/null && break; sleep 0.1; done; done

# the files of the stack as the generator writes them: the first network on podman, the second in a compose file (as after a change of the runtime)
mkdir -p "$tmp/quadlets" "$tmp/stack"
printf '%s\n' '# kiwi-server stack' '[Network]' 'NetworkName=knet-web' Subnet=172.20.1.0/24 Gateway=172.20.1.1 Subnet=fd00:10:0:ffff::/64 IPv6=true > "$tmp/quadlets/web.network"
printf '%s\n' '[Network]' 'NetworkName=mine' Subnet=10.89.0.0/24 Subnet=fd00:89::/64 > "$tmp/quadlets/mine.network"
cat > "$tmp/stack/docker-compose.yml" <<'C'
services:
  web:
    networks: [knet-node]
networks:
  knet-node:
    name: knet-node
    driver_opts:
      com.docker.network.bridge.name: knet-node
    ipam:
      config:
        - subnet: 172.20.2.0/24
          gateway: 172.20.2.1
        - subnet: "fd00:10:0:fffe::/64"
  # docker names this one's bridge, anew each time
  nameless:
    ipam:
      config:
        - subnet: 172.20.4.0/24
        - subnet: fd00:10:0:fffc::/64
  # not there yet while the table is
  late:
    driver_opts: {}
    ipam:
      config:
        - subnet: 172.21.3.0/24
        - subnet: fd00:10:0:fffa::/64
C
# (what the runtime says of its networks: the stack's, and a person's own with docker's name for the bridge and with a name of their own)
runs() { printf 'bridge %s\n' podman1 podman2 br-0123456789ab apps0 br-lan; }
# (the ports of these bridges have other names here than podman's and docker's: the LAN's bridge has a card on it, the others containers)
mkdir -p "$tmp/net/"{apps0,br-0123456789ab}/brif/veth0 "$tmp/net/br-lan/brif/enp1s0"
# shellcheck disable=SC1090,SC2034     # (the library under test; its functions read the settings)
table() { ( . "$lib"; KS_QUADLET_DIR=$tmp/quadlets KS_STACK_DIR=$tmp/stack KS_STACK_RUNTIME=docker KS_SYS_NET=$tmp/net; { ks_inner_look; runs; } | ks_inner_nft ) > "$tmp/inner.nft"; nft -f "$tmp/inner.nft"; }

declare -A TO=() FROM=()
hold() { # NAME SPACE open|udp HOST PORT: what stays open while the table comes: still NAME LINE asks over it
    local r w
    mkfifo "$tmp/$1.in" "$tmp/$1.out"
    nsenter -t "${AT[$2]}" -n python3 -c "$talk" "${@:3}" < "$tmp/$1.in" > "$tmp/$1.out" &
    exec {w}> "$tmp/$1.in" {r}< "$tmp/$1.out"
    TO[$1]=$w FROM[$1]=$r
}
still() { # NAME LINE
    local r=''
    echo "$2" >&"${TO[$1]}"; read -r -t 12 r <&"${FROM[$1]}" || true; [[ $r == yes ]]
}

# ---- what goes on as it was, and what is closed
all() { # no|with: without the table, or with it
    local t=$1 shut='' way=opens not=''; if [[ $t == with ]]; then shut=no way='does not open' not='not '; fi
    local f m web data other own docked named vm guest net mesh
    for f in 4 6; do
        if [[ $f == 4 ]]; then m=192.168.20.1 web=172.20.1.2 data=172.20.1.3 other=172.20.2.2 own=10.89.0.2 docked=172.18.0.2 named=10.89.1.2 vm=192.168.122.5 guest=192.168.30.5 net=203.0.113.9 mesh=10.8.1.2
        else m=fd00:20::1 web=fd00:10:0:ffff::2 data=fd00:10:0:ffff::3 other=fd00:10:0:fffe::2 own=fd00:89::2 docked=fd00:18::2 named=fd00:91::2 vm=fd00:122::5 guest=fd00:30::5 net=2001:db8::9 mesh=fd00:10::1:2; fi
        # (closed with the table, open without it)
        check "$t table, IPv$f: a LAN device $way a container's own port" $shut say device ask $data 8080
        check "$t table, IPv$f: ${not}the port behind a published one either" $shut say device ask $web 8080
        check "$t table, IPv$f: ${not}by a datagram to a port that nothing publishes, beside the published 51820 (a master's DNS)" $shut lands web $web
        check "$t table, IPv$f: ${not}in the second stack network" $shut say device ask $other 8080
        check "$t table, IPv$f: ${not}from a bridge called br-lan" $shut say guest ask $data 8080
        check "$t table, IPv$f: ${not}from a virtual machine on virbr0" $shut say vm ask $data 8080
        check "$t table, IPv$f: ${not}from the tunnel to a master" $shut say master ask $data 8080
        check "$t table, IPv$f: ${not}with a forged source, over UDP" $shut forged udp $data 7000 ${m%1}5 $m
        check "$t table, IPv$f: ${not}with one over TCP" $shut forged tcp $data 8080 ${m%1}5 $m
        if [[ $f == 6 ]]; then check "$t table, IPv$f: ${not}with the machine's own as the source (over IPv4 the kernel refuses that)" $shut itself $data ${m%1}5 $m; fi
        # (open with and without)
        check "$t table, IPv$f: the published port opens from the LAN, br-lan, the virtual machine, the Internet" eval \
            "say device ask $m 443 && say guest ask $m 443 && say vm ask $m 443 && say internet ask $m 443"
        check "$t table, IPv$f: and at the machine's VPN address from the tunnel" say master ask $mesh 443
        check "$t table, IPv$f: and from a container of its own, by the machine's address" eval "say data ask $m 443 && say other ask $m 443"
        check "$t table, IPv$f: container to container, in one stack network and across two" eval "say web ask $data 8080 && say web ask $other 8080 && say other ask $web 8080"
        check "$t table, IPv$f: a person's own network and the stack reach each other, whatever its bridge is called" eval \
            "say own ask $data 8080 && say docked ask $data 8080 && say named ask $data 8080 && say data ask $own 8080"
        check "$t table, IPv$f: the machine itself reaches its containers" python3 -c "$talk" ask $data 8080
        check "$t table, IPv$f: a container reaches the Internet, the LAN and the virtual machine" eval "say data ask $net 8080 && say data ask ${m%1}5 8080 && say data ask $vm 8080"
        check "$t table, IPv$f: the LAN reaches a person's own networks, the virtual machine and br-lan as before" eval \
            "say device ask $own 8080 && say device ask $docked 8080 && say device ask $named 8080 && say device ask $vm 8080 && say device ask $guest 8080 && say guest ask $vm 8080 && say vm ask $own 8080"
        check "$t table, IPv$f: 300 kB from a container to the Internet pass a smaller MTU on the way (ICMP: too big)" eval "forget; say data put $net 8080"
        check "$t table, IPv$f: and 300 kB out of a published port" eval "forget; say internet get $m 443"
        check "$t table, IPv$f: a container hears that a port out there is closed (ICMP)" say data deny $net 9
    done
    check "$t table: a port published at 127.0.0.1 only $([[ $t == no ]] && echo answers || echo 'does not answer') a packet for 127.0.0.1 from the LAN" $shut forged tcp 192.168.20.5 8081 192.168.20.5 127.0.0.1
    check "$t table: the machine itself opens it" python3 -c "$talk" ask 127.0.0.1 8081
    check "$t table: a VPN client's own address, over the stack's bridge, reaches the second network" say web ask 172.20.2.2 8080 10.9.0.4
}
forget() { # what each of them learnt about the MTU of a way
    local n; for n in web data device internet; do at "$n" ip route flush cache; at "$n" ip -6 route flush cache; done; ip route flush cache; ip -6 route flush cache; }

nft delete table inet kiwi_inner 2>/dev/null || true
at device ip route add 10.8.0.0/16 via 192.168.20.1 2>/dev/null || true
all no
# ---- an update brings the table for the first time
hold PORT4 device open 192.168.20.1 443; hold PORT6 device open fd00:20::1 443
check "connections through the published port are open before the table comes" eval 'still PORT4 a && still PORT6 a'
hold PAST device open 172.20.1.3 8080
check "and one to a container's own port" still PAST a
hold VPN4 device udp 192.168.20.1 51820; hold VPN6 device udp fd00:20::1 51820
check "and UDP through a published port" eval 'still VPN4 a && still VPN6 a'
table
check "the table comes: the connections through the published port go on" eval 'still PORT4 b && still PORT6 b'
check "the one to the container's own port does not" no still PAST b
check "UDP goes on" eval 'still VPN4 b && still VPN6 b'
all with
table
check "the table is loaded anew: what was open goes on" eval 'still PORT4 c && still PORT6 c && still VPN4 c && still VPN6 c'
# the entry of a UDP connection goes after a second without a packet, as if somebody had deleted it
if echo 1 2>/dev/null > /proc/sys/net/netfilter/nf_conntrack_udp_timeout && echo 1 > /proc/sys/net/netfilter/nf_conntrack_udp_timeout_stream; then
still VPN4 d; still VPN6 d; sleep 3
entries() { grep -c 'dport=51820' /proc/net/nf_conntrack 2>/dev/null || true; }
check "UDP: its entry is gone (where the kernel shows them), and it goes on" eval '[[ $(entries) == 0 || ! -e /proc/net/nf_conntrack ]] && still VPN4 e && still VPN6 e'
check "UDP: its entry is gone and the container is the first to speak" eval 'still VPN4 wait3 && still VPN4 f && still VPN6 wait3 && still VPN6 f'
sleep 3; publish 172.20.1.3 fd00:10:0:ffff::3
check "UDP: the container was made anew with another address" eval 'still VPN4 g && still VPN6 g'
else echo "LEFT OUT a UDP connection whose entry goes (the kernel's times cannot be set in this namespace)"; fi
# the test sees it when the ICMP messages are lost: a rule that drops them stalls the same transfers
nft -f - <<'N'
table inet lost { chain f { type filter hook forward priority 0; meta l4proto { icmp, ipv6-icmp } ct state related drop; }; }
N
check "(the test itself: with the ICMP messages lost both transfers stall)" eval 'forget; ! say data put 203.0.113.9 8080 && { forget; ! say internet get 192.168.20.1 443; }'
nft delete table inet lost
# ---- docker made a network without a name for its bridge anew: the table does not know this br-ID
bridge br-e94bd1a70c35 172.20.4.1/24 fd00:10:0:fffc::1/64
plug anew br-e94bd1a70c35 172.20.4.1 fd00:10:0:fffc::1 172.20.4.2/24 fd00:10:0:fffc::2/64
for f in 4 6; do
    if [[ $f == 4 ]]; then a=172.20.4.2 data=172.20.1.3 net=203.0.113.9 m=192.168.20.1; else a=fd00:10:0:fffc::2 data=fd00:10:0:ffff::3 net=2001:db8::9 m=fd00:20::1; fi
    check "IPv$f: a bridge that docker names, made anew under another name: its containers reach the Internet, the machine, the published port and the other network" eval \
        "say anew ask $net 8080 && say anew ask $m 8022 && say anew ask $m 443 && say anew ask $data 8080 && say data ask $a 8080"
    check "IPv$f: and the LAN does not reach them" no say device ask $a 8080
done
# ---- a network of the stack that is not there yet: the table has its subnet
at device ip route add 172.21.3.0/24 via 192.168.20.1; at device ip -6 route add fd00:10:0:fffa::/64 via fd00:20::1
ports=()
for f in 4 6; do        # what somebody on the LAN sends before the bridge is there
    if [[ $f == 4 ]]; then a=172.21.3.2 me=192.168.20.5 m=192.168.20.1; else a=fd00:10:0:fffa::2 me=fd00:20::5 m=fd00:20::1; fi
    for kind in udp tcp; do
        port=$((4400 + ++tries)); ports+=("$f $kind $a $me $port")
        STEP=1 forged $kind $a "$([[ $kind == udp ]] && echo 7000 || echo 8080)" $me $a $port
    done
done
port6=$((6000 + ++tries)); STEP=1 forged self fd00:10:0:fffa::2 7000 fd00:20::5 fd00:20::1 $port6
bridge br-5f00d2c4ab91 172.21.3.1/24 fd00:10:0:fffa::1/64
plug late br-5f00d2c4ab91 172.21.3.1 fd00:10:0:fffa::1 172.21.3.2/24 fd00:10:0:fffa::2/64
for try in "${ports[@]}"; do
    read -r f kind a me port <<<"$try"
    then_() { STEP=2 forged "$kind" "$a" "$([[ $kind == udp ]] && echo 7000 || echo 8080)" "$me" "$a" "$port"; }
    check "IPv$f, $kind: a forged packet from before the bridge was there opens nothing once it is" no then_
done
listens "$port6" & h=$!; sleep 0.4; STEP=2 forged self fd00:10:0:fffa::2 7000 fd00:20::5 fd00:20::1 "$port6"
check "IPv6, udp: nor one that is for the machine itself" no wait "$h"
check "and the container is there" eval 'say data ask 172.21.3.2 8080 && say data ask fd00:10:0:fffa::2 8080'
# ---- the machine's LAN has the subnet of a stack network that does not run: the machine is reached all the same
at late ip link del eth0; ip link del br-5f00d2c4ab91
at device ip route del 172.21.3.0/24; at device ip -6 route del fd00:10:0:fffa::/64
addr lan 172.21.3.7/24 fd00:10:0:fffa::7/64; at device ip addr add 172.21.3.5/24 dev eth0; at device ip addr add fd00:10:0:fffa::5/64 dev eth0 nodad
check "a LAN with the subnet of a stack network that is not there: the machine's own port opens (SSH)" say device ask 172.21.3.7 8022 172.21.3.5
check "and over IPv6" say device ask fd00:10:0:fffa::7 8022 fd00:10:0:fffa::5
if sysctl -q -w net.bridge.bridge-nf-call-iptables=1 net.bridge.bridge-nf-call-ip6tables=1 2>/dev/null; then
    check "with br_netfilter: container to container and the published port as before, a container's own port closed" eval \
        'say web ask 172.20.1.3 8080 && say web ask fd00:10:0:ffff::3 8080 && say device ask 192.168.20.1 443 && ! say device ask 172.20.1.3 8080'
else echo "LEFT OUT br_netfilter (this kernel has it not loaded)"; fi
echo "$fails wrong"
[[ $fails == 0 ]]
