from dataclasses import dataclass, replace
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


# Debian ufw 0.36.2-9, common.py (UFWRule.match) and backend_iptables.py (set_rule).
# Keep separate rules for the two families, including the numeric ports of an application profile.
@dataclass
class UFWRule:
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
    forward: bool = False
    remove = False

    def set_v6(self, v6):
        self.v6 = v6

    def match(self, other):
        if self != replace(other, action=self.action, logtype=self.logtype, comment=self.comment):
            return 1
        if self.action != other.action or self.logtype != other.logtype:
            return -1
        return 0 if self.comment == other.comment else -2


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

    def get_rules(self):
        return [UFWRule(**r) for r in json.loads(Path("rules").read_text())]

    def use_ipv6(self):
        return not Path("no-ipv6").exists()

    def set_rule(self, rule, family):
        assert family == "both" and not rule.v6         # (it starts with IPv4)
        rules = self.get_rules()
        # A new comment after the first read, just before ufw compares the rules for deletion.
        if rule.remove and Path("edit").exists():
            rules[0].comment = hex_encode("mine")
            Path("edit").unlink()
        for v6 in (False, True) if self.use_ipv6() else (False,):
            rule.set_v6(v6)
            for old in rules:
                match = rule.match(old)
                if rule.remove:
                    if match == 0 or (match == -2 and not rule.comment):
                        rules.remove(old)
                        break
                elif match <= 0:
                    rules[rules.index(old)] = replace(rule)
                    break
            else:
                if not rule.remove:
                    rules.append(replace(rule))
        Path("rules").write_text(json.dumps([vars(r) for r in rules]))


class UfwPorts(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.d = Path(work.name)
        self.rules = self.d / "rules"
        self.write([])
        # The stand-in is on the test's own import path. The installed command uses isolated Python.
        package = self.d / "ufw"
        package.mkdir()
        (package / "__init__.py").touch()
        for name in ("common", "frontend", "util"):
            (package / (name + ".py")).write_text("from test_ufw import UFWRule, UFWFrontend, create_lock, hex_encode\n")
        (self.d / "lib.sh").write_text((ROOT / "lib.sh").read_text().replace("/usr/bin/python3 -I", "python3 -B"))

    def write(self, rules):
        self.rules.write_text(json.dumps([vars(r) for r in rules]))

    def read(self):
        return [UFWRule(**r) for r in json.loads(self.rules.read_text())]

    def apply(self, *ports, active=True, firewalld=False):
        # A fresh shell each time. Stop at the next step so an empty list goes through the real apply too.
        result = subprocess.run(["bash", "-c", r'''
set -eEuo pipefail
. ./lib.sh
KS_STACK=1 KS_STACK_RUNTIME=podman KS_STACK_USER=kiwi KS_STATE_DIR=$PWD/state KS_FAILED=$PWD/role.failed KS_LOG=$PWD/log
trap 'ks_fail $? $LINENO "$BASH_COMMAND"' ERR
active=$1 firewalld=$2
shift 2
KS_STACK_PORTS=("$@")
for step in ks_stack_snapshot ks_took ks_ensure_user ks_ensure_podman ks_app_tools ks_stack_host_prep ks_stack_hosts \
            ks_local_cache ks_stack_unpack ks_stack_install_cli ks_cache_near ks_firewall_trust_stack ks_firewall_trust_mesh \
            ks_firewall_lan ks_firewall_ra ks_vlans ks_time_service ks_time_sync_at_boot ks_time_servers; do
    eval "$step() { :; }"
done
ks_reload() { exit 0; }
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
    [[ $1 == status && $LC_ALL == C ]] || return 1
    echo "Status: $active"
    # If grep quits on the first line the writer fails under pipefail.
    if [[ -e large ]]; then seq 100000; fi
}
ks_stack_apply
''', "apply", "active" if active else "inactive", "yes" if firewalld else "no", *ports],
                                env=dict(PATH=os.environ["PATH"], LC_ALL="C.utf8", PYTHONPATH=str(ROOT / "tests")),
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
            expected.extend(UFWRule("allow", proto or "any", number, tag, v6) for v6 in (False, True))
        self.assertCountEqual(self.read(), expected)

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
        own = [UFWRule("allow", "tcp", "80"), UFWRule("deny", "tcp", "81", logtype="log"),
               UFWRule("deny", "tcp", "443"), UFWRule("allow", "tcp", "8443", hex_encode("mine"), True),
               UFWRule("reject", "tcp", "82", src="192.0.2.1"), UFWRule("limit", "tcp", "83", dst="192.0.2.2"),
               UFWRule("allow", "tcp", "22", dapp="OpenSSH"), UFWRule("allow", "udp", "51820"),
               UFWRule("deny", "tcp", "84,86:89", dapp="Some profile", v6=True),
               UFWRule("allow", "any", "53"), UFWRule("allow", "udp", "any", sport="123"),
               UFWRule("allow", "tcp", "90", direction="out"), UFWRule("deny", "udp", "2457", forward=True)]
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
        own = [UFWRule("allow", "tcp", "8080", src="192.0.2.1")]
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
        ban = [UFWRule("deny", "any", "any", src="198.51.100.7"), UFWRule("deny", "udp", "51820", src="198.51.100.8")]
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
