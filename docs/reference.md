# Files and variables

This page lists what kiwi-stack expects in a bundle and what it leaves on the
machine. kiwi-modules, kiwi-server and every machine that was already applied
rely on these names. A change to one of them breaks compatibility, so it is
checked against kiwi-server's stored test bundle first.

## The bundle

The file `stack.sh` is sourced by bash. It only sets variables whose names
start with `KS_`.

| Variables | What they say |
|---|---|
| `KS_HOST`, `KS_HOSTNAME`, `KS_DOMAIN`, `KS_TARGET`, `KS_ROLE`, `KS_ADMIN_USER`, `KS_TIMEZONE` | The machine: its names, its system, its role, its admin user and its time zone. |
| `KS_ROLE_PRESET`, `KS_ROLE_DOCKER_SOURCE`, `KS_ROLE_DAILY_VPN_RESTART`, `KS_ROLE_WEEKLY_UPDATE` | Settings of the role: the preset, where docker comes from, and the times of the two timers. |
| `KS_STACK=1` | The bundle has a stack. |
| `KS_STACK_DIR`, `KS_STACK_USER`, `KS_STACK_PREFIX`, `KS_STACK_RUNTIME` | The stack's directory, its service user, the prefix of its container names, and `podman` or `docker`. |
| `KS_STACK_MODULES`, `KS_STACK_SERVICES`, `KS_STACK_IMAGES`, `KS_STACK_QUADLETS`, `KS_STACK_UNITS` | The modules, the containers, their images, the unit files of the containers and the host units. |
| `KS_STACK_READY` | The containers of parts kept ready for another machine (only when there are some): made and their images pulled, never started by an apply; `STACK_READY` in the stack's settings, used by `kiwi-stack ready`. |
| `KS_STACK_FILES`, `KS_STACK_DIRS` | Every file with its mode (`path:mode`), and the data directories. |
| `KS_STACK_PORTS`, `KS_STACK_SYSCTL`, `KS_STACK_KMODS` | The ports to open, the kernel settings and the kernel modules. |
| `KS_STACK_VPN_CONTAINER`, `KS_STACK_VPN_DEPENDENTS`, `KS_STACK_MESH_SUBNET`, `KS_STACK_MESH_VIA`, `KS_STACK_HOSTS`, `KS_STACK_DNS_IP`, `KS_STACK_NO_RESOLVED_STUB` | The network: the VPN client and what depends on it, the route into the mesh, the names for `/etc/hosts`, and the stack's resolver. |
| `KS_STACK_RA` | Whose IPv6 router advertisements the machine takes (only when the network says so): `none` for no router's, or the MAC addresses of the routers that count. Not set: every router's, as on any machine, and nothing is loaded. The rule is the nftables table `kiwi_ra`, kept by `kiwi-ra.service`. A machine that reaches its master over IPv6 through such a router needs it. |
| `KS_STACK_LAN_RULES` | What each group of the home network may open on this machine, one entry per group: `SUBNET all`, `SUBNET none`, or `SUBNET tcp:443,udp:51820`, with an IPv4 subnet. The first entry whose subnet holds a device counts, and a device in none of them is not limited over IPv4. Over IPv6 the groups cannot be told apart: unless every entry says `all`, only what all of them may open is open there. DNS, DHCP, NTP and ping stay open for everyone. The rules are the nftables table `kiwi_lan`, kept by `kiwi-lan.service`. Empty: the table goes. |
| `KS_STACK_VLANS` | The tagged interfaces (VLANs) of the machine, one entry each: `ID ADDRESS/PREFIX [CARD]`, with an IPv4 address. Without `CARD`, the one with the default route is used. They get no default route. They are listed in `/etc/kiwi-server/vlans` and kept by `kiwi-vlans.service`. |
| `KS_STACK_URLS` | The addresses to print after the start. |
| `KS_STACK_CHECKS` | Questions asked before the stack is written (`container|command`, podman only): the command runs with `sh -c` (written as `exec PROGRAM ARGS`, the program itself: for an image without a shell) in a throwaway container made like the named one will be (its image, its mounts, its names), without a network, with the new files mounted from a copy. A command that fails stops the apply while every file and container is still as before. Not asked when the image is not on the machine yet or nothing of that container changes. `KS_NO_PREFLIGHT=1` leaves the questions out. |
| `KS_STACK_AUTO_UPDATE` | How newer images come: `registry` with `kiwi-stack update`, anything else (`off`) with an apply. |
| `KS_STACK_NAMES_VIEW` | How the machine answers the network's names from kiwi-server's zone (`ks_stack_names`, `kiwi-stack names`): `one` (a site's gateway: every name at its one address) or `master NAME` (the same; a master that is not the network's first also answers each name at its place in its own range, for phones with the plain WireGuard app; a standby names its master). Empty: not from the zone. kiwi-server sets it once the machine's agent holds a zone. |
| `KS_SEED_ID`, `KS_SEED_FROM` | The short name of the seed, and of the seeds before it that a machine may still have, separated by spaces. |

The files are at the paths named in `KS_STACK_FILES`, relative to the bundle.
Host units are in `host-units/`, the unit files of the containers in
`quadlets/`, and the CA certificate at `kiwi/ca/kiwiCA.crt`.

## On the machine

