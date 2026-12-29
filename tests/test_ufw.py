from dataclasses import dataclass, fields, replace
import gettext
from ipaddress import ip_interface
import json
import os
from pathlib import Path
import socket
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


# Debian ufw 0.36.2-9, common.py (UFWRule.match) and backend_iptables.py (set_rule).
# Keep separate rules for the two families, including the numeric ports of an application profile.
@dataclass
class Rule:
    action: str
    protocol: str
    dport: str
    comment: str = ""
    v6: bool = False
    src: str = "any"
    dst: str = "any"
    sport: str = "any"
    dapp: str = ""
    logtype: str = ""
    direction: str = "in"
    interface_in: str = ""
    interface_out: str = ""
    sapp: str = ""
    forward: bool = False
    remove = False
    position = 0

    def __post_init__(self):
        self.set_v6(self.v6)

    def set_v6(self, v6):
        self.v6 = v6
        for key in ("src", "dst"):
            if getattr(self, key) in ("any", "0.0.0.0/0", "::/0"):
                setattr(self, key, "::/0" if v6 else "0.0.0.0/0")

    def build(self):
        r = UFWRule(self.action, self.protocol, self.dport, self.dst, self.sport, self.src,
                    self.direction, self.forward, self.comment)
        r.set_v6(self.v6)
        for key in ("interface_in", "interface_out", "dapp", "sapp", "logtype"):
            setattr(r, key, getattr(self, key))
        return r


def snapshot(r):
    return Rule(**{f.name: getattr(r, f.name) for f in fields(Rule)})


class StandIn(Rule):
    def __init__(self, action, protocol, dport="any", dst="0.0.0.0/0", sport="any", src="0.0.0.0/0",
                 direction="in", forward=False, comment=""):
        if protocol not in "any tcp udp ipv6 esp ah igmp gre vrrp".split() or direction not in ("in", "out"):
            raise ValueError("protocol or direction")
        for addr in (src, dst):
            if "%" in addr:
                raise ValueError(addr)
            if addr != "any":
                ip_interface(addr)
        action, _, log = action.lower().partition("_")
        if log not in ("", "log", "log-all"):
            raise ValueError(log)
        if action not in ("allow", "limit", "reject"):
            action = "deny"
        super().__init__(action, protocol, self.port(dport), comment, src=src.lower(), dst=dst.lower(),
                         sport=self.port(sport), logtype=log, direction=direction, forward=forward)

    @staticmethod
    def port(value):
        if value == "any":
            return value
        if value.count(",") + value.count(":") > 14:
            raise ValueError(value)
        ports = []
        for port in value.split(","):
            ends = port.split(":")
            if len(ends) == 1 and not port.isdecimal():
                port = str(socket.getservbyname(port))
                ends = [port]
            if (len(ends) > 2 or not all(n.isdecimal() and 1 <= int(n) <= 65535 for n in ends)
                    or len(ends) == 2 and int(ends[0]) >= int(ends[1])):
                raise ValueError(value)
            ports.append(port)
        return ",".join(ports)

    def match(self, other):
        if snapshot(self) != replace(snapshot(other), action=self.action, logtype=self.logtype, comment=self.comment):
            return 1
        if self.action != other.action or self.logtype != other.logtype:
            return -1
        return 0 if self.comment == other.comment else -2


gettext.install("ufw")
try:
    from ufw.common import UFWRule
except ModuleNotFoundError as e:
    if e.name != "ufw":
        raise
    UFWRule = StandIn


def hex_encode(text):
    return text.encode().hex()


def create_lock():
    UFWFrontend.locked = True


class UFWFrontend:
    locked = False

    def __init__(self, dryrun):
        assert not dryrun and self.locked
        assert os.environ["LC_ALL"] == "C"
        self.backend = self
        if Path("user.rules").exists():
            self.files = dict(rules="user.rules", rules6="user6.rules")

    def get_rules(self):
        return [Rule(**r).build() for r in json.loads(Path("rules").read_text())]

    def use_ipv6(self):
        return not Path("no-ipv6").exists()

    def set_rule(self, rule, family=None):
        if family == "both":
            for v6 in (False, True) if self.use_ipv6() else (False,):
                rule.set_v6(v6)
                self.set_rule(rule)
            return
        assert family is None and (not rule.v6 or self.use_ipv6())
        with Path("writes").open("a") as log:
            print(rule, file=log)
        if Path("broken").exists():
            raise RuntimeError("ufw write failed")
        if not rule.remove and Path("fail-" + rule.dport).exists():
            raise RuntimeError("rule refused")
        if rule.forward and (rule.action == "limit" or Path("skip-" + rule.action).exists()):
            return "Skipping unsupported rule"
        rules = self.get_rules()
        # A new comment after the first read, just before ufw compares the rules for deletion.
        if rule.remove and Path("edit").exists():
            rules[0].comment = hex_encode("mine")
            Path("edit").unlink()
        for old in rules:
            match = rule.match(old)
            if rule.remove:
                if match == 0 or (match == -2 and not rule.comment):
                    rules.remove(old)
                    break
            elif match <= 0:
                if not rule.position:
                    rules[rules.index(old)] = rule
                break
        else:
            if not rule.remove:
                indexes = [i for i, old in enumerate(rules) if old.v6 == rule.v6]
                at = indexes[rule.position - 1] if rule.position else len(rules)
                rules.insert(at, rule)
        Path("rules").write_text(json.dumps([vars(snapshot(r)) for r in rules]))
        if rule.remove and Path("fail-reload-" + rule.dport).exists():
            raise RuntimeError("reload failed after deletion")


