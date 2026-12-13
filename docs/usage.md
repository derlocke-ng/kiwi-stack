# Using kiwi-stack

Every command runs on the machine, as root.

| Command | What it does |
|---|---|
| `kiwi-stack apply DIR` | Installs the bundle in `DIR` and starts the stack. [What apply does](apply.md) lists the steps. |
| `kiwi-stack status` | Shows the containers and the host units, and names every container that is not running. |
| `kiwi-stack verify` | Checks that every container of the stack is running. It exits with 1 and their names when one is not. A container that runs but fails its own health check is named too ("unhealthy"); that alone is not a failure. |
| `kiwi-stack start` | Starts the whole stack, then the host units. |
| `kiwi-stack stop` | Stops the host units and the stack. |
| `kiwi-stack restart` | Stops and starts the stack. |
| `kiwi-stack logs [service]` | Follows the log of one container, or of all of them. |
| `kiwi-stack update` | Fetches newer images and restarts the containers that got one. |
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

## Updates

`kiwi-stack update` only fetches images when the bundle allows automatic
updates (`STACK_AUTO_UPDATE` is `registry`, the default). Otherwise images
change with the next apply. When the bundle asks for a weekly update, a timer
runs this command.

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