| Path | What it is |
|---|---|
| `/usr/local/bin/kiwi-stack`, `/usr/local/lib/kiwi-stack/lib.sh` | The command and its library. |
| `/etc/kiwi-server/stack.env` | What the command needs to know about the stack: `STACK_DIR`, `STACK_USER`, `STACK_RUNTIME`, `STACK_SERVICES`, `STACK_PREFIX`, `STACK_VPN_CONTAINER`, `STACK_VPN_DEPENDENTS`, `STACK_MESH_SUBNET`, `STACK_MESH_VIA`, `STACK_UNITS`, `STACK_MODULES`, `STACK_SEED_ID`, `STACK_AUTO_UPDATE`, `STACK_IMAGES`, `STACK_NAMES_VIEW`. |
| `/etc/kiwi-server/wireguard/`, `/usr/local/lib/kiwi-stack/wg-key.sh`, `kiwi-wg-key.timer` | The WireGuard keys made on this machine (`KEY.key`, mode `0600`), the configs of a tunnel whose new key is not proven yet (`trial/`), and what looks after them. Only on a machine that has such a key. |
| `/etc/containers/systemd/` | The unit files of the containers on podman. Each begins with the line `# kiwi-server stack` and has the mode `0600`. |
| `/etc/sysctl.d/90-kiwi-stack.conf` | The kernel settings. It begins with the same line. |
| `/etc/hosts` | The network's names, in a block between two marker lines that every apply replaces. The host resolves the other machines without asking a DNS server. |
| `kiwi-stack.service` | The unit that starts the stack. |
| `/var/lib/kiwi-server/role.done`, `role.failed`, `stack.applied` | Marks of the last apply: that the first setup finished, where an apply failed, and when a bundle was last applied. |
| `/var/lib/kiwi-server/ufw-id` | The mark kiwi-stack uses to recognise its own ufw rules on this machine. |
| `/var/lib/kiwi-server/update-went-back` | One line for each container an update found [not well on its new image](usage.md#when-a-new-image-does-not-work): `NAME IMAGE NEW OLD WHEN KIND WHY`, with the image name the stack uses, the IDs of the new and the old image, the time in UTC, `back` (it went back to the old image), `kept` (it stays on the new one) or `moved` (it runs the new image, but its image name points at the old one again, so it starts that one at its next start), and why. A line goes when the registry has another image, with `kiwi-stack update --forget NAME`, when a kept container is healthy later, or when the stack no longer has that container or that image name. |
| `/var/lib/kiwi-server/stack-images` | What [`kiwi-stack old-images`](usage.md#old-images) goes by. A line `repository NAME` for each repository the stack uses or used, while an image of it is on the machine. A line `ran CONTAINER NOW BEFORE` for each container of the stack, with the IDs of the image it runs and of the one it ran before. |
| `/etc/kiwi-server/silenced` | What an apply keeps out of the log ([known noise](apply.md#known-noise-in-the-log)), one line each: `NAME SINCE MESSAGE`, with the date in UTC. The file is gone when nothing is silenced. |
| `/run/kiwi-stack/apply-snapshot` | Each container of the stack as an apply found it at its start (`NAME ID STATE HEALTH`), which its check compares with. |
| `localhost/kiwi-stack-before:NAME` | A tag on the image a container had before an update kept it on a new one, so that the image stays on the machine for `kiwi-stack update --go-back NAME`. |
| `/var/log/kiwi-server-role.log` | The log of every apply. |

The names say `kiwi-server` because a machine installed by kiwi-server and a
machine applied by hand end up the same.

## A container with a condition

A service in the bundle's `docker-compose.yml` can name a command that has to succeed before the
container starts:

```yaml
services:
  kn-app:
    x-kiwi-check: /usr/bin/bash /home/user/docker/kiwi/through-vpn.sh has 172.28.0.40
```

kiwi-stack asks it before each `docker compose up`. When the command fails, this container and those
that need it (`depends_on`, or its network) do not start, or are removed when they run. The rest of
the stack starts, and `kiwi-stack verify` names what is missing. With podman, kiwi-modules writes the command into the
container's unit as `ExecStartPre`.

Several commands are joined with ` && `. Podman's unit gets a line for each.

A container whose data lies outside the stack's directory asks for its disk this way:

```yaml
    x-kiwi-check: /usr/local/bin/kiwi-stack mounted /mnt/data/photos
```

`kiwi-stack mounted` fails when `/etc/fstab` names a disk for one of the folders, or for a folder below it, and that disk is not
mounted. An entry with `noauto` does not count. A link on a mounted disk is followed to the disk it leads to. The answer comes from the
kernel's list of mounts, so an NFS server that does not answer keeps no container down. `mounted --above` asks only for the disk a folder
lies on, not for one below it. On docker, a disk mounted inside the stack's own folder counts without such a line. Podman's units
have `RequiresMountsFor=` for that.

- `kiwi-stack verify` names the disk and exits with 1. An apply names it too and goes on: a missing disk does not fail it.
- An apply ends before it writes anything of the stack when the stack's own folder lies on a missing disk.
- Once the disk is mounted, the container starts by itself; one that needs several disks starts with the last of them. The unit
  `kiwi-stack-disks` waits for them while one is missing, and mounts a disk that comes later than systemd waits at a boot. A disk that was mounted since the start and is not now (you
  unmounted it, or it broke off) stays as it is until you mount it. `kiwi-stack stop` ends the wait.
- After a power cut docker starts its containers before `kiwi-stack start` runs. One that began on the empty folder is stopped then,
  and starts again with the disk.
