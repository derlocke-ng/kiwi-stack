# Using kiwi-stack

Every command runs on the machine, as root.

| Command | What it does |
|---|---|
| `kiwi-stack apply DIR` | Installs the bundle in `DIR` and starts the stack. [What apply does](apply.md) lists the steps. |
| `kiwi-stack status` | Shows the containers and the host units, and names every container that is not running or not healthy. It looks once and does not wait: a container whose health check has not passed yet is named as still starting. It also names every container an update [went back](#when-a-new-image-does-not-work) for. |
| `kiwi-stack verify` | Checks that every container of the stack is running, and healthy where it has a health check of its own. [How verify waits](#how-verify-waits) says how long it waits. It exits with 1 and names each container that is not running or not healthy; for an unhealthy one it also shows the last line its health check wrote. |
| `kiwi-stack start` | Starts the whole stack, then the host units. |
| `kiwi-stack stop` | Stops the host units and the stack. |
| `kiwi-stack restart` | Stops and starts the stack. |
| `kiwi-stack logs [service]` | Follows the log of one container, or of all of them. |
| `kiwi-stack update` | Fetches newer images and restarts the containers that got one. It then checks each of them, and a container that is not well goes back to the image it had ([Updates](#updates)). |
| `kiwi-stack vpn-restart` | Restarts the VPN client and the containers that depend on it. A daily timer runs this when the bundle asks for it. |
| `kiwi-stack held` | Restarts the services a change left waiting (`/etc/kiwi-server/restart-pending`) and runs the parts' own scripts that waited with them. kiwi-server's agent runs it in the machine's update window, or when a person says so. Says `nothing is held` when nothing waits. |
| `kiwi-stack endpoint` | For a master that is named, not numbered: resolves the name in `wg0.conf` and, when the address is another than before, writes `wg0.resolved.conf` anew and restarts the VPN client. `kiwi-stack-endpoint.timer` runs it every minute. Does nothing when the config gives an address. |
| `kiwi-stack mesh-route` | Sets the machine's route of the mesh again: through the container its stack routes the mesh through (the VPN server on a master, the VPN client on a node). That container's unit runs it after each start, so a restart of it alone, by hand, after a crash or by an update, keeps the machine in the mesh. Does nothing where the stack routes no mesh. |
| `kiwi-stack names [ZONE]` | Writes how this machine answers the network's names into the folder its Pi-hole reads (`names/zone.hosts`), from the zone kiwi-server's agent keeps (`/var/lib/kiwi-server/engine/names/zone.tsv`, or `ZONE`). Only when the bundle says how it answers (`STACK_NAMES_VIEW`): a master with the addresses in its master's range, a site's gateway with its site's LAN addresses. Without it, it does nothing; a view it wrote before goes. Nothing sets it yet. |
| `kiwi-stack ready [list\|start\|stop] [CONTAINER...]` | The containers of parts this machine keeps ready for another one (a standby): `list` says each one's state; `start` starts them (kiwi-server's switch does), `stop` stops them. An apply makes them and never starts them. |
| `kiwi-stack backup` | Saves the machine's data now. |
| `kiwi-stack snapshots` | Lists the saved states. |
| `kiwi-stack restore` | Brings data back from a saved state. |
| `kiwi-stack address` | Says which address the machine has at home and whether it is fixed. |
| `kiwi-stack address ADDRESS/PREFIX GATEWAY [DNS...]` | Gives the machine a fixed address, where systemd-networkd runs the network (Armbian). When the new address does not work, what it had before comes back within a minute. |

A *host unit* is a systemd unit that a module needs on the host itself and
not in a container, for example the routing of a gateway.

## How verify waits

A *health check* is a command that a container runs every few seconds to say
whether it works. Its state is `starting` until the check passes for the first
time, then `healthy`, or `unhealthy` once it has failed too often.

`kiwi-stack verify` first waits up to about a minute until every container runs. Then
it waits for the containers that have a health check:

- `healthy` is fine.
- `unhealthy` fails at once. verify names the container and the last line its
  check wrote.
- `starting` is waited for. A container gets as long as its own check may take
  to decide: its start period, plus its interval times its retries, plus
  10 seconds. verify never waits longer than 300 seconds in total; set
  `KS_HEALTH_WAIT` to another number of seconds to change that. A container
  that is still starting when its own time is over fails. One whose own time is
  longer than that limit is named as still starting, and that is not a failure.

A container without a health check only has to run, as before. An apply runs
`kiwi-stack verify` as its last step, so an apply fails when a container is
not healthy.

## Updates

`kiwi-stack update` only fetches images when the bundle allows automatic
updates (`STACK_AUTO_UPDATE` is `registry`, the default). Otherwise images
change with the next apply. When the bundle asks for a weekly update, a timer
runs this command.

### When a new image does not work

After an update, kiwi-stack checks every container that got a new image. It
waits as [verify](#how-verify-waits) does. A container without a health check
must keep running for 30 seconds without a restart (`KS_UPDATE_SETTLE` sets
another number of seconds).

When a container is not well on its new image, kiwi-stack goes back:

1. The image name the stack uses (for example `docker.io/library/nginx:1-alpine`)
   points at the image the container had before the update again. This is a
   tag on the machine. A restart, a reboot and the next apply all start the old
   image, because an apply only pulls images that the machine does not have.
2. The container restarts on the old image, and kiwi-stack checks that it is
   well there.
3. The update says `went back: kn-nginx 1a2b3c4d5e6f unhealthy, 0f9e8d7c6b5a restored`
   (the container, the new image, why, the old image) and writes the same facts
   to `/var/lib/kiwi-server/update-went-back`. `kiwi-stack status` shows them
   too.

The next updates leave that container on the old image as long as the
registry still has the image it went back from. When the registry has a newer
one, the next update tries it and checks it in the same way. If you want an
update to try the same image again, delete
`/var/lib/kiwi-server/update-went-back`.

`kiwi-stack update` exits with 1 when a container is left not well: when the
old image cannot be put back, or when the old image does not work either.

Known gaps:

- An image that the stack names by its digest (`name@sha256:…`) never changes
  with an update, so it never goes back either.
- A machine that has no copy of the old image cannot go back. A master that
  runs in RAM pulls every image again at each boot and keeps no old copies.
- With podman, while a container has gone back, the update does not run
  `podman auto-update`, because that would bring the image that went back
  again. It pulls each newer image itself, compares it with the one that went
  back, and restarts only the containers that got another one.

## Backups

`backup`, `snapshots` and `restore` exist on a machine that has the `backup`
module. On any other machine they say so and stop. kiwi-server's page
[Backups](https://kiwi-network.eu/docs/server/operations/#backing-up-the-machines-data) describes
how backups are set up and restored.

## A first run by hand

```bash
sudo kiwi-stack apply /tmp/sh3.bundle
sudo kiwi-stack status
```

The bundle `/tmp/sh3.bundle` was rendered with kiwi-modules on another
computer and copied to the machine.
