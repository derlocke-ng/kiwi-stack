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
sync timeout base64 env flock paste wc id seq tee dirname basename cmp comm printf sleep true false ls od""".split()
with tempfile.TemporaryDirectory() as d:
    # (a container on a machine with SELinux shows its files' labels among the xattrs, and takes none)
    (Path(d) / "a").write_text("")
    XATTRS = not subprocess.run(["cp", "--preserve=xattr", d + "/a", d + "/b"], stderr=subprocess.DEVNULL).returncode
AWK = shutil.which("mawk") or "awk"     # (Debian's, which takes less than the other)
RUNTIME = r"""#!/bin/bash
# docker, podman. ME.known/NAME: a volume (what is in it: driver and number of options). ME.mounts: container, state, type, name, folder
me=${0##*/} root=$(cat "$T/${0##*/}.root") last=${!#}
[[ $me != docker || -s $T/docker.on ]] || { echo "Cannot connect to the Docker daemon" >&2; exit 1; }
[[ ! -e $T/$me.fails || "$1 ${2:-}" != "$(cat "$T/$me.fails")" ]] || exit 1
echo "$me $*" >> "$T/calls"
case "$1 ${2:-}" in
    "info "*) if [[ $me == docker ]]; then echo "${root%/volumes}"; else echo "$root"; fi ;;
    "volume ls") ls "$T/$me.known" ;;
    "volume inspect") [[ -e $T/$me.known/$last ]] || exit 1
                      if [[ -s $T/$me.known/$last ]]; then cat "$T/$me.known/$last"; else echo "local 0 $root/$last/_data"; fi ;;
    "volume create") : > "$T/$me.known/$last"; mkdir -p "$root/$last/_data"; chmod 755 "$root/$last/_data" ;;
    "volume rm") ! grep -qF "$root/$last/_data" "$T/$me.mounts" || exit 2
                 at=$(mktemp -d "$T/removed/XXXX"); mv -T "$root/$last" "$at/volume"; mv "$T/$me.known/$last" "$at/known" ;;
    "ps -aq") cut -f1 "$T/$me.mounts" | sort -u ;;
    "container inspect") sed 's|^|/|' "$T/$me.mounts" ;;
    "ps -q") awk -F'\t' '$2 == "running" {print $1}' "$T/$me.mounts" ;;
    "stop "*) sed -i "s/^$last\trunning/$last\texited/" "$T/$me.mounts" ;;
    "rm "*) sed -i "/^$last\texited/d" "$T/$me.mounts" ;;
esac
"""
SYSTEMCTL = r"""#!/bin/bash
echo "systemctl $*" >> "$T/calls"
case "$*" in
    "is-active docker.service") if [[ -s $T/docker.on ]]; then echo active; else echo inactive; exit 3; fi ;;
    *is-active*docker.service) [[ -s $T/docker.on ]] ;;
    *is-active*|*is-enabled*) false ;;
    "disable --now docker"*) : > "$T/docker.on" ;;
    "stop "*.service) s=${2%.service}; sed -i "s/^$s\trunning/$s\texited/" "$T/podman.mounts" ;;
esac
"""
STACK = r"""#!/bin/bash
# the installed kiwi-stack: a stop makes Redis write its data
[[ $1 != st* ]] || echo "stack $1" >> "$T/calls"
rt=$(sed -n 's/^STACK_RUNTIME=//p' "$T/fs/etc/kiwi-server/stack.env")
[[ $1 != stop ]] || sed -i '/^kn-paste\t/d' "$T/$rt.mounts"      # (compose down and quadlets remove their containers)
[[ $1 != stop || ! -d $(cat "$T/$rt.root")/cache/_data ]] || echo saved > "$(cat "$T/$rt.root")/cache/_data/text"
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
BUNDLE = """KS_VERSION=1 KS_ROLE=node KS_STACK_USER=root KS_STACK_PREFIX=kn KS_STACK_DIR=$T/Docker KS_STACK_SERVICES=(kn-paste kn-db) KS_STACK_READY=(kn-cache)
KS_STACK_LEASED=() KS_STACK_MODULES=(paste docs) KS_STACK_FILES=(docker-compose.yml:0600 kiwi/backup.sh:0700) KS_STACK_LIVE=() KS_STACK_DIRS=() KS_STACK_UNITS=()
KS_STACK_APPS=('paste|kn-paste|docker-compose.yml|' 'docs|kn-db kn-cache||') KS_STACK_IMAGES=() KS_STACK_VPN_CONTAINER='' KS_STACK_VPN_DEPENDENTS=()
KS_STACK_MESH_SUBNET='' KS_STACK_MESH_VIA='' KS_OS=debian KS_BUNDLE_DIR=$T/bundle KS_STACK_SELF=$T/stack KS_STACK_LIB_SELF=$T/lib.sh
KS_STACK_QUADLETS=(); [[ $KS_STACK_RUNTIME != podman ]] || KS_STACK_QUADLETS=(kn-paste.container kn-db.container kn-cache.container kiwi-stack.target)
chown() { :; }
"""


