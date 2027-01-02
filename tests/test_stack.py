import fcntl
import os
from pathlib import Path
import signal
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
        self.cli.write_text((ROOT / "kiwi-stack").read_text().replace("/etc/kiwi-server/stack.env", str(d / "stack.env"))
                            .replace("/usr/local/bin/kiwi-stack", str(d / "bin/kiwi-stack")))
        self.cli.chmod(0o755)
        self.lib.write_text((ROOT / "lib.sh").read_text().replace("[[ $EUID -eq 0 ]]", "true")
                            .replace("/etc/containers/containers.conf.d/", str(d) + "/")
                            .replace("/etc/systemd/resolved.conf.d/", str(d) + "/")
                            .replace("/run/systemd/resolved.conf.d/", str(d) + "/")
                            .replace("/usr/local/bin/kiwi-stack", str(self.cli)))
        (d / "stack.sh").write_text("""
KS_VERSION=1 KS_HOSTNAME=test KS_STATE_DIR=$D KS_STACK_ENV=$D/stack.env KS_LOG=$D/log KS_FAILED=$D/failed
ks_silence() { :; }
ks_trust_ca() { :; }
ks_apt_proxy() { :; }
ks_stack_waits() { :; }
ks_stack_apply() {
    echo apply >> "$D/calls"
    if flock -n "$KS_APPLY_LOCK" true; then echo unlocked >> "$D/calls"; fi
}
""")

    def command(self, *args, **kwargs):
        return subprocess.run(args, env=self.env, cwd=self.d, text=True, capture_output=True, timeout=5, **kwargs)

    def test_bundle_order(self):
        with (self.d / 'stack.sh').open('a') as bundle:
            bundle.write('ks_apt_proxy() { echo proxy >> "$D/calls"; }\nks_trust_ca() { echo trust >> "$D/calls"; }\n')
        self.command(self.cli, "apply", self.d, check=True)
        self.assertEqual(self.calls.read_text().splitlines(), ["proxy", "trust", "apply"])

    def test_settings_of_ipv6_on_a_kernel_without_it(self):
        """`docker` and `podman` create no container that names a setting the kernel does not have."""
        yml = 'services:\n  km-vpn:\n    sysctls:\n      - net.ipv4.ip_forward=1\n      - net.ipv6.conf.all.forwarding=1\n    environment:\n      - A=net.ipv6.x\n'
        unit = "[Container]\nSysctl=net.ipv4.ip_forward=1\nSysctl=net.ipv6.conf.all.disable_ipv6=0\n\n[Service]\nRestart=always\n\n"
        plain = "[Container]\nImage=x\n"
        (self.d / "yml").write_text(yml)
        (self.d / "unit").write_text(unit)
        (self.d / "plain").write_text(plain)
        script = """. "$KIWI_STACK_LIB"; declare -A KS_FILES; KS_STACK_QUADLETS=(km-vpn.container km-x.container)
KS_IPV6_DISABLE=$D/disable
KS_FILES[stack/docker-compose.yml]=$(base64 -w0 < yml); KS_FILES[quadlet/km-vpn.container]=$(base64 -w0 < unit); KS_FILES[quadlet/km-x.container]=$(base64 -w0 < plain)
set -e; KS_IPV6_SETTINGS=$1 ks_without_ipv6
for k in stack/docker-compose.yml quadlet/km-vpn.container quadlet/km-x.container; do ks_content "$k"; echo "--"; done"""
        for there, want in ((str(self.d), yml + "--\n" + unit + "--\n" + plain + "--\n"), (str(self.d / "none"), "".join(
                line for line in (yml + "--\n" + unit + "--\n" + plain + "--\n").splitlines(True)
                if "=net.ipv6" not in line.replace("A=net", "") and "- net.ipv6" not in line))):
            got = self.command("bash", "-c", script, "test", there)
            self.assertEqual((got.returncode, got.stdout), (0, want), got.stderr)

    def test_without_ipv6(self):
        yml = """services:
  vpn:
    environment:
      ipv6_address: "keep me"
      URL: "http://[fd54::3]/"
    sysctls:
      - net.ipv4.ip_forward=1
      - "net.ipv6.conf.all.forwarding=1"
    networks:
      local:
        ipv4_address: 172.31.9.2
        ipv6_address: 'fd54::2'
        aliases: [vpn]
  proxy:
    sysctls:
    - net.ipv6.conf.default.disable_ipv6=0
    - net.ipv4.ip_nonlocal_bind=1
networks:
  local:
    name: knet
    driver: bridge
    enable_ipv6: true
    driver_opts:
      com.docker.network.enable_ipv6: "true"
      com.docker.network.driver.mtu: "1376"
    ipam:
      driver: default
      config:
        - subnet: 172.31.9.0/24
          gateway: 172.31.9.1
          ip_range: 172.31.9.128/25    # keep this
        - subnet: "fd54::/64"
          gateway: fd54::1
          ip_range: fd54::8000/113
  more:
    external: true
"""
        network = """[Network]
NetworkName=knet
IPv6=true
Subnet=172.31.9.0/24
Subnet=fd54::/64
Gateway=172.31.9.1
Gateway=fd54::1
IPRange=172.31.9.128/25
IPRange=fd54::8000/113
Options=mtu=1376
"""
        unit = """[Container]
IP=172.31.9.2
IP6=fd54::2
Network=stack.network:ip=172.31.9.2,ip6=fd54::2,alias=vpn
Sysctl=net.ipv6.conf.all.forwarding=1
Environment="URL=http://[fd54::3]/"
"""
        raw = {'docker-compose.yml': yml, 'quadlets/stack.network': network, 'quadlets/app.container': unit}
        (self.d / 'quadlets').mkdir()
        for path, data in raw.items():
            (self.d / path).write_text(data)
        script = r'''. "$KIWI_STACK_LIB"
            set -euo pipefail
            KS_STACK_QUADLETS=(stack.network app.container)
            if [[ $1 == embedded ]]; then
                KS_FILES[stack/docker-compose.yml]=$(base64 -w0 < docker-compose.yml)
                for q in "${KS_STACK_QUADLETS[@]}"; do KS_FILES[quadlet/$q]=$(base64 -w0 < "quadlets/$q"); done
            else KS_BUNDLE_DIR=$D; fi
            ks_without_ipv6
            ks_without_ipv6
            for key in stack/docker-compose.yml quadlet/stack.network quadlet/app.container; do ks_content "$key"; done'''
        whole = yml + network + unit
        four = ''.join(line for line in whole.splitlines(True) if not any(
            key in line for key in ('net.ipv6.', "ipv6_address: '", '    enable_ipv6: true', 'IPv6=true',
                                    'subnet: "fd54', 'gateway: fd54', 'ip_range: fd54', '=fd54::/64',
                                    'Gateway=fd54', 'IPRange=fd54', 'IP6=')))
        four = four.replace(',ip6=fd54::2', '').replace('"true"', '"false"')
        for source in ('bundle', 'embedded'):
            for state in ('missing', 'disabled', 'enabled'):
                with self.subTest(source=source, state=state):
                    (self.d / 'disable').write_text('1\n' if state == 'disabled' else '0\n')
                    self.env.update(KS_IPV6_SETTINGS=str(self.d / 'absent' if state == 'missing' else self.d),
                                    KS_IPV6_DISABLE=str(self.d / 'disable'))
                    got = self.command('bash', '-c', script, 'test', source)
                    self.assertEqual(got.returncode, 0, got.stderr)
                    self.assertEqual(got.stdout, whole if state == 'enabled' else four)
                    self.assertEqual(got.stderr.count('The stack will use IPv4 only.'), int(state != 'enabled'))
                    self.assertEqual(raw, {path: (self.d / path).read_text() for path in raw})

    def test_mixed_sysctls(self):
        unit = """[Container]
Sysctl=net.ipv4.ip_forward=1 net.ipv6.conf.all.forwarding=1
Sysctl=net.ipv6.conf.all.disable_ipv6=0 net.ipv4.ip_nonlocal_bind=1
Network=stack.network:ip6=fd54::2,alias=db
"""
        (self.d / 'quadlets').mkdir()
        (self.d / 'quadlets/app.container').write_text(unit)
        got = self.command('bash', '-c', r''' . "$KIWI_STACK_LIB"
            KS_BUNDLE_DIR=$D KS_STACK_QUADLETS=(app.container)
            KS_IPV6_SETTINGS=$D/none ks_without_ipv6
            ks_content quadlet/app.container
        ''')
        self.assertEqual(got.stdout, '[Container]\nSysctl=net.ipv4.ip_forward=1\n'
                                     'Sysctl=net.ipv4.ip_nonlocal_bind=1\nNetwork=stack.network:alias=db\n')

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
        self.calls.write_text("")
        result = self.command(*args)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.calls.read_text().splitlines(), ["apply"])

    def test_agent_fd(self):
        # With the file open but unlocked, apply must take the lock itself. With it locked, it must not wait.
        for take in (":", "flock 9"):
            self.check_apply("bash", "-c", f'exec 9>>"$KS_APPLY_LOCK"; {take} && exec "$@"', "agent", self.cli, "apply", self.d)

    def test_agent_parent(self):
        self.check_apply("flock", "--close", self.lock, self.cli, "apply", self.d)
        with self.lock.open("a") as parent:
            self.check_apply(self.cli, "apply", self.d)
            fcntl.flock(parent, fcntl.LOCK_EX)
            self.check_apply(self.cli, "apply", self.d)
            self.assertNotEqual(self.command("flock", "-n", self.lock, "true").returncode, 0)

    def test_apply_child(self):
        # The second apply sees its ancestor's lock. The sleep keeps tee's pipe open past both applies.
        with (self.d / "stack.sh").open("a") as bundle:
            bundle.write("""
ks_stack_apply() {
    if flock -n "$KS_APPLY_LOCK" true; then echo unlocked >> "$D/calls"; fi
    echo "${INNER:-outer}" >> "$D/calls"
    if [[ -z ${INNER:-} ]]; then
        INNER=inner "$D/kiwi-stack" apply "$D"
        sleep 60 &
        echo $! > "$D/child"
    fi
}
""")
        # Waiting for EOF on captured output would also wait for the sleep and hide a leaked lock.
        with subprocess.Popen([self.cli, "apply", self.d], env=self.env, stdout=subprocess.DEVNULL,
                              start_new_session=True) as apply:
            try:
                self.assertEqual(apply.wait(timeout=5), 0)
                self.assertEqual(self.calls.read_text().splitlines(), ["outer", "inner"])
                child = int((self.d / "child").read_text())
                os.kill(child, 0)
                self.command("flock", "-n", self.lock, "true", check=True)
                self.assertFalse(any(fd.resolve() == self.lock for fd in Path(f"/proc/{child}/fd").iterdir()))
            finally:
                if (self.d / "child").exists() or apply.poll() is None:
                    os.killpg(apply.pid, signal.SIGTERM)

    def test_apply_failure(self):
        self.env["KS_APPLY_LOCK"] = self.d / "run/lock/apply"
        with (self.d / "stack.sh").open("a") as bundle:
            bundle.write('ks_stack_apply() { ks_say "trying"; bash -c "exit 42"; echo continued; }\n')
        result = self.command(self.cli, "apply", self.d)
        self.assertEqual(result.returncode, 42, result.stderr)
        self.assertNotIn("continued", result.stdout)
        self.assertIn("exit 42", (self.d / "log").read_text())
        self.assertIn("function: ks_stack_apply", (self.d / "failed").read_text())
        self.assertFalse((self.d / "stack.applied").exists())
        with (self.d / "stack.sh").open("a") as bundle:
            bundle.write('ks_stack_apply() { :; }; ks_stack_waits() { ks_not_up "waiting"; }\n')
        result = self.command(self.cli, "apply", self.d)
        self.assertEqual(result.returncode, 76)
        self.assertFalse((self.d / "failed").exists())
        self.assertTrue((self.d / "stack.applied").exists())

    def test_large_files(self):
        # More than a pipe can hold after the first match. Make a short read visible in base64's stderr too.
        script = r"""
set -eEuo pipefail
trap '' PIPE
. "$KIWI_STACK_LIB"
KS_STACK_DIR=$D/stack KS_STACK_USER=root KS_STACK_ENV=$D/stack.env KS_STACK_RUNTIME=docker
KS_STACK_UNITS=(app.timer) KS_STACK_FILES=()
many() { awk 'BEGIN {for (i=0; i<50000; i++) print "Image=another-image"}'; }
KS_FILES[quadlet/app.container]=$({ echo Image=app; many; } | base64 -w0)
KS_FILES[kiwi-stack]=$({ cat "$D/kiwi-stack"; many; } | base64 -w0)
KS_FILES[unit/app.timer]=$({ echo OnCalendar=daily; many; } | base64 -w0)
ks_content quadlet/app.container | ks_unit_image
for f in chown ks_stack_preflight ks_stack_backup_first ks_stack_remember ks_stack_folders ks_stack_names ks_stack_drop_old; do
    eval "$f() { :; }"
done
ks_timer() { cat >/dev/null; echo "timer $1"; }
ks_file() { exit 2; }
ks_stack_compare() { exit 0; }
ks_stack_unpack
"""
        result = self.command("bash", "-c", script)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.splitlines(), ["app", "timer app.timer"])
        self.assertEqual(result.stderr, "")
        (self.d / "fstab").write_text(f"/dev/missing {self.d} ext4 defaults 0 0\n")
        result = self.command("bash", "-c", script)
        self.assertEqual(result.returncode, 1)
        self.assertIn("is not mounted", result.stderr)
        self.assertNotIn("base64", result.stderr)

    def stack(self, runtime):
        self.calls.write_text("")
        (self.d / "docker-compose.yml").touch()
        (self.d / "stack.env").write_text("STACK_RUNTIME=" + runtime + """
STACK_DIR=$D STACK_PREFIX=kn STACK_SERVICES= STACK_UNITS="kn-late.service kn-mesh.service"
STACK_IMAGES=app:new STACK_AUTO_UPDATE=off
systemctl() {
    case $1 in
        show) if [[ $5 == kn-mesh.service ]]; then echo "shutdown.target kiwi-stack.service"; fi ;;
        is-active) echo inactive ;;
        start|restart) echo "$*" >> "$D/calls"; [[ $* != "start ${FAIL_START:-}" ]] ;;
    esac
}
docker() {
    case $1 in
        compose) echo "$4" >> "$D/calls" ;;
        images) echo "a app old"; echo "b app new" ;;
        image) echo a ;;
        inspect) [[ $4 != kn-gone ]] && echo exited ;;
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
                self.calls.write_text("")
                self.env["FAIL_START"] = "kn-mesh.service"
                result = self.command(self.cli, "start", check=True)
                del self.env["FAIL_START"]
                self.assertIn("kn-mesh.service did not start", result.stderr)
                self.assertEqual(self.calls.read_text().splitlines(), ["start kn-mesh.service", start,
                                 "restart --no-block kn-late.service", "restart --no-block kn-mesh.service"])

    def test_ready_and_lease_list_with_states(self):
        """With docker both said `docker_state: command not found` and no state."""
        for runtime, states in (("podman", ("inactive", "inactive")), ("docker", ("exited", "missing"))):
            for verb, name in (("ready", "STACK_READY"), ("lease", "STACK_LEASED")):
                with self.subTest(runtime=runtime, verb=verb):
                    self.stack(runtime)
                    with open(self.d / "stack.env", "a") as fh:
                        fh.write(f'{name}="kn-app kn-gone"\n')
                    result = self.command(self.cli, verb, "list")
                    self.assertEqual((result.returncode, result.stderr), (0, ""))
                    self.assertEqual(result.stdout.split(), ["kn-app", states[0], "kn-gone", states[1]])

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
                        self.assertEqual(result.returncode, 1)
                        self.assertEqual(self.calls.read_text(), "")
                        self.assertIn("usage:", result.stderr)

    def test_stack_only_missing_image(self):
        self.stack("podman")
        result = self.command("bash", "-c", r'''
set -euo pipefail
. "$KIWI_STACK_LIB"
KS_STACK_ENV=$D/stack.env KS_STACK_RUNTIME=podman KS_STACK_IMAGES=(here gone)
podman() { [[ $* == "image exists here" ]]; }
ks_stack_snapshot() { exit 2; }
if ks_stack_parts_ready; then exit 3; fi
''')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("gone", result.stdout)

    def test_stack_only_during_backup(self):
        # Podman backs up before taking the lock. Docker already holds it when it pulls.
        self.stack("podman")
        with (self.d / "stack.env").open("a") as settings:
            settings.write("""
STACK_AUTO_UPDATE=registry STACK_IMAGES=
podman() {
    case "$1 ${2:-}" in
        "auto-update --dry-run") echo "kn-app.service app:new pending" ;;
        "auto-update --format") echo update >> "$D/calls" ;;
    esac
}
""")
        (self.d / "kiwi").mkdir()
        backup = self.d / "kiwi/backup.sh"
        backup.write_text("""#!/usr/bin/env bash
