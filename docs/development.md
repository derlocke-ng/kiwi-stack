# Development

kiwi-stack is two files: the command `kiwi-stack` and the library `lib.sh`.
The library holds everything `apply` does. kiwi-server pastes the same
library into the script that sets up a machine at its first boot, so a change
here reaches every machine of a fleet.

## Run the checks

```bash
bash tests/check.sh
```

It needs `shellcheck` and Python 3. It checks what can be checked without a machine: both
scripts parse, `shellcheck` finds nothing, and the command answers sensibly
when it is called without a bundle or without root.

Where it can make a network namespace (as root, in a user namespace, or with
`sudo`) and finds `nft`, it also loads the firewall table for the LAN groups
into this kernel and tries a machine's ports from a device beside it, over
IPv4 and IPv6 (`tests/lan-netns.sh`). It also tries the rule for IPv6 router
advertisements (`tests/ra-netns.sh`) and [the stack's network](apply.md#the-stacks-network)
from every side, with its table and without it (`tests/inner-netns.sh`, about a minute). It says which checks it left out.

The checks above include the stack, ufw, usage and reference tests. They use
temporary files and stand-ins for system tools. You can run them on their own.

```bash
cd tests && python3 -m unittest test_stack test_ufw test_usage
```

`tests/docker-only-changed.sh` tries with docker itself which containers an
apply replaces, restarts or leaves running. It runs by hand, as root, on a
throwaway VM.

`tests/old-images-podman.sh` tries which old images go with podman itself, in a
store of images of its own that it makes and removes. It needs podman, takes
about ten seconds and is not part of `tests/check.sh`.

Whether an apply works on a real system is tested with kiwi-server on real
machines. There is no test here that installs a stack.

One script tries a part against systemd itself, in a container whose first
process is systemd, without a network:

```bash
bash tests/timer-systemd.sh
```

It needs podman and takes about ten minutes. It shows that a timer whose
time is changed while it runs, or passes while the stack is stopped, would
start its service at once, and that the timers of kiwi-stack and of its parts
do not. It is not part of `tests/check.sh`.

## What CI checks

For every pull request and every change of `main`, on Ubuntu:
`bash tests/check.sh`, with the test in a network namespace. A newer push to a
pull request ends the run of the one before it.

## Release

The version is the `VERSION` line in `kiwi.manifest`, and `CHANGELOG.md` gets
an entry. When a change with a new version reaches the `main` branch, a
workflow makes the tag `vX.Y.Z` and the release. Nothing is tagged by hand.

## How kiwi-server takes a release

kiwi-server carries a copy of `kiwi-stack` and `lib.sh`. Its script
`tools/vendor.sh` copies a release in by tag, and its file `VENDORED` names
the tag. A change here reaches a fleet when kiwi-server has taken the release
and has been released itself.

## Compatibility

The variable names of the bundle and the files on the machine are listed in
[Files and variables](reference.md). Machines that were applied long ago
still carry them. Add names; do not rename or remove one without a plan for
the machines that have the old one.
