"""A change of the container runtime takes the named volumes along: ks_stack_unpack with stand-ins for docker and podman, whose
volumes are folders as theirs are. What the stand-ins do was measured on Docker 29.10 and Podman 5.4 (29 Dec 2026)."""
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
RUNTIME = r"""#!/bin/bash
# docker, podman: docker makes the folder of a volume it does not know root's, 0755. What is removed goes to $T/removed, to be looked at
me=${0##*/} root=$(cat "$T/${0##*/}.root") last=${!#}
[[ $me != docker || -s $T/docker.on ]] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
echo "$me $*" >> "$T/calls"
case "$1 ${2:-}" in
    "info "*) if [[ $me == docker ]]; then echo "${root%/volumes}"; else echo "$root"; fi ;;
    "volume exists") [[ -e $T/$me.known/$last ]] ;;
    "volume inspect") [[ -e $T/$me.known/$last ]] || exit 1
                      if [[ $* == *Mountpoint* ]]; then echo "$root/$last/_data"; elif [[ -s $T/$me.known/$last ]]; then cat "$T/$me.known/$last"; else echo "local 0"; fi ;;
    "volume create") : > "$T/$me.known/$last"; mkdir -p "$root/$last/_data"
                     if [[ $me == docker ]]; then chmod 755 "$root/$last/_data"; chown 0:0 "$root/$last/_data"; fi ;;
    "volume rm") mv -T "$root/$last" "$(mktemp -d -p "$T/removed" "$last.XXXX")"; mv "$T/$me.known/$last" "$(mktemp -p "$T/removed")" ;;
    "ps --filter") cat "$T/running.${3#volume=}" 2>/dev/null ;;
    "stop "*) for f in $(grep -lx "$last" "$T"/running.*); do : > "$f"; done; echo "$last" ;;
esac
"""
SYSTEMCTL = """#!/bin/bash
echo "systemctl $*" >> "$T/calls"
case "$*" in *is-active*docker.service) [[ -s $T/docker.on ]] ;; *is-enabled*) false ;; "disable --now docker"*) : > "$T/docker.on" ;; esac
"""
STACK = r"""#!/bin/bash
# the installed kiwi-stack: a stop makes Redis write its data
echo "stack $1" >> "$T/calls"
rt=$(sed -n 's/^STACK_RUNTIME=//p' "$T/etc/stack.env")
[[ $1 != stop || ! -d $(cat "$T/$rt.root")/cache/_data ]] || echo saved > "$(cat "$T/$rt.root")/cache/_data/dump.rdb"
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
# (a container's /dev/shm on a machine with SELinux takes no label, and cp has that among the xattrs: without them here)
COPY = 'plain_cp() { command cp "${@/,xattr/}"; }; cp() { plain_cp "$@"; }'
BUNDLE = """KS_VERSION=1 KS_ROLE=node KS_STACK_USER=root KS_STACK_PREFIX=kn KS_STACK_DIR=$T/Docker KS_STACK_SERVICES=(kn-paste kn-db) KS_STACK_READY=(kn-cache)
KS_STACK_LEASED=() KS_STACK_MODULES=(paste docs) KS_STACK_FILES=(docker-compose.yml:0600 speaks:0600) KS_STACK_LIVE=() KS_STACK_DIRS=() KS_STACK_UNITS=() KS_STACK_QUADLETS=()
KS_STACK_APPS=('paste|kn-paste|docker-compose.yml|' 'docs|kn-db kn-cache||') KS_STACK_IMAGES=() KS_STACK_VPN_CONTAINER='' KS_STACK_VPN_DEPENDENTS=()
KS_STACK_MESH_SUBNET='' KS_STACK_MESH_VIA='' KS_OS=debian KS_BUNDLE_DIR=$T/bundle KS_STACK_SELF=$T/stack KS_STACK_LIB_SELF=$T/lib.sh
"""


class Volumes(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.t = t = Path(tmp.name)
        for d in ("bin", "etc", "quadlets", "units", "bundle", "removed", "docker.known", "podman.known", "docker/volumes", "podman/volumes"):
            (t / d).mkdir(parents=True)
        for at, text in (("bin/docker", RUNTIME), ("bin/podman", RUNTIME), ("bin/systemctl", SYSTEMCTL), ("stack", STACK), ("kiwi-stack", STACK)):
            (t / at).write_text(text)
            (t / at).chmod(0o755)
        for name in ("docker", "podman"):
            (t / (name + ".root")).write_text(str(t / name / "volumes"))
        (t / "docker.on").write_text("")
        (t / "bundle/docker-compose.yml").write_text(COMPOSE)
        (t / "stack.sh").write_text(BUNDLE)
        text = (ROOT / "lib.sh").read_text()
        for a, b in (("/usr/local/bin/kiwi-stack", "kiwi-stack"), ("/usr/local/lib/kiwi-stack/lib.sh", "installed.sh"), ("/etc/kiwi-server", "etc"),
                     ("/etc/containers/systemd", "quadlets"), ("/etc/systemd/system", "units"), ("/etc/docker", "etc"),
                     ("/var/lib/docker/volumes", "docker/volumes"), ("/var/lib/containers/storage/volumes", "podman/volumes")):
            text = text.replace(a, str(t / b))
        (t / "lib.sh").write_text(text)
        self.env = dict(PATH="%s:%s" % (t / "bin", os.environ["PATH"]), T=str(t), KS_SELINUX="/none", KS_VERIFY_SNAP=str(t / "snap"))

    def root(self, rt):
        return Path((self.t / (rt + ".root")).read_text())

    def bash(self, script, **env):
        return subprocess.run(["bash", "-c", "set -euo pipefail; . $T/lib.sh; . $T/stack.sh\n" + script], env=dict(self.env, **env), cwd=self.t,
                              text=True, capture_output=True, timeout=60)

    def apply(self, rt, before="", **env):
        if "docker" in (rt, self.runtime()):
            (self.t / "docker.on").write_text("1")
        (self.t / "bundle/speaks").write_text(rt)
        return self.bash("KS_STACK_RUNTIME=%s\n%s\n%s\nks_stack_unpack" % (rt, COPY, before), **env)

    def runtime(self):
        at = self.t / "etc/stack.env"
        return [ln[14:] for ln in at.read_text().splitlines() if ln.startswith("STACK_RUNTIME=")][0] if at.exists() else ""

    def fill(self, rt, name, text):
        data = self.root(rt) / name / "_data"
        (data / "sub").mkdir(parents=True)
        (self.t / (rt + ".known") / name).write_text("")
        (data / "text").write_text(text)
        os.link(data / "text", data / "sub/linked")
        (data / "sub/link").symlink_to("../text")
        for at, mode in ((data / "text", 0o640), (data / "sub", 0o2750), (data, 0o700)):
            os.chown(at, 999, 999)
            at.chmod(mode)

    def stack(self, rt):
        """A machine whose stack runs on RT, with data in its volumes. The cache is empty until the stop"""
        r = self.apply(rt)
        self.assertEqual(r.returncode, 0, r.stderr)
        for name in ("paste_data", "db_data"):
            self.fill(rt, name, "of " + name)
        (self.root(rt) / "cache/_data").mkdir(parents=True)
        (self.t / (rt + ".known/cache")).write_text("")
        (self.t / "calls").write_text("")

    def has(self, rt, name="paste_data"):
        at = self.root(rt) / name / "_data" / ("dump.rdb" if name == "cache" else "text")
        return at.read_text().strip() if at.exists() else None

    def whole(self, rt):
        other = "podman" if rt == "docker" else "docker"
        for name in ("paste_data", "db_data"):
            data = self.root(rt) / name / "_data"
            self.assertEqual(self.has(rt, name), "of " + name)
            self.assertEqual((data.stat().st_uid, data.stat().st_mode & 0o7777), (999, 0o700))
            self.assertEqual((data / "sub").stat().st_mode & 0o7777, 0o2750)
            self.assertTrue((data / "sub/linked").samefile(data / "text"))
            self.assertEqual(os.readlink(data / "sub/link"), "../text")
            self.assertTrue((self.t / (rt + ".known") / name).exists())
            self.assertFalse((self.root(other) / name / "_data/text").exists())
        self.assertFalse((self.t / "etc/volumes-moving").exists())
        # the runtimes removed empty volumes and copies that broke off, nothing else
        self.assertFalse([p for p in (self.t / "removed").glob("*/_data/*") if ".kiwi-new." not in str(p)])

    def left(self, rt, name="paste_data"):
        return [p for p in self.root(rt).iterdir() if p.name.startswith(name + ".left-20")]

    def broken(self, rt):
        return [p.name for p in self.root(rt).iterdir() if p.name.endswith(".kiwi-new")]

    def calls(self):
        return (self.t / "calls").read_text()

    def second_disk(self, rt):
        shm = Path("/dev/shm")
        if not shm.is_dir() or not os.access(shm, os.W_OK) or shm.stat().st_dev == self.t.stat().st_dev:
            self.skipTest("no second filesystem here")
        d = tempfile.TemporaryDirectory(dir=shm)
        self.addCleanup(d.cleanup)
        (Path(d.name) / "volumes").mkdir()
        (self.t / (rt + ".root")).write_text(d.name + "/volumes")

    def test_names(self):
        (self.t / "bundle/docker-compose.yml").write_text(COMPOSE.replace("  db_data:\n    name: db_data\n", "  db_data:\n    driver: local\n")
                                                          .replace("    name: paste_data", "    name: 'other'"))
        r = self.bash("KS_STACK_RUNTIME=docker; ks_volumes_list bundle")
        self.assertEqual(r.stdout, "paste paste_data other\ndocs db_data docker_db_data\ndocs cache cache\n", r.stderr)

    def test_both_ways(self):
        for old, new in (("docker", "podman"), ("podman", "docker")):
            with self.subTest(old=old):
                self.setUp()
                self.stack(old)
                self.fill(old, "somebody", "else's")
                (self.t / "etc/volumes").unlink()                       # the apply before was an older kiwi-stack's
                r = self.apply(new)
                self.assertEqual(r.returncode, 0, r.stderr)
                self.whole(new)
                self.assertEqual(self.has(new, "cache"), "saved")       # written when the old stack stopped
                self.assertEqual(self.has(old, "somebody"), "else's")
                self.assertFalse((self.root(new) / "somebody").exists())
                self.assertEqual(self.runtime(), new)
                self.assertIn("paste: the volume paste_data went from %s to %s with all its data" % (old.title(), new.title()), r.stdout)
                self.assertNotIn("also has data", r.stderr)
                self.assertEqual([p.name for p in self.root(old).iterdir()], ["somebody"])
                (self.root(new) / "paste_data/_data/text").write_text("newer")
                r = self.apply(old)                                     # and back: what was written in between
                self.assertEqual((r.returncode, self.has(old), self.has(new)), (0, "newer", None), r.stderr)

    def cuts(self, old, new, prepare):
        """The power goes at each step in turn: at the next start the old stack has all its data, or the new one; then an apply goes through"""
        for n in range(1, 200):
            self.setUp()
            prepare()
            self.stack(old)
            env = self.t / "etc/stack.env"          # a file that only the old runtime's containers read
            env.write_text(env.read_text().replace('STACK_FILES="', 'STACK_FILES="old.env '))
            (self.t / "Docker/old.env").write_text("x")
            r = self.apply(new, """step() { if grep -q "stack stop" $T/calls; then echo x >> $T/steps; if (( $(wc -l < $T/steps) == %d )); then kill -9 $$ $BASHPID; fi; fi; }