set -euo pipefail
[[ ! -e /proc/$$/fd/8 ]] || echo leaked >> "$D/calls"
exec 8>"$KS_APPLY_LOCK"
if ! flock -n 8; then echo "$1 under lock" >> "$D/calls"; exit 0; fi
echo "$1" >> "$D/calls"
. "$KIWI_STACK_LIB"
KS_STACK_ENV=$D/stack.env KS_STACK_RUNTIME=podman KS_STACK_DIR=$D KS_PENDING=$D/restart-pending
systemctl() { [[ $1 == restart ]]; }
for f in ks_stack_snapshot ks_stack_hosts ks_stack_unpack ks_reload ks_stack_units_before ks_stack_verify ks_stack_stay ks_stack_ready ks_stack_leased ks_stack_units_after ks_stack_old_images; do
    eval "$f() { :; }"
done
ks_stack_verified() { echo applied >> "$D/calls"; }
ks_stack_parts
""")
        backup.chmod(0o755)
        result = self.command(self.cli, "update", check=True)
        self.assertIn("an apply ran during the backup", result.stdout)
        self.assertEqual(self.calls.read_text().splitlines()[:4], ["backup", "applied", "backup under lock", "update"])

    def test_role_failure(self):
        self.stack('docker')
        script = self.d / 'role.sh'
        script.write_text('''set -euo pipefail
. "$KIWI_STACK_LIB"
KS_STACK=1 KS_VERSION=1 KS_ROLE=node KS_HOSTNAME=test KS_TARGET=debian KS_MARKER=$D/done
KS_STACK_ENV=$D/stack.env KS_STACK_DIR=$D KS_STACK_RUNTIME=docker KS_LOG=$D/log KS_STATE_DIR=$D KS_FAILED=$D/failed
KS_PENDING=$D/restart-pending KS_STACK_IMAGES=()
for f in ks_silence ks_stack_snapshot ks_stack_hosts ks_stack_unpack ks_reload ks_stack_units_before ks_docker_runs; do
    eval "$f() { :; }"
done
ks_docker_up() { false; echo continued > "$D/wrong"; }
chmod() {
    if [[ $2 == "$KS_LOG" ]]; then stat -c %a "$2" > "$D/first-mode"; fi
    command chmod "$@"
}
ks_main --force --stack-only
''')
        with subprocess.Popen(['flock', self.lock, 'sh', '-c', 'echo ready; read done'],
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as holder:
            self.assertEqual(holder.stdout.readline(), b'ready\n')
            self.assertEqual(self.command('bash', script).returncode, 75)
            self.assertEqual(script.stat().st_mode & 0o777, 0o600)
            holder.communicate(timeout=5)
        result = self.command('bash', script)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn('ks_docker_up', (self.d / 'failed').read_text())
        self.assertEqual((self.d / 'first-mode').read_text().strip(), '600')
        self.assertFalse((self.d / 'wrong').exists() or (self.d / 'done').exists())

    def test_docker_stack_only(self):
        self.stack('docker')
        result = self.command('bash', '-c', '''set -euo pipefail
. "$KIWI_STACK_LIB"
KS_STACK_ENV=$D/stack.env KS_STACK_RUNTIME=docker KS_STACK_IMAGES=(here gone)
docker() { [[ $* == "image inspect here" ]]; }
ks_stack_parts_ready
''')
        self.assertEqual(result.returncode, 1)
        self.assertIn("gone", result.stdout)

    def test_inner_twice(self):
        # The table of the stack's network is set before anything starts, and once more when the networks are made.
        for path in ('ks_stack_apply', 'ks_stack_parts'):
            result = self.command('bash', '-c', '''set -euo pipefail
. "$KIWI_STACK_LIB"
KS_STACK=1 KS_STACK_USER=app KS_STACK_DIR=$D KS_STACK_PORTS=() KS_STACK_MODULES=(app) KS_STACK_RUNTIME=podman
for f in ks_stack_snapshot ks_took ks_ensure_user ks_ensure_podman ks_app_tools ks_stack_host_prep ks_stack_hosts ks_local_cache \\
    ks_stack_install_cli ks_cache_near ks_firewall_trust_stack ks_firewall_trust_mesh ks_firewall_lan ks_firewall_ra \\
    ks_vlans ks_time_service ks_time_sync_at_boot ks_time_servers ks_reload ks_stack_units_before ks_stack_pull ks_pull_waits \\
    ks_stack_units ks_enable ks_say ks_podman_network_due; do eval "$f() { :; }"; done
ks_podman_network_due() { return 1; }
systemctl() { return 1; }
ks_stack_unpack() { echo files; }; ks_firewall_inner() { echo "inner $*"; }
ks_apply_whole() { echo start; }; ks_stack_verify() { exit 0; }
"$1"
''', 'test', path)
            self.assertEqual((result.returncode, result.stdout.split("\n")), (0, ['files', 'inner ', 'start', 'inner settled', '']), result.stderr)

    def test_stopped(self):
        # Both Podman paths see the same three changes. Only the ordinary app starts.
        for path in ('ks_stack_apply', 'ks_stack_parts'):
            result = self.command('bash', '-c', '''set -euo pipefail
. "$KIWI_STACK_LIB"
KS_STACK=1 KS_STACK_USER=app KS_STACK_DIR=$D KS_STACK_PORTS=() KS_STACK_MODULES=(app) KS_STACK_RUNTIME=podman
KS_SLEEPING=$D KS_RINGS_STOPPED=$D
touch idle home
for f in ks_stack_snapshot ks_took ks_ensure_user ks_ensure_podman ks_app_tools ks_stack_host_prep ks_stack_hosts ks_local_cache \
    ks_stack_unpack ks_stack_install_cli ks_cache_near ks_firewall_trust_stack ks_firewall_trust_mesh ks_firewall_inner ks_firewall_lan ks_firewall_ra \
    ks_vlans ks_time_service ks_time_sync_at_boot ks_time_servers ks_reload ks_stack_units_before ks_stack_pull ks_pull_waits \
    ks_stack_units ks_enable ks_stack_names_now ks_stack_images_now ks_stack_leave ks_say; do eval "$f() { :; }"; done
"$D/kiwi-stack"() { :; }
ks_stack_restart_due() { echo idle; echo kn-tang-home; echo app; }
systemctl() { if [[ $1 == restart ]]; then echo "$2"; fi; }
ks_stack_tls_reload() { exit 0; }
"$1"
'''.replace('"$D/kiwi-stack"()', str(self.cli) + '()'), 'test', path)
            self.assertEqual((result.returncode, result.stdout), (0, 'app.service\n'), result.stderr)