class UfwPorts(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.d = Path(work.name)
        self.rules = self.d / "rules"
        self.write([])
        # Keep ufw.common importable. Only the lock and the firewall backend need a test double.
        lib = (ROOT / "lib.sh").read_text().replace("/usr/bin/python3 -I", sys.executable + " -B")
        for module in ("common", "frontend", "util"):
            lib = lib.replace("from ufw." + module + " import", "from test_ufw import")
        (self.d / "lib.sh").write_text(lib)
        for name, script in {
            "ss": 'if [[ -f listeners ]]; then cat listeners; fi',
            "podman": '''
if [[ $* == "ps --format json" ]]; then
    if [[ -f running ]]; then cat running; else echo '[]'; fi
    exit 0
fi
[[ $LC_ALL == C && $1 == network && $2 == inspect ]] || exit 1
echo "$3" >> inspected
cat "$3.json"
''',
            "systemctl": '''
[[ -f reloaded && $* == "start web-network.service" ]] || exit 1
mv pending knet-web.json
''',
        }.items():
            (self.d / name).write_text("#!/bin/bash\nset -eu\n" + script)
            (self.d / name).chmod(0o755)

    def write(self, rules):
        self.rules.write_text(json.dumps([vars(r) for r in rules]))

    def read(self):
        return [Rule(**r) for r in json.loads(self.rules.read_text())]

    def apply(self, *ports, active=True, firewalld=False, runtime="podman", parts=False):
        # A fresh shell each time. Stop at the next step so an empty list goes through the real apply too.
        result = subprocess.run(["bash", "-c", r'''
set -eEuo pipefail
. ./lib.sh
KS_STACK=1 KS_STACK_RUNTIME=$3 KS_STACK_USER=kiwi KS_STATE_DIR=$PWD/state KS_FAILED=$PWD/role.failed KS_LOG=$PWD/log
KS_QUADLET_DIR=$PWD KS_CONTAINERS_DIR=$PWD
shopt -s nullglob
KS_STACK_QUADLETS=(*.network *.container)
trap 'ks_fail $? $LINENO "$BASH_COMMAND"' ERR
active=$1 firewalld=$2 apply=$4
shift 4
KS_STACK_PORTS=("$@")
for step in ks_stack_snapshot ks_took ks_ensure_user ks_ensure_podman ks_ensure_docker ks_add_to_group ks_app_tools ks_stack_host_prep ks_stack_hosts \
            ks_local_cache ks_stack_unpack ks_stack_install_cli ks_cache_near ks_firewall_trust_stack ks_firewall_trust_mesh \
            ks_firewall_lan ks_firewall_ra ks_vlans ks_time_service ks_time_sync_at_boot ks_time_servers; do
    eval "$step() { :; }"
done
ks_reload() { : > reloaded; }
ks_stack_units_before() { [[ $apply != ks_stack_parts ]] || exit 0; }
ks_stack_pull() { :; }
ks_pull_waits() { if [[ -e restore ]]; then mv restore web.container; fi; }
KS_STACK_MODULES=()
ks_stack_units() { exit 0; }
systemctl() { [[ $firewalld == yes ]]; }
busctl() { echo "$*" >> firewall; return 1; }
firewall-cmd() { echo "$*" >> firewall; }
getent() {
    echo "$*" >> lookups
    [[ $LC_ALL == C ]] || return 1
    # The same names everywhere: http-alt is tcp alone on Debian 13, tcp and udp on others.
    shift
    local n rc=0        # (getent says 2 as soon as one of them is unknown)
    for n in "$@"; do
        case $n in
            ssh|ssh/tcp) echo "ssh 22/tcp" ;;
            domain|domain/tcp) echo "domain 53/tcp" ;;
            domain/udp) echo "domain 53/udp" ;;
            http-alt|http-alt/tcp) echo "http-alt 8080/tcp webcache" ;;
            *) rc=2 ;;
        esac
    done
    return $rc
}
ufw() {
    echo "$*" >> calls
    [[ $1 == status && $LC_ALL == C ]] || return 1
    [[ ! -e bad-status ]] || return 1
    echo "Status: $active"
    # If grep quits on the first line the writer fails under pipefail.
    if [[ -e large ]]; then seq 100000; fi
}
if [[ -f absent ]]; then unset -f ufw; PATH=$PWD; fi
if [[ $KS_STACK_RUNTIME == none ]]; then
    KS_STACK=0 KS_MARKER=$PWD/done KS_VERSION=test KS_ROLE=empty KS_HOSTNAME=here KS_TARGET=here
    for step in ks_log_open ks_seed_ours ks_silence ks_wait_dns ks_base ks_role_apply ks_post_script ks_stack_waits; do
        eval "$step() { :; }"
    done
    ks_drop_script() { exit 0; }
    sync() { :; }
    tee() { cat; }
    ks_role_locked --force
fi
"$apply"
''', "apply", "active" if active else "inactive", "yes" if firewalld else "no", runtime,
                                 "ks_stack_parts" if parts else "ks_stack_apply", *ports],
                                env=dict(PATH=str(self.d) + ":" + os.environ["PATH"], LC_ALL="C.utf8", PYTHONPATH=os.pathsep.join([str(ROOT / "tests"), *sys.path])),
                                cwd=self.d, text=True, capture_output=True, timeout=10)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertFalse((self.d / "role.failed").exists(), result.stderr)
        return result.stdout + result.stderr

    def check_ports(self, *ports):
        mark = self.d / "state/ufw-id"
        self.assertTrue(mark.exists())
        tag = hex_encode("kiwi-stack " + mark.read_text().strip())
        expected = []
        for port in ports:
            number, _, proto = port.partition("/")
            expected.extend(Rule("allow", proto or "any", number, v6=v6) for v6 in (False, True))
        self.assertTrue(all(r.comment.startswith(tag) for r in self.read()))
        self.assertCountEqual(self.managed(), expected)

    def test_shared_port_and_range(self):
        self.apply("443/tcp", "443/tcp", "443/udp", "2456-2458/udp")
        self.check_ports("443/tcp", "443/udp", "2456:2458/udp")
        self.apply("443/tcp")
        self.check_ports("443/tcp")
        self.apply(active=False)
        self.check_ports("443/tcp")
        self.apply()
        self.check_ports()

    def test_empty_list(self):
        self.apply("80/tcp", active=False)
        self.assertEqual(self.read(), [])
        self.apply("80/tcp")
        self.check_ports("80/tcp")
        self.apply(firewalld=True)
        self.assertFalse((self.d / "firewall").exists())
        self.check_ports("80/tcp")
        self.apply()
        self.check_ports()

    def test_service_name(self):
        self.apply("ssh/tcp", "domain", "http-alt/tcp", "8080/tcp")
        self.check_ports("22/tcp", "53", "8080/tcp")
        self.apply("http-alt", "domain/udp")
        self.check_ports("8080/tcp", "53/udp")

    def test_invalid_ports(self):
        bad = ("--help", "-1", "80 tcp", "ssh tcp", "a;echo", "ssh/xyz", "9/tcp/udp", "42/", "0",
               "65536", "22-22/tcp", "8-1", "1:70000", "99-foo", "1,3", "", "9" * 50)
        for firewalld in (False, True):
            output = self.apply(*bad, "kiwi-unknown/tcp", "80/tcp", firewalld=firewalld)
            for value in (*bad, "kiwi-unknown/tcp"):
                self.assertIn(f"'{value}'", output)
            self.check_ports("80/tcp")
        self.assertEqual((self.d / "lookups").read_text().splitlines(), ["services kiwi-unknown/tcp"] * 2)
        adds = [line for line in (self.d / "firewall").read_text().splitlines() if "--add-port" in line]
        self.assertEqual(adds, ["-q --permanent --add-port=80/tcp", "-q --add-port=80/tcp"])

    def test_large_status(self):
        (self.d / "large").touch()
        self.apply("80/tcp")
        self.check_ports("80/tcp")

    def test_owners_rules(self):
        own = [Rule("allow", "tcp", "80"), Rule("deny", "tcp", "81", logtype="log"),
               Rule("deny", "tcp", "443"), Rule("allow", "tcp", "8443", hex_encode("mine"), True),
               Rule("reject", "tcp", "82", src="0.0.0.0/0"), Rule("limit", "tcp", "83", dst="192.0.2.2"),
               Rule("allow", "tcp", "22", dapp="OpenSSH"), Rule("allow", "udp", "51820"),
               Rule("deny", "tcp", "84,86:89", dapp="Some profile", v6=True),
               Rule("allow", "any", "53"), Rule("allow", "udp", "any", sport="123"),
               Rule("allow", "tcp", "90", direction="out"), Rule("deny", "udp", "2457", forward=True)]
        self.write(own)
        ports = ("80/tcp", "81/tcp", "443/tcp", "8443/tcp", "82/tcp", "83/tcp", "22/tcp", "51820/udp",
                 "84", "88/tcp", "53/udp")
        free = ("123/udp", "90/tcp", "2456:2458/udp")       # a source port, what goes out and what goes through are no rule for them
        output = self.apply(*ports, *free, "443/tcp", "ssh/tcp", "443/udp")
        self.assertEqual(self.read()[:len(own)], own)
        self.assertEqual([r.dport for r in self.read()[len(own):]], ["123", "123", "90", "90", "2456:2458", "2456:2458", "443", "443"])
        for port in ports:
            self.assertEqual(output.count(f"for {port},"), 1, output)
        self.apply()
        self.assertEqual(self.read(), own)

    def test_ipv6_turned_on_later(self):
        (self.d / "no-ipv6").touch()
        self.apply("443/tcp")
        self.assertEqual([r.v6 for r in self.read()], [False])
        (self.d / "no-ipv6").unlink()
        self.apply("443/tcp")
        self.check_ports("443/tcp")

    def test_later_restriction(self):
        self.apply("8080/tcp")
        own = [Rule("allow", "tcp", "8080", src="192.0.2.1")]
        ours = self.read()
        self.write(ours + own)
        self.assertIn("leaving that port", self.apply("8080/tcp"))
        self.assertEqual(self.read(), ours + own)
        self.write(own)                         # the open one deleted by hand: it does not come back
        self.apply("8080/tcp")
        self.assertEqual(self.read(), own)

    def test_a_ban_closes_the_port_for_nobody_else(self):
        """fail2ban or an admin puts a rule for one address in front: the port stays open for all others."""
        self.apply("22/tcp", "51820/udp")
        ours = self.read()
        ban = [Rule("deny", "any", "any", src="198.51.100.7"), Rule("deny", "udp", "51820", src="198.51.100.8")]
        self.write(ban + ours)
        self.apply("22/tcp", "51820/udp")
        self.assertEqual(self.read(), ban + ours)

    def test_one_family_replaced(self):
        self.apply("443/tcp", "53")
        a, b, c, d = self.read()
        own = [replace(b, comment=hex_encode("mine")), replace(c, action="deny")]
        self.write([a, *own, d])
        output = self.apply("443/tcp", "domain")
        self.assertEqual(output.count("leaving that port"), 2)
        self.assertEqual(self.read(), [a, *own, d])
        self.apply()
        self.assertEqual(self.read(), own)

    def test_comment_changed_at_delete(self):
        self.apply("22/tcp")
        first = self.read()[0]
        (self.d / "edit").touch()
        self.apply()
        self.assertEqual(self.read(), [replace(first, comment=hex_encode("mine"))])

    def network(self, unit="web", name="knet-web", subnet="10.48.0.0/20", gateway="10.48.0.9", dual=False):
        (self.d / (unit + ".network")).write_text(f"[Network]\nNetworkName={name}\nSubnet=192.0.2.0/24\n")
        subnets = [dict(subnet=subnet, gateway=gateway)]
        if dual:
            subnets.append(dict(subnet="fd54::/64", gateway="fd54::3"))
        (self.d / (name + ".json")).write_text(json.dumps([dict(name=name, subnets=subnets)]))

    def publish(self, *ports, unit="web", network="web.network"):
        (self.d / (unit + ".container")).write_text(
            f"[Container]\nNetwork={network}\n" + "".join(f"PublishPort={p}\n" for p in ports))

    def managed(self):
        tag = hex_encode("kiwi-stack " + (self.d / "state/ufw-id").read_text().strip())
        return [replace(r, comment="") for r in self.read() if r.comment.startswith(tag)]

    def test_podman_networks(self):
        self.network(dual=True)
        self.network("db", "other", "10.80.0.0/24", "10.80.0.11")
        self.publish("8443:443", "127.0.0.1:8000:80", "10.9.9.1:2222:22", "[fd00::2]:8123:123/udp")
        self.publish("9000-9002:7000-7002/udp", "9000-9002:7000-7002/udp", unit="api", network="other:ip=10.80.0.3")
        (self.d / "knet-web.json").rename(self.d / "pending")   # a first start, after daemon-reload
        ports = ("8443/tcp", "8000/tcp", "2222/tcp", "8123/udp", "9000-9002/udp", "42/tcp")
        output = self.apply(*ports)
        self.assertEqual(output.count("warning:"), 1, output)
        expected = []
        for subnet, gateway, v6 in (("10.48.0.0/20", "10.48.0.9", False), ("fd54::/64", "fd54::3", True),
                                    ("10.80.0.0/24", "10.80.0.11", False)):
            expected.extend(Rule("allow", proto, "53", src=subnet, dst=gateway, v6=v6) for proto in ("udp", "tcp"))
            expected.append(Rule("allow", "any", "any", src=subnet, forward=True, v6=v6))
            if gateway == "10.80.0.11":
                expected.append(Rule("allow", "udp", "7000:7002", dst=subnet, forward=True))
            else:
                expected.append(Rule("allow", "tcp", "443", dst=subnet, forward=True, v6=v6))
                # (published at one address of the machine: as open as at all of them, unlike 127.0.0.1)
                expected.append(Rule("allow", "udp", "123", dst=subnet, forward=True, v6=True) if v6 else
                                Rule("allow", "tcp", "22", dst=subnet, forward=True))
        hosts = [Rule("allow", "tcp", p, v6=v6) for p in ("8443", "42") for v6 in (False, True)]
        hosts += [Rule("allow", "udp", "9000:9002"), Rule("allow", "tcp", "2222"), Rule("allow", "udp", "8123", v6=True)]
        self.assertCountEqual(self.managed(), expected + hosts)
        self.assertEqual(len(self.read()), len(expected + hosts))
        (self.d / "writes").unlink()
        self.apply(*ports)
        self.assertFalse((self.d / "writes").exists())
        self.assertEqual(set((self.d / "calls").read_text().splitlines()), {"status"})
        (self.d / "inspected").unlink()
        self.apply(*ports, runtime="docker")
        self.assertFalse((self.d / "inspected").exists())
        self.check_ports(*ports[:3], "8123/udp", "9000:9002/udp", "42/tcp")

    def test_network_without_public_ports_and_changes(self):
        self.network(dual=True)
        (self.d / "no-ipv6").touch()
        self.apply()
        self.assertEqual(len(self.managed()), 3)
        self.assertFalse(any(r.v6 for r in self.read()))
        self.publish("443:80/tcp")
        self.apply("443/tcp")
        self.network(subnet="10.52.0.0/16", gateway="10.52.0.1")
        self.publish("443:8000/tcp")
        self.apply("443/tcp", parts=True)
        self.assertEqual(len(self.managed()), 5)
        self.assertEqual([r.dport for r in self.managed() if r.forward and r.dst not in ("0.0.0.0/0", "::/0")], ["8000"])
        self.assertNotIn("10.48.", str(self.read()))
        (self.d / "web.container").unlink()
        self.apply()
        self.assertEqual(len(self.managed()), 3)
        (self.d / "web.network").unlink()
        self.apply()
        self.assertEqual(self.read(), [])

    def test_ufw_unavailable(self):
        self.network()
        for failure in ("absent", "bad-status", "broken"):
            with self.subTest(failure=failure):
                (self.d / failure).touch()
                output = self.apply("80")
                (self.d / failure).unlink()
                self.assertEqual(self.read(), [])
                if failure != "absent":
                    self.assertIn("warning:", output)
        self.apply("80", active=False)
        self.assertEqual(self.read(), [])

    def test_ban_before_and_after_first_apply(self):
        for action in ("deny", "reject"):
            with self.subTest(action=action):
                ban = Rule(action, "any", "443", src="203.0.113.0/26")
                self.write([ban])
                self.apply("443/tcp")
                self.assertEqual(self.read()[0], ban)
                self.assertEqual(self.managed(), [Rule("allow", "tcp", "443", v6=v) for v in (False, True)])
                self.write(self.read()[1:] + [ban])
                (self.d / "writes").unlink()
                self.assertIn("put your ban before", self.apply("443/tcp"))
                self.assertFalse((self.d / "writes").exists())

    def test_ban_before_ssh_and_publish(self):
        self.network(dual=True)
        self.publish("8443:443")
        for v6, src in ((False, "192.0.2.7"), (True, "2001:db8::7")):
            with self.subTest(src=src):
                ban = Rule("deny", "any", "any", v6=v6, src=src)
                self.write([ban])
                self.apply("ssh", "8443/tcp")
                self.assertEqual(next(r for r in self.read() if r.v6 == v6), ban)
                for port in ("22", "8443", "443"):
                    self.assertCountEqual([r.v6 for r in self.managed() if r.dport == port and r.action == "allow"],
                                          [False, True])
                self.assertEqual([(r.src, r.dport) for r in self.managed() if r.action == "deny"], [(src, "443")])

    def test_route_bans(self):
        self.network(dual=True)
        self.publish("8443:443", "5200-5202:6200-6202/udp")
        ports = ("8443/tcp", "5200-5202/udp")
        self.apply(*ports)
        own = [Rule("deny", "any", "8443", src="203.0.113.7"),
               Rule("reject", "any", "any", src="2001:db8::/64", v6=True),
               Rule("deny", "udp", "5201,5300:5304", src="192.0.2.0/24", interface_in="eth1"),
               Rule("deny", "udp", "8443", src="198.51.100.1"),
               Rule("deny", "tcp", "443", src="198.51.100.2")]
        self.write(self.read() + own)
        self.apply(*ports)
        mirrors = [replace(own[0], protocol="tcp", dport="443", dst="10.48.0.0/20", forward=True),
                   replace(own[1], protocol="tcp", dport="443", dst="fd54::/64", forward=True),
                   replace(own[1], protocol="udp", dport="6200:6202", dst="fd54::/64", forward=True),
                   replace(own[2], dport="6201", dst="10.48.0.0/20", forward=True)]
        managed = self.managed()
        self.assertCountEqual([r for r in managed if r.action != "allow"], mirrors)
        for ban in mirrors:
            allow = next(r for r in managed if r.forward and r.action == "allow" and r.dst == ban.dst and r.protocol == ban.protocol)
            self.assertLess(managed.index(ban), managed.index(allow))
        (self.d / "writes").unlink()
        self.apply(*ports)
        self.assertFalse((self.d / "writes").exists())
        self.write([r for r in self.read() if r not in own])
        self.apply(*ports)
        self.assertTrue(all(r.action == "allow" for r in self.read()))
        self.write(own + self.read())
        self.apply()
        for v6 in (False, True):
            self.assertEqual([r for r in self.read() if r.v6 == v6 and not r.comment], [r for r in own if r.v6 == v6])
        self.assertFalse(any(r.action != "allow" for r in self.managed()))

    def test_global_bans_and_owners_route(self):
        self.network()
        self.publish("444:44", "445:45", "446:46")
        own = [Rule("deny", "tcp", "444"), Rule("reject", "any", "445", src="0.0.0.0/0"),
               Rule("deny", "tcp", "46", dst="10.48.0.0/20", forward=True)]
        self.write(own)
        self.apply("444/tcp", "445/tcp", "446/tcp")
        self.assertEqual(self.read()[:3], own)
        self.assertEqual(len(self.managed()), 4)   # DNS, the way out and just 446 on the host
        self.assertFalse(any(r.forward and r.dport != "any" for r in self.managed()))

    def test_changed_and_doubled_ban(self):
        self.network()
        self.publish("8443:443")
        first = Rule("deny", "any", "any", src="192.0.2.7")
        second = Rule("reject", "tcp", "8443", src=first.src)
        self.apply("8080/tcp")
        for own in ([first, second], [second], [first]):
            self.write(own + [r for r in self.read() if r.comment])
            output = self.apply("8443/tcp")
            self.assertNotIn("warning:", output)
            self.assertEqual([r for r in self.read() if not r.comment], own)
            self.assertNotIn("8080", [r.dport for r in self.read()])
            self.assertEqual([r.action for r in self.managed() if r.forward and r.dport == "443"],
                             [own[0].action, "allow"])
            (self.d / "writes").unlink()
            self.apply("8443/tcp")
            self.assertFalse((self.d / "writes").exists())
            self.apply("8443/tcp", "8080/tcp")

    def test_cannot_match_original_destination(self):
        self.network(dual=True)
        self.publish("443:80")
        self.write([Rule("deny", "any", "443", src="203.0.113.7", dst="192.0.2.3"),
                    Rule("deny", "any", "443", src="203.0.113.8", dst="192.0.2.5")])
        output = self.apply("443/tcp")
        self.assertEqual(output.count("warning:"), 1, output)
        self.assertFalse(any(r.action == "deny" for r in self.managed()))
        self.assertFalse(any(r.forward and not r.v6 and r.dport == "80" for r in self.managed()))

    def test_route_on_another_network(self):
        self.network(dual=True)
        self.publish("8443:443")
        for dst in ("2001:db8:1::/64", "fd54::/64", "::/0"):
            own = Rule("allow", "tcp", "443", forward=True, v6=True, dst=dst, src="2001:db8::7")
            self.write([own])
            output = self.apply("8443/tcp")
            self.assertEqual(next(r for r in self.read() if r.v6), own)
            self.assertEqual(output.count("warning:"), int(dst != "2001:db8:1::/64"))
            if "warning:" in output:
                self.assertIn("8443", output)
                self.assertIn("443/tcp", output)
            self.assertCountEqual([r.v6 for r in self.managed() if r.forward and r.dport == "443"],
                                  [False, True] if dst == "2001:db8:1::/64" else [])

    def test_running_publish_until_restart(self):
        self.network()
        self.publish("8443:8080")
        self.apply("8443/tcp")
        before = self.read()
        (self.d / "web.container").rename(self.d / "restore")
        self.publish("8443:443")
        (self.d / "writes").unlink()
        self.apply("8443/tcp")  # missing image, working quadlet restored
        self.assertEqual(self.read(), before)
        self.assertFalse((self.d / "writes").exists())

        self.publish("8443:443")
        running = self.d / "running"
        web = dict(Names=["web"], Networks=["knet-web"],
                   Ports=[dict(host_ip="", host_port=8443, container_port=8080, protocol="tcp", range=1)])
        running.write_text(json.dumps([web]))
        for parts in (True, False):
            self.apply("8443/tcp", parts=parts)  # held, also on the next apply
            self.assertCountEqual([r.dport for r in self.managed() if r.forward], ["any", "8080", "443"])
            if parts:
                (self.d / "writes").unlink()
        self.assertFalse((self.d / "writes").exists())
        running.write_text(json.dumps([dict(web, Names=["someone-else"])]))
        self.apply("8443/tcp")
        self.assertCountEqual([r.dport for r in self.managed() if r.forward], ["any", "443"])

    def test_exception_before_ban(self):
        self.network()
        self.publish("8443:443")
        allow = Rule("allow", "any", "any", src="192.0.2.5")
        ban = Rule("deny", "tcp", "8443", src="192.0.2.0/24")
        self.write([allow, ban])
        output = self.apply("8443/tcp")
        self.assertEqual(output.count("warning:"), 1, output)
        self.assertIn("8443", output)
        self.assertIn("443/tcp", output)
        self.assertEqual(self.read()[:2], [allow, ban])
        self.assertFalse(any(r.dport == "443" for r in self.managed()))
        self.write([ban, allow])
        self.apply("8443/tcp")
        self.assertEqual([r.action for r in self.managed() if r.dport == "443"], ["deny", "allow"])

    def test_role_without_stack(self):
        self.network()
        self.publish("22:22")
        own = [Rule("limit", "tcp", "22", src="198.51.100.1")]
        self.write(own)
        self.apply("22/tcp")
        self.assertEqual(len(self.managed()), 3)  # Only DNS and egress. The owner handles the limit.
        self.apply(runtime="none")
        self.assertEqual(self.read(), own)

    def test_shared_destination_and_dns_redirect(self):
        self.network()
        (self.d / "containers.conf.d").mkdir()
        (self.d / "containers.conf.d/50-kiwi-dns.conf").write_text("[network]\ndns_bind_port = 5533\n")
        self.publish("127.0.0.1:8080:80", "8000:80", "8443:443", "443:443", "0.0.0.0:53:53/udp")
        self.write([Rule("deny", "tcp", "8443", src="198.51.100.1")])
        output = self.apply("8000/tcp", "8443/tcp", "443/tcp", "53/udp")
        self.assertEqual(output.count("warning:"), 1, output)
        self.assertEqual([r.dport for r in self.managed() if r.forward and r.dst not in ("0.0.0.0/0", "::/0")], ["53"])
        self.assertEqual([r.dport for r in self.managed() if not r.forward and r.dst not in ("0.0.0.0/0", "::/0")], ["5533", "5533"])

    def test_rule_constructor(self):
        for cls in (UFWRule, StandIn):
            r = cls("allow", "tcp", "443", src="any", forward=True)
            self.assertEqual(r.src, "0.0.0.0/0")
            r.set_v6(True)
            self.assertEqual((r.src, r.dst), ("::/0", "::/0"))
            for kwargs in (dict(src="bad"), dict(dst="10.0.0.0/33"), dict(protocol="bad"),
                           dict(dport="65536"), dict(sport="1:1"), dict(direction="forward")):
                with self.assertRaises(Exception, msg=kwargs):
                    cls("allow", **{"protocol": "tcp", **kwargs})

    def test_single_family_policy(self):
        self.network(dual=True)
        self.publish("8443:443")
        for v6, src in ((False, "192.0.2.1"), (True, "2001:db8::1")):
            for rule in (Rule("allow", "tcp", "8443", v6=v6, src=src), Rule("deny", "tcp", "8443", v6=v6)):
                self.write([rule])
                output = self.apply("8443/tcp")
                self.assertEqual(output.count("warning:"), 1, output)
                self.assertFalse(any(r.dport in ("443", "8443") for r in self.managed()))
                self.assertIn(rule, self.read())

    def test_scoped_denies_keep_existing_ports(self):
        self.network(dual=True)
        self.publish("8443:443")
        ports = ("ssh", "51820/udp", "8443/tcp", "53")
        self.apply(*ports)
        before = self.read()
        own = [Rule("deny", "any", "any", interface_in="eth1"), Rule("reject", "any", "any", dst="192.0.2.5"),
               Rule("deny", "any", "any", logtype="log"), Rule("deny", "esp", "any"),
               Rule("deny", "tcp", "22", interface_in="eth1"), Rule("deny", "any", "8443", dst="192.0.2.5"),
               Rule("reject", "udp", "53"), Rule("deny", "udp", "51819:51821"),
               Rule("deny", "any", "any", src="10.48.0.5", forward=True)]
        self.write(before + own)
        (self.d / "writes").unlink()
        self.apply(*ports)
        self.assertEqual(self.read(), before + own)
        self.assertFalse((self.d / "writes").exists())
        self.write(before + [Rule("deny", "tcp", "8443")])
        self.apply(*ports)
        self.assertFalse(any(r.dport in ("8443", "443") and not r.v6 for r in self.managed()))
        self.assertTrue(all(r in self.read() for r in before if r.v6))

    def test_unmatched_publish_keeps_host(self):
        self.network()
        self.apply("8080/tcp", "8081/tcp")
        before = self.read()
        self.publish("8080:80", network="podman")
        self.publish("[::]:8081:81", unit="api")
        output = self.apply("8080/tcp", "8081/tcp")
        self.assertEqual(output.count("warning:"), 1, output)
        self.assertIn("8081", output)
        self.assertEqual(self.read(), before)

    def test_bad_network_and_container(self):
        self.network()
        self.publish("8443:443")
        self.apply("8443/tcp")
        before = self.read()
        self.network("db", "other", "10.80.0.0/24", "10.80.0.11")
        self.publish("9000:90", unit="db", network="db.network")
        for data in ("[{}]", '[{"subnets":[{"subnet":"10.48.0.0/20"}]}]', "bad json"):
            (self.d / "knet-web.json").write_text(data)
            self.write(before)
            output = self.apply("8443/tcp", "ssh", "9000/tcp")
            self.assertEqual(output.count("warning:"), 1, output)
            self.assertNotIn("Traceback", output)
            self.assertTrue(all(r in self.read() for r in before))
            self.assertTrue(any(r.dport == "90" and r.forward for r in self.read()))
            self.assertTrue(any(r.dport == "22" for r in self.read()))
        self.network()
        (self.d / "web.container").write_bytes(b"\xff")
        self.write(before)
        output = self.apply("8443/tcp", "9000/tcp")
        self.assertIn("web.container", output)
        self.assertTrue(all(r in self.read() for r in before))
        self.assertTrue(any(r.dport == "90" and r.forward for r in self.read()))

    def test_private_publish_without_a_target(self):
        self.network()
        self.publish("[::1]:8000:80", "127.0.0.2:2222:22")
        self.publish("127.0.0.1:9000:90", unit="api", network="podman")
        ports = ("8000/tcp", "2222/tcp", "9000/tcp")
        for failure in ("unmatched", "inspect", "mapping", "read"):
            with self.subTest(failure=failure):
                self.write([])
                if failure == "inspect":
                    (self.d / "knet-web.json").unlink()
                if failure == "mapping":
                    self.network()
                    self.publish("127.0.0.1:8000:bad")
                if failure == "read":
                    (self.d / "web.container").write_bytes(b"\xff")
                output = self.apply(*ports)
                self.assertEqual(output.count("warning:"), 1, output)
                self.assertFalse(any(r.dport in ("8000", "2222", "9000") for r in self.read()))

    def test_dns_port_follows_listener(self):
        self.network()
        (self.d / "containers.conf.d").mkdir()
        config = self.d / "containers.conf.d/50-kiwi-dns.conf"
        config.touch()
        self.apply()
        config.unlink()
        for port in ("5533", "53"):
            (self.d / "listeners").write_text(f'UNCONN 0 0 10.48.0.9:{port} 0.0.0.0:* users:(("aardvark-dns",pid=1,fd=3))\n')
            self.apply()
            dns = [r for r in self.managed() if not r.forward]
            self.assertEqual({r.protocol for r in dns if r.dport == port}, {"udp", "tcp"})
            if port == "53":
                self.assertEqual(len(dns), 2)

    def test_limit_never_gets_a_route_allow(self):
        self.network(dual=True)
        self.publish("2222:22")
        self.write([Rule("limit", "tcp", "2222", src="198.51.100.1")])
        output = self.apply("2222/tcp")
        self.assertEqual(output.count("warning:"), 1, output)
        self.assertIn("limit", output)
        self.assertFalse(any(r.dport in ("22", "2222") for r in self.managed()))
        (self.d / "writes").unlink()
        self.apply("2222/tcp")
        self.assertFalse((self.d / "writes").exists())

    def test_device_bound_dns(self):
        self.network(dual=True)
        config = self.d / "containers.conf.d/50-kiwi-dns.conf"
        config.parent.mkdir()
        config.touch()
        self.apply()
        config.unlink()
        (self.d / "listeners").write_text('UNCONN 0 0 [fd54::3]%knet-web:53 [::]:* users:(("aardvark-dns",pid=1,fd=3))\n')
        self.apply()
        self.assertEqual([r.v6 for r in self.managed() if r.dport == "5533"], [False, False])

    def test_tagged_edits_are_the_owners(self):
        self.network()
        self.publish("8443:443", "8080:80")
        self.apply("8443/tcp", "8080/tcp")
        edited = []
        for r in self.read():
            if r.dport == "8443":
                r.interface_in = "eth1"
            elif r.dport == "8080":
                r.src = "2001:db8::2" if r.v6 else "192.0.2.1"
            elif r.dport == "443":
                r.action = "deny"
            elif r.dport == "80":
                r.src = "192.0.2.1"
            else:
                continue
            edited.append(r)
        self.write(edited)
        self.apply("8443/tcp", "8080/tcp")
        self.assertEqual([r for r in self.read() if r.dport not in ("53", "any")], edited)
        self.apply(runtime="none")
        self.assertEqual(self.read(), edited)

    def test_mixed_bindings(self):
        self.network()
        self.publish("127.0.0.1:53:53/udp", "0.0.0.0:8001:81", "127.0.0.1:8888:88")
        self.apply("domain", "8000-8002/tcp")
        host = [r for r in self.managed() if not r.forward and r.src in ("0.0.0.0/0", "::/0")]
        self.assertCountEqual(host, [Rule("allow", "tcp", "53", v6=v) for v in (False, True)] +
                              [Rule("allow", "tcp", "8000:8002"), Rule("allow", "tcp", "8000", v6=True),
                               Rule("allow", "tcp", "8002", v6=True)])
        self.assertNotIn("warning:", self.apply("ssh"))

    def test_write_failure_keeps_previous_rules(self):
        self.apply("8000:8002/tcp")
        old = self.read()
        (self.d / "fail-8000").touch()
        output = self.apply("8000/tcp", "9000/tcp")
        self.assertEqual(output.count("warning:"), 1, output)
        self.assertTrue(all(r in self.read() for r in old))
        self.assertEqual(sum(r.dport == "9000" for r in self.read()), 2)

    def test_skipped_ban_blocks_only_dependent_allow(self):
        self.network()
        self.publish("8443:443", "8080:80")
        self.write([Rule("deny", "tcp", "8443", src="192.0.2.1")])
        (self.d / "skip-deny").touch()
        output = self.apply("8443/tcp", "8080/tcp")
        self.assertIn("warning:", output)
        self.assertEqual([r.dport for r in self.managed() if r.forward and r.dport != "any"], ["80"])

    def test_legacy_mark(self):
        self.network()
        self.publish("8443:443")
        self.apply("8443/tcp")
        tag = hex_encode("kiwi-stack " + (self.d / "state/ufw-id").read_text().strip())
        before = [replace(r, comment=tag) for r in self.read()]
        self.write(before)
        (self.d / "writes").unlink()
        self.apply("8443/tcp")
        self.assertFalse((self.d / "writes").exists())
        self.assertEqual(self.read(), before)
        self.apply(runtime="none")
        self.assertEqual(self.read(), [])

    def test_failed_delete_restores_rule_and_continues(self):
        self.apply("22/tcp", "8080/tcp")
        before = self.read()
        (self.d / "fail-reload-22").touch()
        output = self.apply()
        self.assertEqual(output.count("warning:"), 1, output)
        self.assertEqual(self.read(), before[:2])

    def test_edited_legacy_dns_source(self):
        self.apply("8080/tcp")
        tag = hex_encode("kiwi-stack " + (self.d / "state/ufw-id").read_text().strip())
        edited = Rule("allow", "udp", "53", tag, True, src="fd54::5/64", dst="fd54::3")
        self.write([edited] + self.read())
        self.apply("ssh")
        self.assertCountEqual([r.dport for r in self.read()], ["53", "22", "22"])
        self.assertIn(edited, self.read())

    @unittest.skipIf(UFWRule is StandIn, "ufw accepts non-contiguous IPv4 masks")
    def test_unreadable_source(self):
        own = Rule("deny", "any", "any", src="10.0.0.0/255.0.255.0", forward=True)
        self.write([own])
        self.assertIn("cannot read a rule", self.apply("ssh"))
        self.assertEqual(self.read(), [own])
        self.assertFalse((self.d / "writes").exists())

    def test_ufw_skipped_a_malformed_rule(self):
        # _read_rules ignores bad tuples. A write would drop them from the file.
        self.write([Rule("allow", "tcp", "80", src="192.0.2.1")])
        (self.d / "user.rules").write_text("### tuple ### allow tcp bad 0.0.0.0/0 any 0.0.0.0/0 in\n"
                                           "### tuple ### allow tcp 80 0.0.0.0/0 any 192.0.2.1 in\n")
        (self.d / "user6.rules").touch()
        output = self.apply("22/tcp", "80/tcp")
        self.assertEqual(output.count("warning:"), 1, output)
        self.assertEqual(self.managed(), [Rule("allow", "tcp", "22", v6=True)])