mv() { step; command mv "$@"; }; rmdir() { step; command rmdir "$@"; }; cp() { step; plain_cp "$@"; step; }""" % n)
            if r.returncode == 0:
                break
            self.assertEqual(r.returncode, -9, r.stderr)
            now = self.runtime()
            (self.t / "docker.on").write_text("1")          # docker starts, and forgets a volume without a folder
            for v in (self.t / "docker.known").iterdir():
                if not (self.root("docker") / v.name / "_data").exists():
                    v.unlink()
            r = self.bash("KS_STACK_RUNTIME=%s; ks_volumes_back" % new)       # kiwi-stack start
            self.assertEqual(r.returncode, 0, "cut %d: %s" % (n, r.stderr))
            self.assertEqual(((self.t / "Docker/speaks").read_text(), (self.t / "Docker/old.env").exists()), (now, now == old), "cut %d, on %s" % (n, now))
            self.assertEqual((self.has(now), self.has(now, "db_data"), self.has(now, "cache")), ("of paste_data", "of db_data", "saved"), "cut %d, on %s" % (n, now))
            r = self.apply(new)
            self.assertEqual(r.returncode, 0, "cut %d: %s" % (n, r.stderr))
            self.whole(new)
            self.assertEqual(self.broken(new), [])
            self.assertFalse((self.t / "Docker/old.env").exists() or (self.t / "Docker/.kiwi-before.tar").exists())
        self.assertEqual(r.returncode, 0)
        self.assertGreater(n, 10)

    def test_power_cut(self):
        for old, new in (("docker", "podman"), ("podman", "docker")):
            with self.subTest(old=old):
                self.cuts(old, new, lambda: None)

    def test_power_cut_while_copying(self):
        self.cuts("docker", "podman", lambda: self.second_disk("podman"))

    def test_copy(self):
        self.second_disk("podman")
        self.stack("docker")
        r = self.apply("podman")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.whole("podman")
        self.assertEqual([(p / "text").read_text() for p in self.left("docker")], ["of paste_data"])
        self.assertIn("Docker's copy stays in %s (" % self.left("docker")[0], r.stdout)
        self.assertEqual(self.broken("podman"), [])

    def test_no_room(self):
        self.second_disk("podman")
        self.stack("docker")
        r = self.apply("podman", "df() { echo Avail; echo 2000; }")
        self.assertEqual(r.returncode, 1)
        self.assertRegex(r.stderr, r"which is another disk: [\d.]+ KB are needed there, 2.0 KB are free. The stack was not touched")
        self.assertNotIn("stack stop", self.calls())
        self.whole("docker")

    def test_copy_fails(self):
        for how in ('plain_cp "$@"; return 1', 'plain_cp "$@"; echo more >> "${!#}/text"'):
            with self.subTest(how=how):
                self.setUp()
                self.second_disk("podman")
                self.stack("docker")
                r = self.apply("podman", "cp() { %s; }" % how)
                self.assertEqual(r.returncode, 1)
                self.assertIn("did not come out whole. All data is where it was, and the stack is still on Docker", r.stderr)
                self.assertEqual([ln for ln in self.calls().splitlines() if ln in ("stack stop", "stack start")], ["stack stop", "stack start"])
                self.whole("docker")
                self.assertEqual(self.broken("podman"), [])

    def test_data_on_both_sides(self):
        self.stack("podman")
        self.fill("docker", "paste_data", "older")
        r = self.apply("podman")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertRegex(r.stderr, r"Docker also has data in a volume paste_data: \S+/docker/volumes/paste_data/_data, [\d.]+ KB, last written 20")
        r = self.apply("docker")
        self.assertEqual(r.returncode, 1)
        self.assertIn('KIWI_DATA_FROM="paste:podman", or :docker.', r.stderr)
        self.assertNotIn("stack stop", self.calls())
        self.assertIn("systemctl disable --now docker", self.calls())       # (its firewall policy would hide podman's ports)
        self.assertEqual((self.has("podman"), self.has("docker")), ("of paste_data", "older"))
        for choice, wins, kept, at in (("podman", "of paste_data", "older", "docker"), ("docker", "older", "of paste_data", "podman")):
            with self.subTest(choice=choice):
                self.setUp()
                self.stack("podman")
                self.fill("docker", "paste_data", "older")
                r = self.apply("docker", KIWI_DATA_FROM="other:docker paste:" + choice)
                self.assertEqual((r.returncode, self.has("docker"), self.has("docker", "db_data")), (0, wins, "of db_data"), r.stderr)
                self.assertEqual([(p / "text").read_text() for p in self.left(at)], [kept])
                self.assertIn(str(self.left(at)[0]), r.stdout)
                self.assertIsNone(self.has("podman"))

    def test_refused_before_the_stop(self):
        for at in ("known", "opts"):
            with self.subTest(at=at):
                self.setUp()
                self.stack("docker")
                if at == "known":
                    (self.t / "docker.known/db_data").write_text("local 3")
                else:
                    (self.root("docker") / "db_data/opts.json").write_text("{}")
                r = self.apply("podman")
                self.assertEqual(r.returncode, 1)
                self.assertIn("the volume db_data of docs has a driver, options or a mount of its own", r.stderr)
                self.assertNotIn("stack stop", self.calls())
                self.assertEqual(self.has("docker"), "of paste_data")

    def test_the_runtime_keeps_them_elsewhere(self):
        """It did not say where, and the usual folder is not the one: nothing goes there, and nothing of its own is removed"""
        self.stack("docker")
        (self.t / "real").mkdir()
        (self.t / "podman.root").write_text(str(self.t / "real"))
        self.fill("podman", "paste_data", "its own")
        r = self.apply("podman", """podman() { if [[ $1 == info ]]; then return 1; fi; command podman "$@"; }; timeout() { shift; "$@"; }""")
        self.assertEqual(r.returncode, 1)
        self.assertIn("Podman does not keep the volume paste_data in %s" % (self.t / "podman/volumes/paste_data/_data"), r.stderr)
        self.assertNotIn("stack stop", self.calls())
        self.assertEqual((self.has("docker"), self.has("podman")), ("of paste_data", "its own"))

    def test_refused_setting_stops_nothing(self):
        self.stack("docker")
        r = self.apply("podman", "KS_STACK_CHECKS=('kn-paste|true'); ks_preflight_one() { return 1; }; KS_PREFLIGHT_SAID=no")
        self.assertEqual(r.returncode, 1)
        self.assertIn("kn-paste would not start with its new settings", r.stderr)
        self.assertNotIn("stack stop", self.calls())
        self.whole("docker")

    def test_container_still_runs(self):
        self.stack("docker")
        (self.t / "running.db_data").write_text("kn-db\n")          # the stack's own: stopped once more
        r = self.apply("podman")
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertIn("docker stop kn-db", self.calls())
        self.setUp()
        self.stack("docker")
        (self.t / "running.db_data").write_text("adminer\n")
        r = self.apply("podman")
        self.assertEqual(r.returncode, 1)
        self.assertIn("adminer still uses the volume db_data. All data is where it was, and the stack is still on Docker", r.stderr)
        self.assertNotIn("docker stop", self.calls())
        self.assertTrue(self.calls().rstrip().endswith("stack start"), self.calls())
        self.whole("docker")

    def test_old_runtime_is_off(self):
        self.stack("docker")
        other = self.t / "elsewhere/volumes"
        other.parent.mkdir()
        self.root("docker").rename(other)
        for noted in (True, False):
            with self.subTest(noted=noted):
                lines = [ln for ln in (self.t / "etc/volumes").read_text().splitlines() if not ln.startswith("@docker")]
                (self.t / "etc/volumes").write_text("\n".join(lines + ["@docker %s" % other] * noted) + "\n")
                (self.t / "etc/daemon.json").write_text("{}" if noted else '{"data-root": "%s"}' % other.parent)
                (self.t / "docker.on").write_text("")
                r = self.bash("KS_STACK_RUNTIME=podman; ks_volumes_plan docker podman; printf '%s\\n' \"${KS_VOLUME_MOVES[@]}\"")
                self.assertIn("%s/paste_data/_data" % other, r.stdout, r.stderr)

    def test_an_app_that_left_before(self):
        self.stack("docker")
        (self.t / "bundle/docker-compose.yml").write_text(COMPOSE.replace(PASTE, ""))
        self.assertEqual(self.apply("docker").returncode, 0)
        self.assertEqual(self.apply("podman").returncode, 0)
        self.whole("podman")                    # it finds its data when it comes back

    def test_start_puts_them_back(self):
        cli = self.t / "cli"
        cli.write_text((ROOT / "kiwi-stack").read_text().replace("/etc/kiwi-server", str(self.t / "etc")))
        cli.chmod(0o755)
        env = dict(self.env, KIWI_STACK_LIB=str(self.t / "lib.sh"), KS_APPLY_LOCK=str(self.t / "lock"), KS_STARTS_LOCK=str(self.t / "starts"))
        self.stack("docker")
        r = self.apply("podman", 'ks_write() { if [[ $1 == */stack.env ]]; then kill -9 $$ $BASHPID; fi; local d; d=$(mktemp -p $T); cat > "$d"; command mv "$d" "$1"; }')
        self.assertEqual((r.returncode, self.runtime(), self.has("docker"), self.has("podman")), (-9, "docker", None, "of paste_data"))
        holder = subprocess.Popen(["flock", str(self.t / "lock"), "sh", "-c", "echo ready; read done"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        holder.stdout.readline()
        r = subprocess.run([cli, "start"], env=env, text=True, capture_output=True, timeout=30)
        self.assertEqual((r.returncode, r.stderr), (1, "kiwi-stack: an apply is changing the container runtime: nothing was started\n"))
        holder.communicate(b"\n")
        (self.t / "docker.on").write_text("1")
        r = subprocess.run([cli, "held"], env=env, text=True, capture_output=True, timeout=30)      # (it has the lock itself)
        self.assertIn("the stack and its named volumes go back to Docker", r.stdout, r.stderr)
        self.whole("docker")


if __name__ == "__main__":
    unittest.main()
