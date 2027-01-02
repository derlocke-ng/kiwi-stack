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
| `KS_VERSION` | Who made the bundle and which version, shown in the apply log and in `stack.env`. |
| `KS_HOST`, `KS_HOSTNAME`, `KS_DOMAIN`, `KS_TARGET`, `KS_ROLE`, `KS_ADMIN_USER`, `KS_TIMEZONE` | The machine: its names, its system, its role, its admin user and its time zone. |
| `KS_ROLE_PRESET`, `KS_ROLE_DOCKER_SOURCE`, `KS_ROLE_DAILY_VPN_RESTART`, `KS_ROLE_WEEKLY_UPDATE` | Settings of the role: the preset, where docker comes from, and the times of the two timers. |
| `KS_ROLE_REGISTRY_MIRRORS`, `KS_ROLE_CACHE_AT` | List mirrors in order, separated by spaces. Docker only mirrors `docker.io`. Give it an HTTPS host such as `cache.site` or `https://cache.site/` without a repository path. Either spelling enables the LAN check before system updates. The second list gives the last known LAN address of each cache as `NAME ADDRESS`. |
| `KS_ROLE_APT_PROXY` | On Debian and Armbian, an optional `http://HOST:PORT` for HTTP sources at `deb.debian.org` and `security.debian.org`. Other sources go direct, as do these when the proxy is away. |
| `KS_STACK=1` | The bundle has a stack. |
| `KS_STACK_DIR`, `KS_STACK_USER`, `KS_STACK_PREFIX`, `KS_STACK_RUNTIME` | The stack's directory, its service user, the prefix of its container names, and `podman` or `docker`. |
| `KS_STACK_MODULES`, `KS_STACK_SERVICES`, `KS_STACK_IMAGES`, `KS_STACK_QUADLETS`, `KS_STACK_UNITS` | The modules, the containers, their images, the unit files of the containers and the host units. |
| `KS_STACK_READY` | The containers of parts kept ready for another machine (only when there are some): made and their images pulled, never started by an apply; `STACK_READY` in the stack's settings, used by `kiwi-stack ready`. |
| `KS_STACK_LEASED` | This machine's containers that have a standby. They run by permission from `kiwi-lease`, which calls `kiwi-stack lease`. |
| `KS_STACK_APPS` | One entry per app, `APP\|CONTAINERS\|FILES\|UNITS`, with spaces between names in each list. An apply uses this to keep an app as it is when its backup fails. |
| `KS_STACK_FILES`, `KS_STACK_DIRS` | Every file with its mode (`path:mode`), and the data directories. |
| `KS_STACK_LIVE` | Files a part reads again by itself, relative to the stack's folder. Changing one alone calls for no restart. |
| `KS_STACK_PORTS` | Ports to open, one per entry. Use a number, a range or a service name, optionally with `/tcp` or `/udp`. Examples include `443/tcp`, `2456-2458/udp`, `domain` and `http-alt/tcp`. The apply reports and skips invalid entries and unknown services. |
| `KS_STACK_SYSCTL`, `KS_STACK_KMODS` | The kernel settings and the kernel modules. |
| `KS_STACK_VPN_CONTAINER`, `KS_STACK_VPN_DEPENDENTS`, `KS_STACK_MESH_SUBNET`, `KS_STACK_MESH_VIA`, `KS_STACK_HOSTS`, `KS_STACK_DNS_IP`, `KS_STACK_NO_RESOLVED_STUB` | The network: the VPN client and what depends on it, the route into the mesh, the names for `/etc/hosts`, and the stack's resolver. |
| `KS_STACK_NTP` | Time servers to ask first, with the public pool behind them. With none listed, kiwi-stack sets up public servers with NTS where it uses chrony. |
| `KS_STACK_NAMES_ASK` | Whom to ask for the network's names, as `DOMAIN PIHOLE GATEWAY [MASTER...]`. Use `-` for a missing Pi-hole or gateway. While the stack runs, the machine asks its own Pi-hole first if it has one. |
| `KS_STACK_RA` | Whose IPv6 router advertisements the machine takes (only when the network says so): `none` for no router's, or the MAC addresses of the routers that count. Not set: every router's, as on any machine, and nothing is loaded. The rule is the nftables table `kiwi_ra`, kept by `kiwi-ra.service`. A machine that reaches its master over IPv6 through such a router needs it. |
| `KS_STACK_LAN_RULES` | What each group of the home network may open on this machine, one entry per group: `SUBNET all`, `SUBNET none`, or `SUBNET tcp:443,udp:51820`, with an IPv4 subnet. The first entry whose subnet holds a device counts, and a device in none of them is not limited over IPv4. Over IPv6 the groups cannot be told apart: unless every entry says `all`, only what all of them may open is open there. DNS, DHCP, NTP and ping stay open for everyone. The rules are the nftables table `kiwi_lan`, kept by `kiwi-lan.service`. Empty: the table goes. |
| `KS_STACK_VLANS` | The tagged interfaces (VLANs) of the machine, one entry each: `ID ADDRESS/PREFIX [CARD]`, with an IPv4 address. Without `CARD`, the one with the default route is used. They get no default route. They are listed in `/etc/kiwi-server/vlans` and kept by `kiwi-vlans.service`. |
| `KS_STACK_URLS` | The addresses to print after the start. |
| `KS_STACK_CHECKS` | Checks before copying the stack's files (`container\|command`). A throwaway container runs `sh -c` or, for `exec PROGRAM ARGS`, the program itself. It has no network and reads copies of the new files. A refusal stops the apply. Exit codes 124 to 127 give a warning and the apply goes on. The check is skipped if the image is missing or the service and the files checked are unchanged. `KS_NO_PREFLIGHT=1` skips these checks. The WireGuard key check still runs. |
| `KS_STACK_AUTO_UPDATE` | With `registry` (also the default when empty), `kiwi-stack update` fetches newer images. With any other value, such as `off`, an apply fetches them. |
| `KS_STACK_NAMES_VIEW` | How the machine answers the network's names from kiwi-server's zone (`ks_stack_names`, `kiwi-stack names`): `one` (a site's gateway: every name at its one address) or `master NAME` (the same; a master that is not the network's first also answers each name at its place in its own range, for phones with the plain WireGuard app; a standby names its master). Empty: not from the zone. kiwi-server sets it once the machine's agent holds a zone. |
| `KS_SEED_ID`, `KS_SEED_FROM` | The short name of the seed, and of the seeds before it that a machine may still have, separated by spaces. |

