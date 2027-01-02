"""A change of the container runtime copies the named volumes: ks_stack_unpack with stand-ins for docker, podman and systemctl. Runs
without root. Every folder of the machine that lib.sh names lies in a temporary one, and no other program of the machine is
found than those of TOOLS: no firewall, no service, no package. What the stand-ins do was measured on Docker 29.10 and
Podman 5.4 (29 Dec 2026)."""
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
TOOLS = """bash sh awk sed grep cat cp mv mkdir rmdir rm ln touch chmod install find sort uniq xargs sha256sum cut tr head tail date stat df du readlink mktemp
sync timeout base64 env flock ps paste wc id seq tee dirname basename cmp comm printf sleep true false ls od""".split()
with tempfile.TemporaryDirectory() as d:
    # (a container on a machine with SELinux shows its files' labels among the xattrs, and takes none)
    (Path(d) / "a").write_text("")
    XATTRS = not subprocess.run(["cp", "--preserve=xattr", d + "/a", d + "/b"], stderr=subprocess.DEVNULL).returncode
AWK = shutil.which("mawk") or "awk"     # (Debian's, which takes less than the other)
RUNTIME = r"""#!/bin/bash
# docker, podman. ME.known/NAME: a volume (what is in it: driver, number of options, folder). ME.labels/NAME. ME.mounts: container, state, type, name, folder.
# ME.images: those it has. A command to docker starts it when its socket listens
me=${0##*/} root=$(cat "$T/${0##*/}.root") last=${!#}
if [[ $me == docker && ! -s $T/docker.on ]]; then
    [[ -s $T/on.docker.socket ]] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
    systemctl start docker.service
fi
[[ ! -e $T/$me.fails || "$1 ${2:-}" != "$(cat "$T/$me.fails")" ]] || exit 1
echo "$me $*" >> "$T/calls"
case "$1 ${2:-}" in
    "info "*) if [[ $me == docker ]]; then echo "${root%/volumes}"; else echo "$root"; fi ;;
    "volume ls") if [[ $* == *--filter* ]]; then cd "$T/$me.labels"; grep -lsx -- "${last#label=}" * || true; else ls "$T/$me.known"; fi ;;
    "volume inspect") [[ -e $T/$me.known/$last ]] || exit 1
                      if [[ -s $T/$me.known/$last ]]; then cat "$T/$me.known/$last"; else echo "local 0 $root/$last/_data"; fi ;;
    "volume create") : > "$T/$me.known/$last"; while (( $# > 1 )); do [[ $1 != --label ]] || echo "$2" >> "$T/$me.labels/$last"; shift; done
                     mkdir -p "$root/$last/_data"; chmod 755 "$root/$last/_data" ;;
    "volume rm") ! grep -qF "$root/$last/_data" "$T/$me.mounts" || exit 2
                 at=$(mktemp -d "$T/removed/$last.XXXX"); mv -T "$root/$last" "$at/volume"; mv "$T/$me.known/$last" "$at/known"; [[ ! -e $T/$me.labels/$last ]] || mv "$T/$me.labels/$last" "$at/labels" ;;
    "ps -aq") cut -f1 "$T/$me.mounts" | sort -u ;;
    "container inspect") sed 's|^|/|' "$T/$me.mounts" ;;
    "ps -q"|"ps --format") awk -F'\t' '$2 == "running" {print $1}' "$T/$me.mounts" | sort -u ;;
    "stop "*) sed -i "s/^$last\trunning/$last\texited/" "$T/$me.mounts" ;;
    "rm "*) sed -i "/^$last\texited/d" "$T/$me.mounts" ;;
    "image exists"|"image inspect") grep -qxF -- "$last" "$T/$me.images" ;;
    "pull "*) [[ ! -e $T/registry.off ]] || { echo "pinging container registry: i/o timeout" >&2; exit 1; }; echo "$last" >> "$T/$me.images" ;;
esac
"""
SYSTEMCTL = r"""#!/bin/bash
# on.UNIT: it runs, enabled.UNIT: it starts at boot. Docker sets its forwarding policy when it starts, and starts the containers of auto.docker
echo "systemctl $*" >> "$T/calls"
start() { if [[ $1 == docker.service && ! -s $T/docker.on ]]; then echo 1 > "$T/docker.on"; echo DROP > "$T/iptables.policy"; cat "$T/auto.docker" >> "$T/docker.mounts" 2>/dev/null; fi; echo 1 > "$T/on.$1"; }
stop() { : > "$T/on.$1"; if [[ $1 == docker.service ]]; then : > "$T/docker.on"; sed -i 's/\trunning\t/\texited\t/' "$T/docker.mounts"; fi; }
now=0 verb='' units=()
for a in "$@"; do case $a in --now) now=1 ;; -*) ;; *) if [[ -z $verb ]]; then verb=$a; else units+=("$a"); fi ;; esac; done
for u in "${units[@]}"; do
    case $verb in
        is-active) if [[ $u == docker.service ]]; then [[ -s $T/docker.on ]]; else [[ -s $T/on.$u ]]; fi || exit 3 ;;
        is-enabled) [[ -s $T/enabled.$u ]] || exit 1 ;;
        enable) echo 1 > "$T/enabled.$u"; (( ! now )) || start "$u" ;;
        disable) : > "$T/enabled.$u"; (( ! now )) || stop "$u" ;;
        start) start "$u" ;;
        stop) stop "$u"; s=${u%.service}; sed -i "s/^$s\trunning/$s\texited/" "$T/podman.mounts" ;;
    esac
done
exit 0
"""
IPTABLES = r"""#!/bin/bash
at=$T/${0##*/}.policy
case $1 in -S) echo "-P FORWARD $(cat "$at")"; echo "-A FORWARD -j OTHER" ;; -P) echo "$3" > "$at" ;; esac
"""
STACK = r"""#!/bin/bash
# the installed kiwi-stack: a stop makes Redis write its data, and removes the containers but those of stays.up. started: the files it started with
[[ $1 != st* && $1 != ready ]] || echo "stack $*" >> "$T/calls"
rt=$(sed -n 's/^STACK_RUNTIME=//p' "$T/fs/etc/kiwi-server/stack.env")
case $1 in
    stop) for c in $(cut -f1 "$T/$rt.mounts" | grep '^kn-' | sort -u); do grep -qsx "$c" "$T/stays.up" || sed -i "/^$c\t/d" "$T/$rt.mounts"; done
          [[ ! -d $(cat "$T/$rt.root")/cache/_data ]] || echo saved > "$(cat "$T/$rt.root")/cache/_data/text" ;;
    start) (cd "$T/Docker" && sha256sum docker-compose.yml app/* kiwi/backup.sh 2>/dev/null; cd "$T/fs/etc/systemd/system" && sha256sum kn-*.service 2>/dev/null) > "$T/started" ;;
esac
exit 0
"""
PASTE = """  kn-paste:
    image: paste
    volumes:
    - paste_data:/srv/data
    - ./kn-paste/conf.php:/srv/cfg/conf.php:ro
    - /srv/files:/files
"""
COMPOSE = "# kiwi-server stack\nservices:\n" + PASTE + """  kn-db:
    image: db
    volumes:
    - "db_data:/var/lib/db"
  kn-cache:
    image: cache
    volumes:
    - cache:/data
    profiles:
    - ready
volumes:
  paste_data:
    name: paste_data
  db_data:
    name: db_data
  cache:
    name: cache
networks:
  knet:
    name: knet
"""
VOLUMES = dict(paste="paste_data", db="db_data", cache="cache")
STEPS = """ks_ensure_user ks_ensure_podman ks_add_to_group ks_app_tools ks_stack_host_prep ks_stack_hosts ks_local_cache ks_stack_install_cli ks_cache_near
ks_firewall_trust_stack ks_firewall_trust_mesh ks_firewall_inner ks_firewall_lan ks_firewall_ra ks_vlans ks_time_service ks_time_sync_at_boot ks_time_servers
ks_stack_units_before ks_stack_firewall ks_stack_units ks_enable"""
BUNDLE = """KS_VERSION=1 KS_ROLE=node KS_STACK_USER=root KS_STACK_PREFIX=kn KS_STACK_DIR=$T/Docker KS_STACK_SERVICES=(kn-paste kn-db) KS_STACK_READY=(kn-cache)
KS_STACK_LEASED=() KS_STACK_MODULES=(paste docs) KS_STACK_FILES=(docker-compose.yml:0600 kiwi/backup.sh:0700) KS_STACK_LIVE=() KS_STACK_DIRS=() KS_STACK_UNITS=()
KS_STACK_APPS=('paste|kn-paste|docker-compose.yml|' 'docs|kn-db kn-cache||') KS_STACK_IMAGES=() KS_STACK_VPN_CONTAINER='' KS_STACK_VPN_DEPENDENTS=()
KS_STACK_MESH_SUBNET='' KS_STACK_MESH_VIA='' KS_OS=debian; sleep() { :; }
KS_LEASE_BIN=$T/bin/kiwi-lease KS_LEASE_RUN=$T/lease KS_BUNDLE_DIR=$T/bundle KS_STACK_SELF=$T/stack KS_STACK_LIB_SELF=$T/lib.sh
KS_STACK_QUADLETS=(); [[ $KS_STACK_RUNTIME != podman ]] || KS_STACK_QUADLETS=(kn-paste.container kn-db.container kn-cache.container kiwi-stack.target)
chown() { :; }
"""


