import subprocess
import tempfile
import unittest
from pathlib import Path


class UfwPorts(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.rules = Path(work.name) / "rules"
        self.rules.touch()

    def apply(self, *ports, active=True):
        # A fresh shell each time. Stop at the next step so an empty list goes through the real apply too.
        subprocess.run(["bash", "-c", r'''
set -euo pipefail
. ./lib.sh
KS_STACK=1 KS_STACK_RUNTIME=podman KS_STACK_USER=kiwi KS_STATE_DIR=$1 active=$2
shift 2
KS_STACK_PORTS=("$@")
for step in ks_stack_snapshot ks_took ks_ensure_user ks_ensure_podman ks_app_tools ks_stack_host_prep ks_stack_hosts \
            ks_local_cache ks_stack_unpack ks_stack_install_cli ks_cache_near ks_firewall_trust_stack ks_firewall_trust_mesh \
            ks_firewall_lan ks_firewall_ra ks_vlans ks_time_service ks_time_sync_at_boot ks_time_servers; do
    eval "$step() { :; }"
done
ks_reload() { exit 0; }
systemctl() { return 1; }
ufw() {
    local rules=$KS_STATE_DIR/rules
    case $1 in
        status) echo "Status: $active" ;;
        show) [[ $2 == added ]]; cat "$rules" ;;
        allow)
            # UFW replaces a matching rule, even when only the comment or the action differs.
            awk -v p="$2" '($3 == "log" || $3 == "log-all" ? $4 : $3) != p' "$rules" > "$rules.tmp"
            echo "ufw allow $2${4:+ comment '$4'}" >> "$rules.tmp"
            mv "$rules.tmp" "$rules" ;;
        delete)
            shift
            local rule="ufw $1 $2${4:+ comment '$4'}"
            grep -Fxq "$rule" "$rules"
            { grep -Fxv "$rule" "$rules" || :; } > "$rules.tmp"
            mv "$rules.tmp" "$rules" ;;
        *) exit 1 ;;
    esac
}
ks_stack_apply
''', "apply", self.rules.parent, "active" if active else "inactive", *ports],
                       cwd=Path(__file__).resolve().parents[1], check=True)

    def test_shared_port_and_range(self):
        self.apply("443/tcp", "443/tcp", "443/udp", "2456-2458/udp")
        self.assertCountEqual([line.split()[2] for line in self.rules.read_text().splitlines()],
                              ["443/tcp", "443/udp", "2456:2458/udp"])
        self.apply("443/tcp")
        self.assertEqual([line.split()[2] for line in self.rules.read_text().splitlines()], ["443/tcp"])
        self.apply(active=False)
        self.assertTrue(self.rules.read_text())
        self.apply()
        self.assertEqual(self.rules.read_text(), "")

    def test_empty_list(self):
        self.apply("80/tcp", active=False)
        self.assertEqual(self.rules.read_text(), "")
        self.apply("80/tcp")
        self.assertTrue(self.rules.read_text())
        self.apply()
        self.assertEqual(self.rules.read_text(), "")

    def test_service_name(self):
        # UFW lists ssh/tcp by number.
        self.rules.write_text("ufw allow 22/tcp comment 'mine'\n")
        self.apply("ssh/tcp")
        self.assertEqual(self.rules.read_text(), "ufw allow 22/tcp comment 'mine'\n")

    def test_owners_rules(self):
        own = ("ufw allow 80/tcp\nufw deny log 81/tcp comment 'closed'\n"
               "ufw allow from 192.0.2.1 to any port 443 proto tcp\n")
        self.rules.write_text(own)
        self.apply("80/tcp", "81/tcp", "443/tcp", "22/tcp")
        lines = self.rules.read_text().splitlines()
        self.assertEqual(lines[:3], own.splitlines())
        self.assertCountEqual([line.split()[2] for line in lines[3:]], ["443/tcp", "22/tcp"])
        # The owner replaces one of our rules between applies.
        https = next(line for line in lines if line.startswith("ufw allow 443/tcp"))
        self.rules.write_text(own + https + "\nufw allow 22/tcp comment 'mine'\n")
        self.apply("22/tcp")
        self.apply()
        self.assertEqual(self.rules.read_text(), own + "ufw allow 22/tcp comment 'mine'\n")