class Volumes(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.t = t = Path(tmp.name)
        for d in ("bin", "fs/etc/kiwi-server", "fs/usr/local/bin", "fs/etc/containers/systemd", "fs/etc/systemd/system", "fs/run", "bundle/kiwi", "bundle/quadlets",
                  "removed", "docker.known", "podman.known", "docker/volumes", "podman/volumes"):
            (t / d).mkdir(parents=True)
        for tool in TOOLS:
            if shutil.which(tool):
                (t / "bin" / tool).symlink_to(shutil.which(AWK if tool == "awk" else tool))
        if not XATTRS:
            (t / "bin/cp").unlink()
            (t / "bin/cp").write_text('#!/bin/bash\nexec %s "${@/,xattr/}"\n' % shutil.which("cp"))
            (t / "bin/cp").chmod(0o755)
        self.cli, self.etc = t / "fs/usr/local/bin/kiwi-stack", t / "fs/etc/kiwi-server"
        for at, text in ((t / "bin/docker", RUNTIME), (t / "bin/podman", RUNTIME), (t / "bin/systemctl", SYSTEMCTL), (t / "stack", STACK), (self.cli, STACK)):
            at.write_text(text)
            at.chmod(0o755)
        for rt in ("docker", "podman"):
            (t / (rt + ".root")).write_text(str(t / rt / "volumes"))
            (t / (rt + ".mounts")).write_text("")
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

    def apply(self, rt, before="", **env):
        (self.t / "bundle/kiwi/backup.sh").write_text("# speaks " + rt)
        q = self.t / "bundle/quadlets"
        for svc, name in VOLUMES.items():
            (q / ("kn-%s.container" % svc)).write_text("# kiwi-server stack\n[Container]\nVolume=%s:/data\nVolume=/srv/files:/files\n" % name)
        (q / "kiwi-stack.target").write_text("# kiwi-server stack\n[Unit]\n")
        # what ks_stack_apply does before
        start = "ks_change_on\nif [[ $KS_STACK_RUNTIME == docker ]]; then echo 1 > $T/docker.on; fi\n"
        r = self.bash(before + "\n" + start + "ks_stack_unpack", rt, **env)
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
        if rt == "docker":
            (self.t / "docker.on").write_text("1")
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

    def calls(self):
        return (self.t / "calls").read_text().splitlines()

    def refused(self, rt, said, before="", **env):
        """Before the stop, with the old stack as it was. Docker's firewall policy hides no port of a stack on Podman"""
        old = self.runtime()
        self.assertEqual(self.apply(rt, before, **env), 1, self.said)
        self.assertIn(said, self.said)
        self.assertNotIn("stack stop", self.calls())
        self.assertNotIn("stack start", self.calls())
        self.assertEqual((self.runtime(), (self.t / "docker.on").read_text().strip()), (old, "1" if old == "docker" else ""))
        self.whole(old)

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
                self.assertEqual((self.t / "docker.on").read_text().strip(), "1" if new == "docker" else "")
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
                self.assertFalse(list((self.t / "removed").iterdir()))  # nothing was deleted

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
        self.assertEqual(self.has("docker"), "older")
        self.refused("docker", "names both runtimes for paste", KIWI_DATA_FROM="paste:podman paste:docker")
        self.refused("docker", "Docker has no data of docs", KIWI_DATA_FROM="paste:podman docs:docker")
        for choice, wins, kept in (("podman", "of paste_data", ["older"]), ("docker", "older", [])):
            with self.subTest(choice=choice):
                both()
                self.ok("docker", KIWI_DATA_FROM="other:docker paste:" + choice)
                self.whole("docker", wins)
                self.whole("podman")
                self.assertEqual([(p / "text").read_text() for p in self.left("docker")], kept)
        self.assertIn("paste goes on with the data Docker has, in %s, as asked" % self.data("docker"), self.said)

    def test_the_old_copy_was_written_to(self):
        self.stack("docker")
        self.ok("podman")
        (self.data("docker") / "text").write_text("by hand")
        self.assertEqual(self.apply("docker"), 1)
        self.assertIn("paste: there is data in both runtimes", self.said)
        self.assertEqual((self.has("docker"), self.has("podman"), self.runtime()), ("by hand", "of paste_data", "podman"))

    def test_power_cut(self):
        """The power goes at each step in turn: the stack stack.env names has all its data and its own backup script, and an apply goes through"""
        for old, new in (("docker", "podman"), ("podman", "docker")):
            seen = set()
            for n in (*range(1, 13), *range(13, 200, 3)):   # (the copies are the first)
                self.setUp()
                self.stack("docker")
                if old == "podman":                         # a change back: what Docker had is put aside first
                    self.ok(old)
                    (self.t / "calls").write_text("")
                env = self.etc / "stack.env"                # a file that only the old runtime's containers read
                env.write_text(env.read_text().replace('STACK_FILES="', 'STACK_FILES="old.env '))
                (self.t / "Docker/old.env").write_text("x")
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
                (self.t / "docker.on").write_text("1")
                unsaid = now == old or "\tcopied\t" in (self.etc / "volumes-copied").read_text()
                self.ok(new)
                self.whole(new)
                self.whole(old)
                self.assertEqual("The old copy stays in" in self.said, unsaid, at)
                self.assertEqual((self.t / "Docker/kiwi/backup.sh").read_text(), "# speaks " + new, at)
            self.assertEqual((rc, seen), (0, {old, new}), self.said)
            self.assertGreater(n, 10)

    def test_it_fails_on_the_way(self):
        for how, said in (('cp() { command cp "$@"; return 1; }', "could not be copied"),
                          ('cp() { command cp "$@"; echo more >> "${!#}/text"; }', "is not the same as the original"),
                          ('cp() { command cp "$@"; touch -d 2001-01-01 "${!#}/text"; }', "is not the same as the original"),
                          ('sync() { [[ $1 != -f ]] || { echo "sync: No space left on device" >&2; return 1; }; }', "could not be written to the disk"),
                          ('ks_stack_compare() { false; }', "")):
            for old, new in (("docker", "podman"), ("podman", "docker")):
                with self.subTest(how=how, old=old):
                    self.setUp()
                    self.stack(old)
                    self.assertEqual(self.apply(new, how), 1)
                    self.assertIn(said, self.said)
                    self.assertIn("the stack starts again on %s, with its data as it was" % old.title(), self.said)
                    self.assertEqual([c for c in self.calls() if c.startswith("stack ")], ["stack stop", "stack start"])
                    self.assertEqual((self.runtime(), (self.t / "docker.on").read_text().strip()), (old, "1" if old == "docker" else ""))
                    self.whole(old)
                    self.assertIsNone(self.has(new))
                    self.ok(new)
                    self.whole(new)

    def test_what_is_refused(self):
        for old, new in (("docker", "podman"), ("podman", "docker")):
            O, N = old.title(), new.title()
            for what, said, prepare, before in (
                    ("options", "the volume db_data of docs has a driver or options of its own", lambda: (self.t / (old + ".known/db_data")).write_text("local 3 /x"), ""),
                    ("options there", "%s's volume db_data for docs has a driver or options" % N, lambda: (self.t / (new + ".known/db_data")).write_text("local 1 /x"), ""),
                    ("one folder", "keep the volume paste_data of paste in the same folder", lambda: self.same_folder(old, new), ""),
                    ("no room", "are free. The stack was not touched", lambda: None, "df() { if [[ $* == *avail* ]]; then echo Avail; echo 2000; else command df \"$@\"; fi; }"),
                    ("a stopped one there", "is used by adminer", lambda: (self.fill(new, "db_data", "x"), self.runs(new, "adminer", "db_data", "exited")), ""),
                    ("the other's there", "is used by adminer", lambda: (self.fill(new, "db_data", "x"), self.runs(old, "adminer", "db_data", of=new)), ""),
                    ("somebody runs here", "adminer, which is not the stack's, runs on the volume db_data", lambda: self.runs(old, "adminer", "db_data"), ""),
                    ("no answer", "does not say which containers", lambda: (self.t / (old + ".fails")).write_text("ps -aq"), ""),
                    ("no answer there", "does not say which containers", lambda: (self.t / (new + ".fails")).write_text("container inspect"),
                     "sleep() { :; }; echo x > $T/%s.mounts" % new),
                    ("no list", "does not say which containers", lambda: (self.t / (new + ".fails")).write_text("volume ls"), ""),
                    ("no volume", "%s could not make the volume paste_data" % N, lambda: (self.t / (new + ".fails")).write_text("volume create"), ""),
                    ("not in the files", "kn-db has the volume strange, which is not in the stack's files", lambda: self.runs(old, "kn-db", "strange"), ""),
                    ("no kiwi-stack", "kiwi-stack is missing: the stack on %s cannot be stopped" % O, lambda: self.cli.rename(self.t / "gone"), ""),
                    ("a refused setting", "kn-paste would not start with its new settings", lambda: None,
                     "KS_STACK_CHECKS=('kn-paste|true'); ks_preflight_one() { return 1; }; KS_PREFLIGHT_SAID=no")):
                with self.subTest(what=what, old=old):
                    self.setUp()
                    self.stack(old)
                    prepare()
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
        self.refused("docker", "and Docker does not know the volume")
        self.assertNotIn("docker volume create", "\n".join(self.calls()))

    def test_refused_setting_without_a_change(self):
        self.stack("podman")
        (self.t / "docker.on").write_text("1")              # somebody installed it
        self.refused("podman", "would not start", "KS_STACK_CHECKS=('kn-paste|true'); ks_preflight_one() { return 1; }; KS_PREFLIGHT_SAID=no")

    def test_container_still_runs(self):
        for old, new, stop in (("docker", "podman", "docker stop kn-db"), ("podman", "docker", "systemctl stop kn-db.service")):
            self.setUp()
            self.stack(old)
            self.runs(old, "kn-db", "db_data")              # the stack's own: stopped once more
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
        self.stack("docker")
        (self.t / "stack.sh").write_text(BUNDLE.replace("KS_STACK_READY=(kn-cache)", "KS_STACK_READY=()"))
        self.fill("docker", "cache", "x")
        self.ok("podman")
        self.assertIn("docs has no volume cache in the new stack: its data stays with Docker, in %s (" % self.data("docker", "cache"), self.said)
        self.assertEqual((self.has("docker", "cache"), self.has("podman", "cache")), ("saved", None))

    def test_units_of_docker(self):
        """A restart before the images are here must not bring Docker back"""
        self.stack("docker")
        unit = self.t / "fs/etc/systemd/system/kiwi-stack.service"
        unit.write_text("[Unit]\nAfter=docker.service\nRequires=docker.service\n")
        self.ok("podman")
        self.assertEqual(unit.read_text(), "[Unit]\nAfter=docker.service\n")

    def test_only_our_target_goes(self):
        self.stack("docker")
        at = self.t / "fs/etc/systemd/system/kiwi-stack.target"
        for text, stays in (("[Unit]\nDescription=mine\n", True), ("# kiwi-server stack — generated\n", False)):
            at.write_text(text)
            self.ok("docker")
            self.assertEqual(at.exists(), stays)

    def test_size_of_a_stack_at_work(self):
        r = self.bash("trap 'echo ended; exit 9' ERR; du() { echo '5000 x'; return 1; }; ks_size \"$(ks_volume_bytes /x)\"")
        self.assertEqual((r.returncode, r.stdout), (0, "5.0 KB"), r.stderr)

    def test_whole_role_for_a_change(self):
        self.stack("docker")
        r = self.bash("ks_stack_parts_ready", "podman")
        self.assertEqual((r.returncode, "the container runtime changes: the whole role instead" in r.stdout), (1, True), r.stderr)


if __name__ == "__main__":
    unittest.main()