class Volumes(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.t = t = Path(tmp.name)
        for d in ("bin", "fs/etc/kiwi-server", "fs/usr/local/bin", "fs/etc/containers/systemd", "fs/etc/systemd/system", "fs/run", "bundle/kiwi", "bundle/quadlets",
                  "removed", "docker.known", "podman.known", "docker.labels", "podman.labels", "lease", "docker/volumes", "podman/volumes"):
            (t / d).mkdir(parents=True)
        for tool in TOOLS:
            if shutil.which(tool):
                (t / "bin" / tool).symlink_to(shutil.which(AWK if tool == "awk" else tool))
        if not XATTRS:
            (t / "bin/cp").unlink()
            (t / "bin/cp").write_text('#!/bin/bash\nexec %s "${@/,xattr/}"\n' % shutil.which("cp"))
            (t / "bin/cp").chmod(0o755)
        self.cli, self.etc = t / "fs/usr/local/bin/kiwi-stack", t / "fs/etc/kiwi-server"
        for at, text in ((t / "bin/docker", RUNTIME), (t / "bin/podman", RUNTIME), (t / "bin/systemctl", SYSTEMCTL), (t / "stack", STACK), (self.cli, STACK),
                         (t / "bin/iptables", IPTABLES), (t / "bin/ip6tables", IPTABLES), (t / "bin/kiwi-lease", '#!/bin/bash\necho "lease $*" >> "$T/calls"\n')):
            at.write_text(text)
            at.chmod(0o755)
        for rt in ("docker", "podman"):
            (t / (rt + ".root")).write_text(str(t / rt / "volumes"))
            (t / (rt + ".mounts")).write_text("")
            (t / (rt + ".images")).write_text("")
        for at in ("iptables.policy", "ip6tables.policy"):
            (t / at).write_text("ACCEPT\n")
        (t / "docker.on").write_text("")
        (t / "calls").write_text("")
        self.compose(COMPOSE)
        (t / "stack.sh").write_text(BUNDLE)
        text = re.sub(r"(?<![\w.$}/])/(etc|run|var|usr/local|opt|boot|home|root|srv|mnt)/", r"%s/fs/\1/" % t, (ROOT / "lib.sh").read_text())
        (t / "lib.sh").write_text(text)
        self.env = dict(PATH=str(t / "bin"), T=str(t), HOME=str(t), KS_SELINUX="/none", KS_VERIFY_SNAP=str(t / "snap"))

    def compose(self, text):
        (self.t / "bundle/docker-compose.yml").write_text(text)

    def data(self, rt, name="paste_data"):
        return Path((self.t / (rt + ".root")).read_text()) / name / "_data"

    def bash(self, script, rt="podman", **env):
        return subprocess.run([str(self.t / "bin/bash"), "-c", "set -eEuo pipefail; KS_STACK_RUNTIME=%s; . $T/lib.sh; . $T/stack.sh\n%s" % (rt, script)],
                              env=dict(self.env, **env), cwd=self.t, text=True, capture_output=True, timeout=60)

    def apply(self, rt, before="", after="", **env):
        (self.t / "bundle/kiwi/backup.sh").write_text("# speaks " + rt)
        q = self.t / "bundle/quadlets"
        for svc, name in VOLUMES.items():
            (q / ("kn-%s.container" % svc)).write_text("# kiwi-server stack\n[Container]\nVolume=%s:/data\nVolume=/srv/files:/files\n" % name)
        (q / "kiwi-stack.target").write_text("# kiwi-server stack\n[Unit]\n")
        # ks_stack_apply itself up to the start of the stack, with the error trap it has; its other steps are left out
        steps = "KS_STACK=1\n" + "\n".join("%s() { :; }" % s for s in STEPS.split())
        start = """trap 'echo "stopped at: $BASH_COMMAND" >&2; exit 1' ERR
ks_change_end() { trap - EXIT; KS_CHANGE=''; %s; exit 0; }
ks_stack_apply; exit 9""" % (after or ":")
        r = self.bash("\n".join((steps, before, start)), rt, **env)
        self.said = r.stdout + r.stderr
        return r.returncode

    def ok(self, rt, before="", **env):
        self.assertEqual(self.apply(rt, before, **env), 0, self.said)
        self.assertEqual(self.runtime(), rt)

    def runtime(self):
        return re.search("^STACK_RUNTIME=(.*)$", (self.etc / "stack.env").read_text(), re.M)[1]

    def fill(self, rt, name, text):
        data = self.data(rt, name)
        (data / "sub").mkdir(parents=True, exist_ok=True)
        (self.t / (rt + ".known") / name).write_text("")
        (data / "text").write_text(text)
        os.link(data / "text", data / "sub/linked")
        (data / "sub/link").symlink_to("../text")
        for at, mode in ((data / "text", 0o640), (data / "sub", 0o2750), (data, 0o700)):
            at.chmod(mode)

    def stack(self, rt):
        """A machine whose stack runs on RT, with data in its volumes. The cache is empty until the stop"""
        self.ok(rt)
        for name in ("paste_data", "db_data"):
            self.fill(rt, name, "of " + name)
        self.data(rt, "cache").mkdir(parents=True)
        (self.t / (rt + ".known/cache")).write_text("")
        self.runs(rt, "kn-paste", "paste_data")
        (self.t / "calls").write_text("")

    def runs(self, rt, container, name, state="running", of=None):
        with open(self.t / (rt + ".mounts"), "a") as f:
            f.write("%s\t%s\t%s\t%s\t%s\n" % (container, state, "bind" if of else "volume", "" if of else name, self.data(of or rt, name)))

    def has(self, rt, name="paste_data"):
        at = self.data(rt, name) / "text"
        return at.read_text().strip() if at.exists() else None

    def whole(self, rt, paste="of paste_data"):
        for name, text in (("paste_data", paste), ("db_data", "of db_data")):
            data = self.data(rt, name)
            self.assertEqual(self.has(rt, name), text)
            self.assertEqual((data.stat().st_mode & 0o7777, (data / "sub").stat().st_mode & 0o7777, (data / "text").stat().st_mode & 0o7777), (0o700, 0o2750, 0o640))
            self.assertTrue((data / "sub/linked").samefile(data / "text"))
            self.assertEqual(os.readlink(data / "sub/link"), "../text")

    def left(self, rt, name="paste_data"):
        return [p for p in self.data(rt).parents[1].iterdir() if p.name.startswith(name + ".left-20")]

    def copies(self):
        """Volumes of our own that are left, in either runtime"""
        return [p.name for rt in ("docker", "podman") for p in (self.t / (rt + ".known")).iterdir() if p.name.startswith("kiwi-copy.")]

    def state(self, at):
        return bool((self.t / at).exists() and (self.t / at).read_text().strip())

    def calls(self):
        return (self.t / "calls").read_text().splitlines()

    def refused(self, rt, said, before="", **env):
        """Before the stop, with the old stack as it was. Docker's firewall policy hides no port of a stack on Podman"""
        old = self.runtime()
        self.assertEqual(self.apply(rt, before, **env), 1, self.said)
        self.assertIn(said, self.said)
        self.assertNotIn("stack stop", self.calls())
        self.assertNotIn("stack start", self.calls())
        self.assertEqual((self.runtime(), self.state("docker.on"), self.state("enabled.docker.service")), (old, old == "docker", old == "docker"))
        if old == "podman":
            self.assertEqual((self.t / "iptables.policy").read_text(), "ACCEPT\n")
        self.assertEqual(self.copies(), [])
        self.whole(old)

    def asked(self):
        """The questions of the apply as a program reads them. Right before the sentence that ends it"""
        lines = self.said.splitlines()
        at = [n for n, line in enumerate(lines) if line.startswith("kiwi-asks: ")]
        self.assertRegex(lines[at[-1] + 1], "^error: .*KIWI_DATA_FROM=")
        self.assertEqual(at, list(range(at[0], at[-1] + 1)))
        return [lines[n].removeprefix("kiwi-asks: ") for n in at]

    def numbers(self, rt, *names):
        at = [str(self.data(rt, name)) + "/" for name in names]
        size = sum(int(subprocess.run(["du", "-s", "-B1", a], check=True, capture_output=True, text=True).stdout.split()[0]) for a in at)
        return "%d@%d" % (size, max(int(os.lstat(p).st_mtime) for a in at for p in [a, *Path(a).rglob("*")]))

    def same_folder(self, old, new):
        (self.t / (new + ".root")).write_text(str(self.data(old).parents[1]))
        for name in VOLUMES.values():
            (self.t / (new + ".known") / name).write_text("")

    def test_compose_file(self):
        def said(text):
            r = self.bash("ks_compose_volumes knet <<'E'\n%sE" % text)
            self.assertEqual(r.returncode, 0, r.stderr)
            return [ln for ln in r.stdout.splitlines() if not ln.startswith("service ")]
        self.assertEqual(said(COMPOSE), ["volume kn-paste paste_data paste_data", "volume kn-db db_data db_data", "volume kn-cache cache cache"])
        self.assertEqual(said(COMPOSE.replace("    name: paste_data", "    name: 'other'").replace("  cache:\n    name: cache", "  cache: {}")),
                         ["volume kn-paste paste_data other", "volume kn-db db_data db_data", "volume kn-cache cache knet_cache"])
        self.assertIn("volume kn-cache cache mine_cache", said("name: mine\n" + COMPOSE.replace("    name: cache\n", "")))
        for a, b, who in (("    - cache:/data", "    - type: volume\n      source: cache\n      target: /data", "kn-cache"),
                          ("    volumes:\n    - cache:/data", "    volumes: [cache:/data]", "kn-cache"), ("    - cache:/data", "    - ${X}:/data", "kn-cache"),
                          ("    image: cache", "    volumes_from: [kn-db]", "kn-cache"), ("    image: cache", "    extends: {service: kn-db}", "kn-cache"),
                          ("    name: cache", "    external: true", "kn-cache (cache)"), ("    name: cache", "    driver: nfs", "kn-cache (cache)"),
                          ("    name: cache", "    name: ../up", "kn-cache (cache)"), ("  cache:\n    name: cache\n", "", "kn-cache (cache)"),
                          ("  cache:\n    name: cache", "  cache: {external: true}", "kn-cache (cache)"), ("services:", "include:\n- other.yml\nservices:", "include:")):
            with self.subTest(b=b):
                self.assertIn("unknown " + who, said(COMPOSE.replace(a, b)))

    def test_quadlets(self):
        r = self.bash("ks_quadlet_volumes kn-a <<'E'\nVolume=/srv:/srv\nVolume=%h/x:/x\nVolume=a_data:/data:ro\nVolume=b.volume:/b\nVolume=/x\nMount=type=volume,source=c\nPodmanArgs=--volume c:/c\nE")
        self.assertEqual(r.stdout.splitlines(), ["service kn-a", "volume kn-a a_data a_data"] + ["unknown kn-a"] * 3, r.stderr)

    def test_there_and_back(self):
        for old, new in (("docker", "podman"), ("podman", "docker")):
            with self.subTest(old=old):
                self.setUp()
                self.stack(old)
                self.fill(old, "somebody", "else's")
                self.ok(new)
                self.whole(new)
                self.whole(old)                                         # only read
                self.assertEqual(self.has(new, "cache"), "saved")       # written when the old stack stopped
                self.assertFalse(self.data(new, "somebody").exists())
                self.assertIn("paste: %s has all its data now, in %s. The old copy stays in %s (" % (new.title(), self.data(new), self.data(old)), self.said)
                self.assertEqual((self.t / "Docker/kiwi/backup.sh").read_text(), "# speaks " + new)
                self.assertEqual((self.state("docker.on"), self.state("enabled.docker.service")), (new == "docker", new == "docker"))
                self.assertNotIn("stack start", self.calls())           # (what ks_stack_apply does after this)
                self.ok(new)
                self.assertNotIn("old copy", self.said)                 # said once
                (self.data(new) / "text").write_text("newer")
                self.ok(old)                                            # and back: what was written in between
                self.whole(old, "newer")
                self.assertEqual([(p / "text").read_text() for p in self.left(old)], ["of paste_data"])
                self.assertIn("is kept in %s (" % self.left(old)[0], self.said)
                (self.data(old) / "text").write_text("newest")
                self.ok(new)
                self.whole(new, "newest")
                self.assertEqual([(p / "text").read_text() for p in self.left(new)], ["newer"])
                self.assertEqual(self.copies(), [])
                for p in (self.t / "removed").iterdir():                # nothing was deleted but the empty volumes the copies grew in
                    self.assertTrue(p.name.startswith("kiwi-copy.") and not list((p / "volume/_data").iterdir()), p)

    @unittest.skipUnless(XATTRS, "cp cannot copy xattrs here")
    def test_xattrs(self):
        self.stack("docker")
        try:
            os.setxattr(self.data("docker") / "text", "user.kiwi", b"1")
        except OSError:
            self.skipTest("no xattrs on this filesystem")
        self.ok("podman")
        self.assertEqual(os.getxattr(self.data("podman") / "text", "user.kiwi"), b"1")

    def test_docker_labels(self):
        self.compose(COMPOSE.replace("    name: paste_data", "    name: other"))
        self.stack("podman")
        (self.t / "stack.sh").write_text(BUNDLE.replace("$T/Docker", "$T/My.Stack"))
        self.ok("docker")
        self.assertIn("docker volume create --label com.docker.compose.project=mystack --label com.docker.compose.volume=paste_data other", self.calls())
        self.assertEqual(self.has("docker", "other"), "of paste_data")

    def test_data_on_both_sides(self):
        def both(**env):
            self.setUp()
            self.stack("podman")
            self.fill("docker", "paste_data", "older")
        both()
        self.refused("docker", 'KIWI_DATA_FROM="paste:podman", or :docker.')
        self.assertRegex(self.said, r"Podman, which it runs on now: \S+/podman/volumes/paste_data/_data, [\d.]+ KB, last written 20")
        self.assertEqual(self.asked(), ["data-from paste podman docker=%s podman=%s" % (self.numbers("docker", "paste_data"), self.numbers("podman", "paste_data"))])
        self.assertEqual(self.has("docker"), "older")
        self.refused("docker", "names both runtimes for paste", KIWI_DATA_FROM="paste:podman paste:docker")
        self.refused("docker", "KIWI_DATA_FROM says docs:docker, and Docker has nothing in the volume db_data, while Podman has", KIWI_DATA_FROM="paste:podman docs:docker")
        for choice, wins, kept in (("podman", "of paste_data", ["older"]), ("docker", "older", [])):
            with self.subTest(choice=choice):
                both()
                self.ok("docker", KIWI_DATA_FROM="other:docker paste:" + choice)
                self.whole("docker", wins)
                self.whole("podman")
                self.assertEqual([(p / "text").read_text() for p in self.left("docker")], kept)
        self.assertIn("paste goes on with the data Docker has, in %s, as asked" % self.data("docker"), self.said)
        # an app's volume that is empty in both until the old stack writes at its stop: what it writes is not what was asked for
        self.setUp()
        self.stack("podman")
        self.fill("docker", "db_data", "older")
        self.ok("docker", KIWI_DATA_FROM="docs:docker")
        self.assertEqual((self.has("podman", "cache"), self.has("docker", "cache"), self.has("docker", "db_data")), ("saved", None, "older"))

    def test_the_question_for_a_program(self):
        """One line for each app: all its volumes that are asked about, and the newest time in them"""
        self.stack("podman")
        for name, text in (("paste_data", "older"), ("db_data", "older"), ("cache", "older" * 9000)):
            self.fill("docker", name, text)
        os.utime(self.data("docker", "db_data") / "text", (2000000000,) * 2)
        self.refused("docker", 'KIWI_DATA_FROM="paste:podman docs:podman", or :docker.')
        docs = [self.numbers(rt, "db_data", "cache") for rt in ("docker", "podman")]
        self.assertEqual(self.asked(), ["data-from paste podman docker=%s podman=%s" % (self.numbers("docker", "paste_data"), self.numbers("podman", "paste_data")),
                                        "data-from docs podman docker=%s podman=%s" % tuple(docs)])
        self.assertTrue(docs[0].endswith("@2000000000"), docs)
        # a size that cannot be counted (that of the other runtime: without the old one's an apply ends before)
        self.refused("docker", 'KIWI_DATA_FROM="docs:podman", or :docker.', 'du() { [[ $4 != */docker/volumes/db_data/* ]] || return 1; command du "$@"; }', KIWI_DATA_FROM="paste:docker")
        self.assertEqual(self.asked(), ["data-from docs podman docker=?@2000000000 podman=" + docs[1]])
        self.assertIn("size unknown, last written 2033-05-18 03:33 UTC", self.said)

    def test_the_old_copy_was_written_to(self):
        self.stack("docker")
        self.ok("podman")
        (self.data("docker") / "text").write_text("by hand")
        self.assertEqual(self.apply("docker"), 1)
        self.assertIn("paste: Docker has data too (above)", self.said)
        self.assertEqual((self.has("docker"), self.has("podman"), self.runtime()), ("by hand", "of paste_data", "podman"))

    def test_power_cut(self):
        """The power goes at each step in turn: the stack stack.env names has all its data and its own backup script, and an apply goes through"""
        for old, new in (("docker", "podman"), ("podman", "docker")):
            seen = set()
            self.setUp()
            self.stack("docker")
            if old == "podman":                             # a change back: what Docker had is put aside first
                self.ok(old)
            (self.t / "calls").write_text("")
            self.compose(COMPOSE + "# another setting\n")
            env = self.etc / "stack.env"                    # a file that only the old runtime's containers read
            env.write_text(env.read_text().replace('STACK_FILES="', 'STACK_FILES="old.env '))
            (self.t / "Docker/old.env").write_text("x")
            with tempfile.TemporaryDirectory() as kept:
                subprocess.run(["cp", "-dR", "--preserve=mode,timestamps,links", "%s/." % self.t, kept], check=True)
                last = self.cuts(old, new, kept, seen)
            self.assertEqual(seen, {old, new})
            self.assertGreater(last, 10)

    def cuts(self, old, new, kept, seen):
        for n in (*range(1, 13), *range(13, 200, 3)):   # (the copies are the first)
            for p in self.t.iterdir():
                shutil.rmtree(p) if p.is_dir() else p.unlink()
            subprocess.run(["cp", "-dR", "--preserve=mode,timestamps,links", kept + "/.", str(self.t)], check=True)
            rc = self.apply(new, """step() { if grep -q "stack stop" $T/calls; then echo x >> $T/steps; if (( $(wc -l < $T/steps) == %d )); then kill -9 $$ $BASHPID; fi; fi; }
mv() { step; command mv "$@"; }; cp() { step; command cp "$@"; step; }""" % n)
            if rc == 0:
                break
            self.assertEqual(rc, -9, self.said)
            now = self.runtime()
            seen.add(now)
            at = "cut %d, on %s" % (n, now)
            self.assertEqual((self.has(now), self.has(now, "db_data"), self.has(now, "cache")), ("of paste_data", "of db_data", "saved"), at)
            if now == old:
                self.assertEqual(((self.t / "Docker/kiwi/backup.sh").read_text(), (self.t / "Docker/old.env").exists()), ("# speaks " + old, True), at)
                if old == "docker":
                    self.assertEqual((self.t / "Docker/docker-compose.yml").read_text(), COMPOSE, at)
            if self.has(new) not in (None, "of paste_data") or self.has(new, "cache") not in (None, "saved"):
                self.fail("a half copy looks like a volume: " + at)
            unsaid = now == old or "\tcopied\t" in (self.etc / "volumes-copied").read_text()
            self.ok(new)
            self.whole(new)
            self.whole(old)
            self.assertEqual("The old copy stays in" in self.said, unsaid, at)
            self.assertEqual((self.t / "Docker/kiwi/backup.sh").read_text(), "# speaks " + new, at)
        self.assertEqual(rc, 0, self.said)
        return n

    def test_it_fails_on_the_way(self):
        for how, said in (('cp() { command cp "$@"; return 1; }', "could not be copied"),
                          ('cp() { command cp "$@"; echo more >> "${!#}/text"; }', "is not the same as the original"),
                          ('cp() { command cp "$@"; touch -d 2001-01-01 "${!#}/text"; }', "is not the same as the original"),
                          ('sync() { [[ $1 != -f ]] || { echo "sync: No space left on device" >&2; return 1; }; }', "could not be written to the disk"),
                          ('timeout() { shift; [[ "$2 $3" != "volume create" ]] || return 1; "$@"; }', "could not make the volume paste_data"),
                          ('ks_stack_compare() { false; }', "stopped at: false"),
                          ('ks_env_scalar() { false; }', "stopped at: false"),          # (stack.env, after the copies took their places)
                          ('mv() { [[ $* != *"/db_data/_data" ]] || { echo no >&2; return 1; }; command mv "$@"; }', "could not take its place")):
            for old, new in (("docker", "podman"), ("podman", "docker")):
                with self.subTest(how=how, old=old):
                    self.setUp()
                    self.stack(old)
                    self.assertEqual(self.apply(new, how), 1)
                    self.assertIn(said, self.said)
                    self.assertIn("the stack starts again on %s, with its data and files as they were" % old.title(), self.said)
                    self.assertEqual([c for c in self.calls() if c.startswith("stack ")], ["stack stop", "stack start"])
                    self.assertEqual((self.runtime(), self.state("docker.on"), self.copies()), (old, old == "docker", []))
                    self.whole(old)
                    self.assertEqual((self.has(new), self.left(new)), (None, []))
                    noted = self.t / "fs/etc/kiwi-server/volumes-copied"
                    self.assertNotRegex(noted.read_text() if noted.exists() else "", "copied|chosen|begun")     # (or a later apply says that it went through)
                    self.ok(new)
                    self.whole(new)

    def test_before_there_is_a_docker(self):
        """The change ends before Docker is installed: nothing asks for it, and nothing is said of it"""
        self.stack("podman")
        self.assertEqual(self.apply("docker", "command() { [[ $* != '-v docker' ]] || return 1; builtin command \"$@\"; }; ks_ensure_docker() { false; }"), 1)
        self.assertIn("stopped at: false", self.said)
        self.assertNotIn("docker is switched off again", self.said)
        self.assertEqual([c for c in self.calls() if c.startswith(("docker ", "systemctl disable"))], [])

    def test_what_is_refused(self):
        for old, new in (("docker", "podman"), ("podman", "docker")):
            O, N = old.title(), new.title()
            for what, said, prepare, before in (
                    ("options", "the volume db_data of docs has a driver or options of its own", lambda: (self.t / (old + ".known/db_data")).write_text("local 3 /x"), ""),
                    ("options there", "%s's volume db_data for docs has a driver or options" % N, lambda: (self.t / (new + ".known/db_data")).write_text("local 1 /x"), ""),
                    ("one folder", "would keep data of the stack in the same folder", lambda: self.same_folder(old, new), ""),
                    ("no room", "are free. The stack was not touched", lambda: None, "df() { if [[ $* == *avail* ]]; then echo Avail; echo 2000; else command df \"$@\"; fi; }"),
                    ("a stopped one there", "is used by adminer", lambda: (self.fill(new, "db_data", "x"), self.runs(new, "adminer", "db_data", "exited")), ""),
                    ("the other's there", "is used by adminer", lambda: (self.fill(new, "db_data", "x"), self.runs(old, "adminer", "db_data", of=new)), ""),
                    ("somebody runs here", "adminer, which is not the stack's, runs on the volume db_data", lambda: self.runs(old, "adminer", "db_data"), ""),
                    ("no answer", "does not say which containers", lambda: (self.t / (old + ".fails")).write_text("ps -aq"), ""),
                    ("no answer there", "does not say which containers", lambda: (self.t / (new + ".fails")).write_text("container inspect"),
                     "sleep() { :; }; echo x > $T/%s.mounts" % new),
                    ("no list", "does not say which containers", lambda: (self.t / (new + ".fails")).write_text("volume ls"), ""),
                    ("not in the files", "kn-db has the volume strange, which is not in the stack's files", lambda: self.runs(old, "kn-db", "strange"), ""),
                    ("no kiwi-stack", "kiwi-stack is missing: the stack on %s cannot be stopped" % O, lambda: self.cli.rename(self.t / "gone"), ""),
                    ("not in the list", "kn-paste has the volume paste_data, and %s does not have it in its list" % O, lambda: (self.t / (old + ".known/paste_data")).unlink(), ""),
                    ("no size", "how large the volume paste_data of paste is", lambda: None, "du() { return 1; }"),
                    ("somebody's copy", "has volumes of that name (above) which are not kiwi-stack's", lambda: (self.t / (new + ".known/kiwi-copy.x")).write_text(""), ""),
                    ("no image", "images of the stack could not be fetched for %s: app:2" % N, lambda: (self.t / "registry.off").write_text(""), "KS_STACK_IMAGES=(app:2)"),
                    ("a refused setting", "kn-paste would not start with its new settings", lambda: None,
                     "KS_STACK_CHECKS=('kn-paste|true'); ks_preflight_one() { return 1; }; KS_PREFLIGHT_SAID=no")):
                with self.subTest(what=what, old=old):
                    self.setUp()
                    self.stack(old)
                    prepare()
                    if what == "somebody's copy":
                        self.copies = lambda: []
                    self.refused(new, said, before)

    def test_refused_for_how_it_is_written(self):
        self.stack("docker")
        at = self.t / "Docker/docker-compose.yml"
        for text, said in ((COMPOSE.replace("    - cache:/data", "    - type: volume"), "does not understand how the volumes of kn-cache are written"),
                           (COMPOSE.replace(PASTE, ""), "kn-paste belongs to the stack on this machine, and what Docker runs it by is not there")):
            at.write_text(text)
            self.refused("podman", said)
        at.rename(self.t / "gone")
        self.refused("podman", "the stack's compose file could not be read")

    def test_unknown_folder_of_docker(self):
        """Docker would make it root's, 0755"""
        self.stack("podman")
        self.fill("docker", "paste_data", "older")
        (self.t / "docker.known/paste_data").unlink()
        self.refused("docker", "and Docker does not know the volume paste_data")
        self.assertNotIn("docker volume create", "\n".join(self.calls()))

    def test_refused_setting_without_a_change(self):
        self.stack("podman")
        self.bash("systemctl enable --now docker.service")              # somebody installed it. (Its policy stays: ks_retire_docker's test)
        self.assertEqual((self.t / "iptables.policy").read_text(), "DROP\n")
        self.refused("podman", "would not start", "KS_STACK_CHECKS=('kn-paste|true'); ks_preflight_one() { return 1; }; KS_PREFLIGHT_SAID=no")

    def test_container_still_runs(self):
        for old, new, stop in (("docker", "podman", "docker stop kn-db"), ("podman", "docker", "systemctl stop kn-db.service")):
            self.setUp()
            self.stack(old)
            self.runs(old, "kn-db", "db_data")              # the stack's own: stopped once more
            (self.t / "stays.up").write_text("kn-db\n")
            self.ok(new)
            self.assertIn(stop, self.calls())
        self.setUp()
        self.stack("docker")
        line = "adminer\trunning\tvolume\tdb_data\t%s\n" % self.data("docker", "db_data")
        (self.t / "line").write_text(line)
        self.assertEqual(self.apply("podman", 'cp() { command cp "$@"; cat $T/line > $T/docker.mounts; }'), 1)      # it came while the data was copied
        self.assertIn("a container runs on a volume that is being copied: adminer", self.said)
        self.assertEqual(self.calls().count("stack start"), 1)
        self.whole("docker")

    def test_an_app_leaves_with_the_change(self):
        gone = BUNDLE.replace("(kn-paste kn-db)", "(kn-db)").replace("KS_STACK_MODULES=(paste docs)", "KS_STACK_MODULES=(docs)").replace("'paste|kn-paste|docker-compose.yml|' ", "")
        self.stack("docker")
        (self.t / "stack.sh").write_text(gone)
        self.compose(COMPOSE.replace(PASTE, ""))
        self.ok("podman")
        self.assertIn("paste has no volume paste_data in the new stack: its data stays with Docker, in %s (" % self.data("docker"), self.said)
        self.assertEqual((self.has("docker"), self.has("podman")), ("of paste_data", None))

    def test_an_app_stays_and_its_volume_finds_no_place(self):
        """Another key in the new files, or its container has another name: the app would start empty"""
        for what in ("key", "name"):
            with self.subTest(what=what):
                self.setUp()
                self.stack("podman")
                if what == "key":
                    self.compose(COMPOSE.replace("- paste_data:", "- pastes:").replace("  paste_data:\n", "  pastes:\n"))
                else:
                    self.compose(COMPOSE.replace("  kn-paste:", "  kx-paste:"))
                    (self.t / "stack.sh").write_text(BUNDLE.replace("(kn-paste kn-db)", "(kx-paste kn-db)").replace("|kn-paste|", "|kx-paste|"))
                self.refused("docker", "paste has data in the volume paste_data")
                self.assertIn("Apply once without the change of the runtime, then again with it", self.said)
                (self.t / "podman.known/paste_data").write_text("local 3 /x")
                self.refused("docker", "paste has the volume paste_data, with a driver or options of its own, and in the new stack it has no volume")

    def test_the_new_files_lack_a_container(self):
        self.stack("podman")
        self.compose(COMPOSE.replace(PASTE, ""))
        self.refused("docker", "kn-paste belongs to the new stack, and what Docker is to run it by did not come with it")
        self.setUp()
        self.stack("docker")
        self.refused("podman", "kn-db belongs to the new stack, and what Podman is to run it by", "ks_app_unit() { if [[ $1:$4 == bundle:kn-db ]]; then return 0; fi; cat $T/bundle/quadlets/$4.container; }")

    def test_a_volume_the_files_do_not_name(self):
        """Not even one volume in the files: what the containers have is looked at all the same"""
        self.compose("services:\n  kn-paste:\n    image: paste\n  kn-db:\n    image: db\n  kn-cache:\n    image: cache\n")
        self.stack("docker")
        self.refused("podman", "kn-paste has the volume paste_data, which is not in the stack's files")

    def test_only_the_new_runtime_has_data(self):
        def machine():
            self.setUp()
            self.stack("podman")
            self.fill("docker", "db_data", "older")
            self.data("podman", "db_data").parent.rename(self.t / "away")
            (self.t / "podman.known/db_data").unlink()
        self.whole = lambda *a: None
        machine()
        self.refused("docker", "docs has no volume db_data in Podman, which it runs on now, and Docker has data for it")
        self.assertIn('KIWI_DATA_FROM="docs:podman", or :docker.', self.said)
        self.assertEqual(self.asked(), ["data-from docs podman docker=%s podman=-" % self.numbers("docker", "db_data")])
        self.runs("docker", "adminer", "db_data", "exited")
        self.refused("docker", "the volume db_data of Docker, which docs is to have, is used by adminer", KIWI_DATA_FROM="docs:docker")
        machine()
        self.data("docker", "db_data").chmod(0o711)
        self.ok("docker", KIWI_DATA_FROM="docs:podman")
        self.assertEqual((self.has("docker", "db_data"), [(p / "text").read_text() for p in self.left("docker", "db_data")]), (None, ["older"]))
        self.assertEqual(self.data("docker", "db_data").stat().st_mode & 0o777, 0o711)
        machine()
        self.ok("docker", KIWI_DATA_FROM="docs:docker")
        self.assertEqual((self.has("docker", "db_data"), self.left("docker", "db_data")), ("older", []))

    def test_one_volume_lies_where_another_goes(self):
        """Podman's volume for the database is the folder of Docker's paste volume: it would be overwritten before it is read"""
        self.stack("docker")
        (self.t / "podman.root").write_text(str(self.data("docker").parents[1]))
        for name in VOLUMES.values():
            (self.t / "podman.known" / name).write_text("")
        self.compose(COMPOSE)
        for svc, key in (("db", "paste_data"), ("paste", "db_data")):
            at = self.t / "Docker/docker-compose.yml"
            at.write_text(at.read_text().replace("name: " + key, "name: crossed_" + key))
        for key in ("paste_data", "db_data"):
            self.fill("docker", "crossed_" + key, "crossed " + key)
        at.write_text(at.read_text().replace("name: crossed_paste_data", "name: db_data").replace("name: crossed_db_data", "name: paste_data"))
        (self.t / "docker.mounts").write_text("")
        self.refused("podman", "Docker and Podman would keep data of the stack in the same folder")

    def test_stack_env_was_replaced_and_then_it_failed(self):
        """The rename went through, the sync after it did not: the new runtime has the data, and nothing of it goes"""
        for old, new in (("docker", "podman"), ("podman", "docker")):
            with self.subTest(old=old):
                self.setUp()
                self.stack(old)
                rc = self.apply(new, 'eval "$(declare -f ks_put | sed "s/^ks_put/real_put/")"; ks_put() { real_put "$@" || return 1; [[ $2 != */stack.env ]] || { echo "Input/output error" >&2; return 1; }; }')
                self.assertEqual((rc, self.runtime()), (1, new), self.said)
                self.whole(new)
                self.whole(old)
                self.assertEqual([c for c in self.calls() if c.startswith("stack ")], ["stack stop", "stack start"])
                self.assertIn("which has all the data now: the stack starts there", self.said)
                self.assertEqual(((self.t / "Docker/kiwi/backup.sh").read_text(), self.state("docker.on"), self.copies()), ("# speaks " + new, new == "docker", []))
                self.ok(new)

    def test_it_fails_before_the_start(self):
        """After stack.env, before the stack starts: it starts on the new runtime all the same"""
        self.stack("podman")
        self.assertEqual(self.apply("docker", "ks_stack_firewall() { false; }"), 1)
        self.assertEqual((self.runtime(), self.calls().count("stack start")), ("docker", 1), self.said)
        self.whole("docker")

    def test_old_files_come_back(self):
        """A changed compose file, a changed and a new file, a changed, a new and a dropped host unit: the old stack starts with its own"""
        files = BUNDLE.replace("kiwi/backup.sh:0700)", "kiwi/backup.sh:0700 app/a.conf:0640 app/c.conf:%s)").replace("KS_STACK_UNITS=()", "KS_STACK_UNITS=(kn-a.service%s)")
        units = self.t / "fs/etc/systemd/system"
        for old, new in (("docker", "podman"), ("podman", "docker")):
            for how in ("ks_stack_compare() { false; }", "ks_env_scalar() { false; }"):
                with self.subTest(old=old, how=how):
                    self.setUp()
                    units = self.t / "fs/etc/systemd/system"
                    for d in ("bundle/app", "bundle/host-units"):
                        (self.t / d).mkdir()
                    (self.t / "bundle/app/c.conf").write_text("the same, for others to read")
                    def bundle(text, more, unit):
                        (self.t / "stack.sh").write_text(files % (more, unit))
                        for f in ("app/a.conf", "app/b.conf", "host-units/kn-a.service", "host-units/kn-b.service", "host-units/kn-c.service"):
                            (self.t / "bundle" / f).write_text(text + f)
                    bundle("old ", "0600", " kn-c.service")
                    self.stack(old)
                    self.bash("cd $T; kiwi-stack() { fs/usr/local/bin/kiwi-stack \"$@\"; }; kiwi-stack start")
                    before = (self.t / "started").read_text()
                    self.assertEqual(len(before.splitlines()), 6, before)
                    (self.t / "calls").write_text("")
                    bundle("new ", "0644 app/b.conf:0640", " kn-b.service")
                    self.compose(COMPOSE + "# another setting\n")
                    self.assertEqual(self.apply(new, how), 1)
                    self.assertEqual((self.t / "started").read_text(), before, self.said)
                    self.assertEqual([(self.t / "Docker/app" / f).stat().st_mode & 0o777 for f in ("a.conf", "c.conf")], [0o640, 0o600])
                    self.assertFalse((self.t / "Docker/app/b.conf").exists() or (units / "kn-b.service").exists())
                    self.assertEqual([p.name for p in (self.t / "fs/etc/containers/systemd").iterdir()] == [], old == "docker")
                    self.whole(old)
                    self.ok(new)
                    self.assertEqual(((self.t / "Docker/app/a.conf").read_text(), (units / "kn-b.service").exists(), (units / "kn-c.service").exists()), ("new app/a.conf", True, False))
                    self.assertTrue((self.t / "Docker/docker-compose.yml").read_text().endswith("# another setting\n"))

    def test_somebody_used_the_volume_meanwhile(self):
        """Data that came after the look: put aside where something was to be put aside, else the change ends. Never deleted"""
        put = 'cp() { command cp "$@"; [[ $* != *paste_data* ]] || echo valuable > $T/podman/volumes/paste_data/_data/%s; }'
        self.stack("docker")
        self.assertEqual(self.apply("podman", put % "text"), 1)
        self.assertIn("which was not there before", self.said)
        self.assertEqual((self.has("podman"), self.calls().count("stack start"), self.copies()), ("valuable", 1, []))
        self.whole("docker")
        self.setUp()
        self.stack("podman")
        self.ok("docker")
        self.ok("podman", put % "more")
        self.assertEqual([(p / "more").read_text() for p in self.left("podman")], ["valuable\n"])
        self.whole("podman")

    def test_a_cut_gives_no_right_to_delete(self):
        """The power went while a copy was made. Then a person puts data into the new runtime's volume: it is asked about, not removed"""
        self.stack("docker")
        self.assertEqual(self.apply("podman", 'cp() { command cp "$@"; kill -9 $$ $BASHPID; }'), -9)
        self.assertEqual((self.has("podman"), self.copies()), (None, ["kiwi-copy.paste_data"]))
        (self.t / "calls").write_text("")
        self.fill("podman", "paste_data", "valuable")
        self.refused("podman", 'KIWI_DATA_FROM="paste:docker", or :podman.')
        self.assertEqual(self.has("podman"), "valuable")
        self.ok("podman", KIWI_DATA_FROM="paste:docker")
        self.whole("podman")
        self.assertEqual(([(p / "text").read_text() for p in self.left("podman")], self.copies()), (["valuable"], []))

    def test_a_cut_makes_the_runtime_forget_a_copy(self):
        """Its label, or the volume with it: the half copy is still ours, by the note that was on the disk before it"""
        for old, new in (("docker", "podman"), ("podman", "docker")):
            for lost in ("labels", "known"):
                with self.subTest(old=old, lost=lost):
                    self.setUp()
                    self.stack(old)
                    self.assertEqual(self.apply(new, 'cp() { command cp "$@"; kill -9 $$ $BASHPID; }'), -9)
                    (self.t / (new + ".labels") / "kiwi-copy.paste_data").unlink()
                    if lost == "known":
                        (self.t / (new + ".known") / "kiwi-copy.paste_data").unlink()
                    self.ok(new)
                    self.whole(new)
                    self.assertEqual((self.copies(), self.data(new, "kiwi-copy.paste_data").parent.exists()), ([], False))
                    self.assertNotIn("begun", (self.etc / "volumes-copied").read_text())
        self.setUp()
        self.stack("docker")
        self.fill("podman", "kiwi-copy.paste_data", "somebody's")
        (self.t / "podman.known/kiwi-copy.paste_data").unlink()
        self.refused("podman", "which is not kiwi-stack's, and the copies are made under such names")
        self.assertEqual(self.has("podman", "kiwi-copy.paste_data"), "somebody's")

    def test_a_cut_does_not_leave_docker_on(self):
        self.stack("podman")
        self.assertEqual(self.apply("docker", 'cp() { kill -9 $$ $BASHPID; }'), -9)
        self.assertEqual((self.state("docker.on"), self.state("enabled.docker.service"), self.state("enabled.docker.socket")), (True, False, False))

    def test_docker_is_again_as_it_was(self):
        """Its socket listens and starts it at the first word, a container of its own comes up with it, and its policy hides Podman's ports"""
        for how, end in (("", self.refused), ("", None)):
            self.setUp()
            self.stack("podman")
            self.fill("docker", "adminer", "x")
            line = "adminer\trunning\tvolume\tadminer\t%s\n" % self.data("docker", "adminer")
            (self.t / "auto.docker").write_text(line)
            for at in ("on.docker.socket", "enabled.docker.socket"):
                (self.t / at).write_text("1")
            if end:
                self.refused("docker", "names both runtimes", KIWI_DATA_FROM="paste:docker paste:podman")
            else:
                self.assertEqual(self.apply("docker", "ks_stack_compare() { false; }"), 1)
            self.assertEqual([self.state(at) for at in ("docker.on", "enabled.docker.service", "on.docker.socket", "enabled.docker.socket")], [False, False, True, True], self.said)
            self.assertEqual((self.t / "iptables.policy").read_text(), "ACCEPT\n")

    def test_docker_that_ran_before_stays(self):
        self.stack("podman")
        self.bash("systemctl enable --now docker.socket docker.service; iptables -P FORWARD ACCEPT")
        self.runs("docker", "adminer", "adminer")
        self.assertEqual(self.apply("docker", KIWI_DATA_FROM="paste:docker paste:podman"), 1)
        self.assertEqual((self.state("docker.on"), self.state("enabled.docker.service")), (True, True))

    def test_standby_parts(self):
        """One kept ready that ran and one that runs by its permission: they run again after a change that did not go through, and count as new after one that did"""
        bundle = BUNDLE.replace("KS_STACK_LEASED=()", "KS_STACK_LEASED=(kn-db)")
        for old, new in (("docker", "podman"), ("podman", "docker")):
            with self.subTest(old=old):
                self.setUp()
                (self.t / "stack.sh").write_text(bundle)
                self.stack(old)
                self.runs(old, "kn-cache", "cache")
                (self.t / "stays.up").write_text("kn-cache\n")
                self.assertEqual(self.apply(new, "ks_stack_compare() { false; }"), 1)
                made = "docker compose --file %s/Docker/docker-compose.yml --profile kiwi-leased up --no-start kn-db" % self.t
                calls = self.calls()
                self.assertEqual(calls[calls.index("stack start") + 1:], ["stack ready start kn-cache"] + [made] * (old == "docker") + ["lease tick"])
                (self.t / "calls").write_text("")
                self.ok(new, after="ks_stack_leased 0")
                self.assertEqual((made in self.calls(), "lease tick" in self.calls()), (new == "docker", True))
                (self.t / "calls").write_text("")
                self.ok(new, after="ks_stack_leased 0")             # without a change: as before, nothing is asked again
                self.assertNotIn("lease tick", self.calls())

    def test_a_container_that_does_not_stop(self):
        """Also in a stack without volumes: two stacks would run"""
        self.compose("services:\n  kn-paste:\n    image: paste\n  kn-db:\n    image: db\n  kn-cache:\n    image: cache\n")
        for svc in VOLUMES:
            VOLUMES_TEXT = "# kiwi-server stack\n[Container]\n"
            (self.t / "bundle/quadlets" / ("kn-%s.container" % svc)).write_text(VOLUMES_TEXT)
        self.ok("docker")
        with open(self.t / "docker.mounts", "a") as f:
            f.write("kn-db\trunning\tbind\t\t/srv\n")
        (self.t / "stays.up").write_text("kn-db\n")
        self.assertEqual(self.apply("podman", "docker() { if [[ $1 == stop ]]; then return 1; fi; command docker \"$@\"; }; timeout() { shift; \"$@\"; }"), 1)
        self.assertIn("containers of the old stack still run after the stop: kn-db", self.said)
        self.assertEqual((self.runtime(), self.calls().count("stack start")), ("docker", 1))

    def test_images_come_before_the_stop(self):
        self.stack("docker")
        self.ok("podman", "KS_STACK_IMAGES=(app:2)")
        calls = self.calls()
        self.assertLess(calls.index("podman pull -q app:2"), calls.index("stack stop"))

    def test_units_of_docker(self):
        """A restart before the images are here must not bring Docker back"""
        self.stack("docker")
        units = [self.t / "fs/etc/systemd/system" / name for name in ("kiwi-stack.service", "kiwi-stack-update.service", "kiwi-stack-vpn-restart.service")]
        for unit in units:
            unit.write_text("[Unit]\nAfter=docker.service\nRequires=docker.service\n")
        self.ok("podman")
        self.assertEqual({unit.read_text() for unit in units}, {"[Unit]\nAfter=docker.service\n"})

    def test_only_our_target_goes(self):
        self.stack("docker")
        at = self.t / "fs/etc/systemd/system/kiwi-stack.target"
        for text, stays in (("[Unit]\nDescription=mine\n", True), ("# kiwi-server stack — generated\n", False)):
            at.write_text(text)
            self.ok("docker")
            self.assertEqual(at.exists(), stays)

    def test_size_of_a_stack_at_work(self):
        for du, said in (("echo '5000 x'", "5.0 KB"), (":", "size unknown")):
            r = self.bash("trap 'echo ended; exit 9' ERR; du() { %s; return 1; }; ks_volume_size /x; n=$(ks_volume_bytes /x) || n=none; echo \" $n\"" % du)
            self.assertEqual((r.returncode, r.stdout), (0, said + (" 5000\n" if said[0] == "5" else " none\n")), r.stderr)

    def test_whole_role_for_a_change(self):
        self.stack("docker")
        r = self.bash("ks_stack_parts_ready", "podman")
        self.assertEqual((r.returncode, "the container runtime changes: the whole role instead" in r.stdout), (1, True), r.stderr)


if __name__ == "__main__":
    unittest.main()
