import fcntl
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]


class Stack(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.d = d = Path(tmp.name)
        self.lock = d / "apply.lock"
        self.calls = d / "calls"
        self.cli = d / "kiwi-stack"
        self.lib = d / "lib.sh"
        self.env = dict(PATH=os.environ["PATH"], D=d, KIWI_STACK_LIB=self.lib, KS_APPLY_LOCK=self.lock,
                        KS_APPLY_LOCK_WAIT="0", KS_APPLIED=d / "run/applied", KS_STARTS_LOCK=d / "starts.lock",
                        KS_FSTAB=d / "fstab", KS_CONF_BEFORE=d / "before", KS_IMAGES_STATE=d / "images",
                        KS_POSTPONED=d / "postponed", KS_NOT_UPDATED=d / "not-updated", KS_WENT_BACK=d / "went-back")
        # As in check.sh, run without root and keep the installed files in the test's own folder.
        self.cli.write_text((ROOT / "kiwi-stack").read_text().replace("/etc/kiwi-server/stack.env", str(d / "stack.env")))
        self.cli.chmod(0o755)
        self.lib.write_text((ROOT / "lib.sh").read_text().replace("[[ $EUID -eq 0 ]]", "true")
                            .replace("/usr/local/bin/kiwi-stack", str(self.cli)))
        (d / "stack.sh").write_text("""
KS_VERSION=1 KS_HOSTNAME=test KS_STATE_DIR=$D KS_STACK_ENV=$D/stack.env KS_LOG=$D/log KS_FAILED=$D/failed
ks_silence() { :; }
ks_trust_ca() { :; }
ks_stack_waits() { :; }
ks_stack_apply() {
    echo apply >> "$D/calls"
    if flock -n "$KS_APPLY_LOCK" true; then echo unlocked >> "$D/calls"; fi
}
""")

    def command(self, *args, **kwargs):
        return subprocess.run(args, env=self.env, cwd=self.d, text=True, capture_output=True, timeout=5, **kwargs)

    def test_manual_apply(self):
        # A sibling holds the lock. Having the same file open does not make it ours.
        with self.lock.open("a") as other, subprocess.Popen(
            ["flock", self.lock, "sh", "-c", "echo ready; read done"], stdin=subprocess.PIPE, stdout=subprocess.PIPE
        ) as holder:
            self.assertEqual(holder.stdout.readline(), b"ready\n")
            result = self.command(self.cli, "apply", self.d, pass_fds=(other.fileno(),))
            self.assertFalse(self.calls.exists(), result.stdout)
            self.assertEqual(result.returncode, 75)
            self.assertIn("wait", result.stderr)
            with subprocess.Popen([self.cli, "apply", self.d], env=dict(self.env, KS_APPLY_LOCK_WAIT="3"),
                                  text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE) as waiting:
                self.assertIn("waiting", waiting.stderr.readline())
                self.assertFalse(self.calls.exists())
                holder.communicate(timeout=5)
                out, err = waiting.communicate(timeout=5)
                self.assertEqual(waiting.returncode, 0, out + err)
        self.assertEqual(self.calls.read_text().splitlines(), ["apply"])
        self.command("flock", "-n", self.lock, "true", check=True)

    def check_apply(self, *args):
        result = self.command(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls.read_text().splitlines(), ["apply"])

    def test_agent_fd(self):
        self.check_apply("bash", "-c", 'exec 9>>"$KS_APPLY_LOCK"; flock 9 && exec "$@"', "agent", self.cli, "apply", self.d)

    def test_agent_parent(self):
        with self.lock.open("a") as parent:
            fcntl.flock(parent, fcntl.LOCK_EX)
            self.check_apply(self.cli, "apply", self.d)
            self.assertNotEqual(self.command("flock", "-n", self.lock, "true").returncode, 0)

    def stack(self, runtime):
        self.calls.write_text("")
        (self.d / "docker-compose.yml").touch()
        (self.d / "stack.env").write_text("STACK_RUNTIME=" + runtime + """
STACK_DIR=$D STACK_PREFIX=kn STACK_SERVICES= STACK_UNITS="kn-late.service kn-mesh.service"
STACK_IMAGES=app:new STACK_AUTO_UPDATE=off
systemctl() {
    case $1 in
        show) if [[ $5 == kn-mesh.service ]]; then echo "shutdown.target kiwi-stack.service"; fi ;;
        start|restart) echo "$*" >> "$D/calls" ;;
    esac
}
docker() {
    case $1 in
        compose) echo "$4" >> "$D/calls" ;;
        images) echo "a app old"; echo "b app new" ;;
        image) echo a ;;
        rmi) echo "$*" >> "$D/calls" ;;
    esac
}
podman() { docker "$@"; }
logger() { :; }
""")

    def test_start(self):
        for runtime, start in (("podman", "start kiwi-stack.target"), ("docker", "up")):
            with self.subTest(runtime=runtime):
                self.stack(runtime)
                self.command(self.cli, "start", check=True)
                self.assertEqual(self.calls.read_text().splitlines(), ["start kn-mesh.service", start, "restart --no-block kn-late.service"])

    def test_old_images(self):
        for runtime in ("podman", "docker"):
            for args in (("--help",), ("--dry-run",), ("typo",), ("quiet", "extra"), (), ("quiet",), ("room",)):
                with self.subTest(runtime=runtime, args=args):
                    self.stack(runtime)
                    result = self.command(self.cli, "old-images", *args)
                    if args in ((), ("quiet",), ("room",)):
                        self.assertEqual(result.returncode, 0, result.stderr)
                        self.assertEqual(self.calls.read_text(), "rmi app:old\n")
                    else:
                        self.assertEqual(self.calls.read_text(), "")
                        self.assertIn("usage:", result.stderr)

    def test_stack_only_during_backup(self):
        self.stack("docker")
        (self.d / "kiwi").mkdir()
        backup = self.d / "kiwi/backup.sh"
        backup.write_text("""#!/bin/bash
set -euo pipefail
exec 8>"$KS_APPLY_LOCK"
if ! flock -n 8; then echo "$1 under lock" >> "$D/calls"; exit 0; fi
echo "$1" >> "$D/calls"
. "$KIWI_STACK_LIB"
KS_STACK_ENV=$D/stack.env KS_STACK_RUNTIME=docker KS_STACK_DIR=$D
for f in ks_stack_snapshot ks_stack_hosts ks_stack_unpack ks_reload ks_stack_units_before ks_docker_runs ks_stack_verify ks_stack_stay ks_stack_ready ks_stack_leased ks_stack_units_after ks_stack_old_images; do
    eval "$f() { :; }"
done
ks_docker_up() { KS_TOUCHED=(kn-app); }
ks_stack_verified() { echo applied >> "$D/calls"; }
ks_stack_parts
""")
        backup.chmod(0o755)
        self.command(self.cli, "update", check=True)
        self.assertEqual(self.calls.read_text().splitlines()[:4], ["backup", "applied", "backup under lock", "up"])
