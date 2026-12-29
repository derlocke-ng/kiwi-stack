"""May an update be taken back? Asked with stand-ins for the runtime: no answer is no consent."""
from pathlib import Path
import re
import subprocess
import unittest

SOURCE = (Path(__file__).resolve().parents[1] / "kiwi-stack").read_text()
CODE = "\n".join(re.search(r"^%s\(\) \{.*?^\}" % n, SOURCE, re.M | re.S)[0] for n in ("may_go_back", "looked_at", "name_held")) + """
declare -A WAS_REF=([app]=repo) WAS_GOBACK=([app]=true) NEVER_NOW WAS_GOOD
STACK_RUNTIME=podman GOBACK_LABEL=label
starts_as() { echo "$2"; }
ctr() {
    case $1 in
        ps) lists=$(( $(cat lists 2>/dev/null || echo 0) + 1 )); echo $lists > lists
            [[ $lists != "${list_fails:-}" ]] || return 125
            if (( lists == 1 )); then echo "$there"; else echo "${later-$there}"; fi ;;
        container) [[ $5 != "${blind:-}" ]] || return 125
            case $5 in app) echo "repo|true" ;; db) echo "repo|false" ;; *) echo "other|" ;; esac ;;
    esac
}
"""


class GoBack(unittest.TestCase):
    def ask(self, what, setup):
        r = subprocess.run(["bash", "-c", "set -uo pipefail; cd $(mktemp -d); " + CODE + setup + "\n" + what + " app; echo rc=$?"],
                           capture_output=True, text=True, timeout=10)
        self.assertEqual(r.stderr, "")
        return r.stdout.split("rc=")[0].strip(), int(r.stdout.split("rc=")[1])

    def test_only_what_was_looked_at_agrees(self):
        for setup, may, held in (("there='app web'", 0, ""), ("there=$'app\\nweb'", 0, ""), ("there=$'app\\ndb'", 1, "db"),
                                 ("there=app list_fails=1", 1, "perhaps a container that could not be looked at"),
                                 ("there=$'app\\ndb' blind=db", 1, "db"),
                                 ("there=$'app\\ndb' blind=db list_fails=2", 1, "db"),
                                 ("there=$'app\\njob' blind=job later=app", 0, "")):       # gone meanwhile
            with self.subTest(setup=setup):
                self.assertEqual(self.ask("may_go_back", setup)[1], may)
                self.assertEqual(self.ask("name_held", setup), (held, int(not held)))


if __name__ == "__main__":
    unittest.main()