Only a full role sets the hostname and time zone. A bundle apply logs
`KS_HOSTNAME` and leaves the machine's name and time zone alone. `KS_HOST`,
`KS_DOMAIN`, `KS_TARGET` and `KS_ROLE_PRESET` describe the role to its generator.

The files are at the paths named in `KS_STACK_FILES`, relative to the bundle.
Host units are in `host-units/`, the unit files of the containers in
`quadlets/`, and the CA certificate at `kiwi/ca/kiwiCA.crt`.

## Settings for one run

| Variable | What it does |
|---|---|
| `KIWI_STACK_LIB` | Gives the command another path to `lib.sh`. |
| `KS_HOLD_RESTARTS=1` | Lets [restarts wait for the update window](apply.md#restarts-that-wait) on Podman and Docker. |
| `KIWI_NO_BACKUP_FOR`, `KIWI_UPDATE_NO_BACKUP=1` | Skip the backup before a new version for named apps on apply or held, or for all apps on apply, held or update. |
| `KIWI_DATA_FROM="APP:docker"` | Which data an app goes on with when [both runtimes have some](apply.md#a-change-of-the-container-runtime), `docker` or `podman`. Several are separated by spaces. |
| `KS_TIMES=1` | Shows changed files and how long apply steps took from half a second on. |
| `KS_HEALTH_WAIT`, `KS_RESTORE_WAIT`, `KS_UPDATE_SETTLE` | Seconds to wait for [health checks and restores](usage.md#how-verify-waits), and for a container without a check after an update. Defaults are 300, 900 and 30. |

## Questions for a program

Two questions end an apply until somebody answers them. Right before the sentence that asks, the apply prints a line for programs:

| Line | The answer |
|---|---|
| `kiwi-asks: without-backup APP` | `KIWI_NO_BACKUP_FOR=APP`, see [the backup before a new version](apply.md#an-app-that-waits-for-its-backup). |
| `kiwi-asks: data-from APP NOW docker=BYTES@TIME podman=BYTES@TIME` | `KIWI_DATA_FROM="APP:docker"` or `"APP:podman"`, see [a change of the container runtime](apply.md#a-change-of-the-container-runtime). One line per app. |

`NOW` is the runtime the app runs on. `BYTES` and `TIME` cover the app's volumes that are asked about: their size, and when they were
last written (Unix time). `?` for `BYTES` means the size is unknown. `-` in place of `BYTES@TIME` means this runtime has no such volume.

## On the machine

| Path | What it is |
|---|---|
| `/usr/local/bin/kiwi-stack`, `/usr/local/lib/kiwi-stack/lib.sh` | The command and its library. |
| `/etc/kiwi-server/stack.env` | The stack's settings. See the list below. |
| `/etc/kiwi-server/wireguard/`, `/usr/local/lib/kiwi-stack/wg-key.sh`, `kiwi-wg-key.service`, `kiwi-wg-key.timer` | The WireGuard keys made on this machine (`KEY.key`, mode `0600`), the configs of a tunnel whose new key is not proven yet (`trial/`), and what looks after them. |
| `/etc/containers/systemd/` | The unit files of the containers on podman. Each begins with the line `# kiwi-server stack` and has the mode `0600`. |
| `/etc/sysctl.d/90-kiwi-stack.conf` | The kernel settings. It begins with the same line. |
| `/etc/sysctl.d/60-kiwi-stack-ra-INTERFACE.conf` | The host keeps accepting router advertisements on this interface when a container runtime turns on IPv6 forwarding. |
| `/etc/modules-load.d/kiwi-MODULE.conf` | A kernel module to load at boot. |
| `kiwi-stack.service`, `kiwi-stack.target` | The service runs `start` and `stop`. The target groups the podman units. Host units and the target go in `/etc/systemd/system/`. |
| `kiwi-stack-vpn-restart.timer`, `kiwi-stack-vpn-restart.service` | The daily VPN restart, when set and there is a VPN client. |
| `kiwi-stack-endpoint.timer`, `kiwi-stack-endpoint.service` | Follow the master's name for the VPN client. The resolved config is `PREFIX-vpn-client/wg0.resolved.conf` in the stack. |
| `kiwi-stack-update.timer`, `kiwi-stack-update.service`, `kiwi-stack-update-again-*.timer` | The weekly update when set, and a temporary timer for a retry. |
| `kiwi-stack-disks.service` | A temporary unit for [missing disks](#a-container-with-a-condition). |
| `/var/lib/kiwi-server/role.done`, `role.failed`, `stack.applied` | The role script finished, a command [failed](apply.md#when-a-step-fails), or a standalone apply finished its stack steps. |
| `/var/lib/kiwi-server/ca.trusted` | The sum of the last CA certificate added to the trust store, written once the store is on the disk. |
| `/var/lib/kiwi-server/ufw-id` | The mark kiwi-stack uses to recognise its own ufw rules on this machine. |
| `/var/lib/kiwi-server/update-went-back` | One line for each container an update found [not well on its new image](usage.md#when-a-new-image-does-not-work): `NAME IMAGE NEW OLD WHEN KIND WHY`, with the image name the stack uses, the IDs of the new and the old image, the time in UTC, `back` (it went back to the old image), `kept` (it stays on the new one) or `moved` (it runs the new image, but its image name points at the old one again, so it starts that one at its next start), and why. A line goes when the registry has another image, with `kiwi-stack update --forget NAME`, when a kept container is healthy later, or when the stack no longer has that container or that image name. |
| `/var/lib/kiwi-server/stack-images` | What [`kiwi-stack old-images`](usage.md#old-images) goes by. A line `repository NAME` for each repository the stack uses or used, while an image of it is on the machine. A line `ran CONTAINER NOW [BEFORE]` for each container of the stack, with the IDs of the image it runs and of the one it ran before. |
| `/etc/kiwi-server/volumes-copied` | The last copy of each named volume at a [change of the runtime](apply.md#a-change-of-the-container-runtime): the app, the new runtime, both folders, when it was made, `begun` (with the folder of a copy that is not whole yet), `copied`, `chosen` (by `KIWI_DATA_FROM`) or `done`, and a checksum of the data. The next change goes by it. |
| `/etc/kiwi-server/silenced` | What an apply keeps out of the log ([known noise](apply.md#known-noise-in-the-log)), one line each: `NAME SINCE MESSAGE`, with the date in UTC. The file is gone when nothing is silenced. |
| `/var/lib/kiwi-server/image-pulls` | One line for each image that is being pulled: `NAME OLD-ID BOOT-ID PID`. A line left from an earlier start of the machine is [a pull that the power cut short](usage.md#a-power-cut-during-a-pull). `NAME OLD-ID - - again`: pulls are done twice until that image has come. |
| `/run/kiwi-stack/images-said` | What the start did about such lines, for `kiwi-stack status`. |
| `/run/kiwi-stack/apply-snapshot` | Each container of the stack as an apply found it at its start (`NAME ID STATE HEALTH`), which its check compares with. |
| `localhost/kiwi-stack-before:NAME` | A tag on the image a container had before an update kept it on a new one, so that the image stays on the machine for `kiwi-stack update --go-back NAME`. |
| `/var/log/kiwi-server-role.log` | The apply log, for root. Above 5 MiB the next run keeps the last 5,000 lines by default (`KS_LOG_KEEP`). |

The names say `kiwi-server` because a machine installed by kiwi-server and a
machine applied by hand end up the same.

### What stack.env keeps

| For | Settings |
|---|---|
| The stack | `STACK_DIR`, `STACK_USER`, `STACK_RUNTIME`, `STACK_PREFIX`, `STACK_SEED_ID`, `STACK_AUTO_UPDATE` |
| The parts | `STACK_MODULES`, `STACK_SERVICES`, `STACK_READY`, `STACK_LEASED`, `STACK_UNITS`, `STACK_IMAGES`, `STACK_FILES` (paths without modes), `STACK_APPS` (entries separated by semicolons) |
| The network | `STACK_VPN_CONTAINER`, `STACK_VPN_DEPENDENTS`, `STACK_MESH_SUBNET`, `STACK_MESH_VIA`, `STACK_DNS_IP`, `STACK_NAMES_VIEW`, and `STACK_NAMES_ASK` when set |

### Work still to do

| Path | What it is |
|---|---|
| `/etc/kiwi-server/restart-pending`, `/etc/kiwi-server/units-pending` | Services due to restart and a mark for host units still to run. The mark says `held` when they wait for the update window. |
| `/etc/kiwi-server/names-pending`, `/etc/kiwi-server/images-pending` | Containers still to get new names or have a change of image name checked. |
| `/etc/kiwi-server/reload-pending`, `/etc/kiwi-server/nginx.conf-before` | A proxy still to reload and the configuration to put back if it refuses the new one. |
| `/etc/kiwi-server/whole-pending` | The whole stack needs a restart for a Docker network change or a change to IPv6 on the Podman bridge. For an IPv6 change, this private file includes the requested Compose file or quadlets so a start can finish an interrupted installation. |
| `/etc/kiwi-server/backup-waits`, `/etc/kiwi-server/backup-pending` | Apps waiting for a backup (`APP SINCE WHY`) and backups due before held restarts (`APP CONTAINER...`). |
| `/run/kiwi-apply.lock`, `/run/kiwi-stack/applied` | The lock shared with kiwi-server and the time an apply reached the end of the stack steps. |
| `/run/kiwi-stack/update-postponed`, `/run/kiwi-stack/update-not-done` | When a registry did not answer and which images a one-at-a-time update missed. |
| `/run/kiwi-stack/units-read`, `/run/kiwi-stack/networkd-restart` | When systemd last read the units and whether networkd still needs a restart. |
| `/run/kiwi-stack/restoring`, `/run/kiwi-stack/restoring.ended`, `/run/kiwi-stack/starts.lock` | The restore process ID, when a restore ended and the lock docker starts share with a restore. The stack's `kiwi/backup/not-back/` lists containers kept down after a broken restore. |
| `/run/kiwi-stack/sleeping`, `/etc/kiwi/rings-stopped` | Marks for sleeping containers and switched-off Tang servers that `verify` skips. |

### The network and its cache

| Path | What it is |
|---|---|
| `/etc/systemd/network/05-kiwi-lan.network`, `/etc/NetworkManager/system-connections/kiwi-static.nmconnection` | The networkd file or NetworkManager profile for a fixed address. |
| `/etc/systemd/networkd.conf.d/50-kiwi-stack.conf` | Keeps networkd from dropping the stack's routes and rules. |
| `/etc/kiwi-server/inner.nft`, `kiwi-inner.service` | The rules that close the stack's network to everyone outside the machine ([apply](apply.md#the-stacks-network)), with a `.loaded` checksum. |
| `/etc/kiwi-server/lan.nft`, `/etc/kiwi-server/ra.nft`, `/usr/local/sbin/kiwi-vlans` | The rules for LAN groups and router advertisements (each with a `.loaded` checksum) and the script that sets up VLANs. |
| `/etc/chrony.conf`, `/etc/chrony/chrony.conf`, `/etc/systemd/timesyncd.conf.d/50-kiwi.conf` | Time servers for the clock service in use. |
| `/etc/hosts` | The bundle's names between two markers. When the machine asks DNS for network names, the block can hold just its own names and the control node's. A separate block lists caches on this LAN. |
| `/etc/systemd/resolved.conf.d/90-kiwi-stack.conf`, `/etc/containers/containers.conf.d/50-kiwi-dns.conf` | Settings to free port 53 for Pi-hole. |
| `/etc/systemd/resolved.conf.d/92-kiwi-names.conf`, `/run/systemd/resolved.conf.d/91-kiwi-stack-dns.conf` | Whom to ask for the network's names and, while the stack runs, the machine's own Pi-hole first. |
| `kiwi-names-upstream.service`, `/usr/local/lib/kiwi-stack/names-upstream.sh` | Keep the previous DNS servers for outside names if systemd-resolved learns none. |
| `/var/lib/kiwi-server/engine/names/zone.tsv`, `PREFIX-pihole/names/zone.hosts` | The agent's zone and the view `kiwi-stack names` writes in the stack. |
| `kiwi-leave.service`, `/run/kiwi-stack/leaving` | On a master, runs `stay` at start and `leave` at stop. The file names the other master. After half an hour `names` restores the usual view. |
| `/etc/kiwi-server/mirrors.conf`, `/var/lib/kiwi-stack/cache-near` | All mirrors and the last LAN check for each cache (`NAME ADDRESS near` or `away`). |
| `/etc/docker/daemon.json`, `/etc/kiwi-server/docker-daemon.json` | Docker's `registry-mirrors` and the copy kiwi-stack wrote. If you have your own file or edit it, manage the mirrors there yourself. kiwi-stack validates changes and asks Docker to reload. |
| `/etc/containers/registries.conf.d/50-kiwi-mirrors.conf`, `/etc/containers/registries.d/50-kiwi-mirrors.yaml` | Mirrors podman can try now and where it checks signatures. |
| `/etc/apt/apt.conf.d/30kiwi-proxy`, `/usr/local/bin/kiwi-apt-proxy` | How apt asks whether to use the cache. |
| `60-kiwi-cache.conf` | A drop-in for `rpm-ostreed-automatic.service`, `apt-daily.service` and `apt-daily-upgrade.service` to run `cache-near` before updates. |

## A container with a condition

A service in the bundle's `docker-compose.yml` can name a command that has to succeed before the
container starts:

```yaml
services:
  kn-app:
    x-kiwi-check: /usr/bin/bash /home/user/docker/kiwi/through-vpn.sh has 172.28.0.40
```

Before bringing up the stack with docker, kiwi-stack runs the checks for services outside
profiles. If a `mounted` check times out, a running container stays up. When a check says no,
the container and those that need it (`depends_on` or its network) stay down or are
removed if already running. The rest of the stack starts. With podman, kiwi-modules
writes the command into the container's unit as `ExecStartPre`.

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
