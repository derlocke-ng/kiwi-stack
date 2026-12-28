# Using kiwi-stack

Every command runs on the machine, as root.

| Command | What it does |
|---|---|
| `kiwi-stack apply DIR` | Installs the bundle in `DIR` and starts the stack. [What apply does](apply.md) lists the steps. A bundle that needs a newer kiwi-stack is refused before anything changes. |
| `kiwi-stack status` | Shows the containers and the host units, and names every container that is not running or not healthy. It looks once and does not wait: a container whose health check has not passed yet is named as still starting. It also names every container an update [went back](#when-a-new-image-does-not-work) for, or left on a new image it is not well on. |
| `kiwi-stack verify` | Checks that every container of the stack is running, and healthy where it has a health check of its own. [How verify waits](#how-verify-waits) says how long it waits. It exits with 1 and names each container that is not running or not healthy; for an unhealthy one it also shows the last line its health check wrote. |
| `kiwi-stack start` | Starts the host units that say `Before=kiwi-stack.service`, the whole stack, then the other host units. A calendar timer among them whose time passed while the stack was stopped waits for its next time, unless its unit sets `Persistent=true`, as the backup does: that one runs now. |
| `kiwi-stack stop` | Stops the host units and the stack. |
| `kiwi-stack restart` | Stops and starts the stack. |
| `kiwi-stack logs [service]` | Follows the log of one container, or of all of them. |
| `kiwi-stack update` | Fetches newer images and restarts the containers that got one. It then checks each of them ([Updates](#updates)). |
| `kiwi-stack update --go-back NAME` | Puts the container `NAME` back on the image it had before an update that left it on a new image it was not well on, and checks it there. |
| `kiwi-stack update --forget NAME` | Forgets what an update noted for the container `NAME`. The next update takes the newest image for it again. |
| `kiwi-stack vpn-restart` | Restarts the VPN client and the containers that depend on it. A daily timer runs this when the bundle asks for it. |
| `kiwi-stack held` | Restarts the services a change left waiting (`/etc/kiwi-server/restart-pending`) and runs the parts' own scripts that waited with them. An app that gets a new version is backed up first; if that fails, it [waits](apply.md#an-app-that-waits-for-its-backup) and the others restart. kiwi-server's agent runs it in the machine's update window, or when a person says so. Says `nothing is held` when nothing waits. |
| `kiwi-stack old-images` | Removes the images of the stack's own repositories that nothing needs any more, and says what went and how much room that gave. An update and an apply that ended well do this themselves ([Old images](#old-images)). |
| `kiwi-stack endpoint` | For a master that is named, not numbered: resolves the name in `wg0.conf` and, when the address is another than before, writes `wg0.resolved.conf` anew and restarts the VPN client. `kiwi-stack-endpoint.timer` runs it every minute. Does nothing when the config gives an address. |
| `kiwi-stack mesh-route` | Sets the machine's route of the mesh again: through the container its stack routes the mesh through (the VPN server on a master, the VPN client on a node). That container's unit runs it after each start, so a restart of it alone, by hand, after a crash or by an update, keeps the machine in the mesh. Does nothing where the stack routes no mesh. |
| `kiwi-stack names [ZONE]` | Writes how this machine answers the network's names into the folder its Pi-hole reads (`names/zone.hosts`), from the zone kiwi-server's agent keeps (`/var/lib/kiwi-server/engine/names/zone.tsv`, or `ZONE`). Only when the bundle says how it answers (`STACK_NAMES_VIEW`): every name at its one address, the same on a master and on a site's gateway; a second master in use also at the name's place in its range for phones. Without it, it does nothing; a view it wrote before goes. kiwi-server's agent runs it at every report; an apply writes the view too. |
| `kiwi-stack ready [list\|start\|stop] [CONTAINER...]` | The containers of parts this machine keeps ready for another one (a standby): `list` says each one's state; `start` starts them (kiwi-server's switch does), `stop` stops them. An apply makes them and never starts them. |
| `kiwi-stack wg-key make` | Makes a WireGuard key for this machine and prints its public half; the private half stays in `/etc/kiwi-server/wireguard/`. kiwi-server asks for it (`kiwi-server rotate NETWORK machine-key NAME`). `kiwi-stack wg-key has PUBLIC` says whether the machine holds a key, `state` which key each tunnel has and whether its master answered with it, `tidy` removes the keys no config names. See [WireGuard keys made on the machine](#wireguard-keys-made-on-the-machine). |
| `kiwi-stack backup` | Saves the machine's data now. |
| `kiwi-stack snapshots` | Lists the saved states. |
| `kiwi-stack restore` | Brings data back from a saved state. |
| `kiwi-stack mounted FOLDER...` | Exits with 1 and names the disk when one of the folders needs a disk that `/etc/fstab` names and that is not mounted. [Containers ask this](reference.md#a-container-with-a-condition) before they start. |
| `kiwi-stack address` | Says which address the machine has at home and whether it is fixed. |
| `kiwi-stack address ADDRESS/PREFIX GATEWAY [DNS...]` | Gives the machine a fixed address, where systemd-networkd runs the network (Armbian). When the new address does not work, what it had before comes back within a minute. |

A *host unit* is a systemd unit that a module needs on the host itself and
not in a container, for example the routing of a gateway.

## WireGuard keys made on the machine

A VPN config whose private key was made on this machine comes without it: its
`PrivateKey` line is empty and `# PublicKey = …` names the key. An apply fills
the line in. When the machine does not hold that key (it was installed anew),
the apply stops before it changes anything.

When a config with another private key takes the place of the one a tunnel had,
both are kept in `/etc/kiwi-server/wireguard/trial/` until the master answers a
ping through the tunnel. `kiwi-wg-key.timer` looks every minute. After 150
seconds of silence the tunnel takes the other config and starts again, and so
on, waiting twice as long each time (at most an hour). A restart that waits for
the update window is not a silence: the tunnel still runs with the key it had.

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

A container without a health check only has to run, as before. A container
that `kiwi-stack verify` cannot find at all counts as not running once its
time is over.

An apply runs `kiwi-stack verify` after it has started the stack. There, verify
judges what this apply did. The apply notes each container at its start, and
verify fails only for a container that the apply made, started or restarted,
or that was restarted with one of those. A container the apply did not touch,
and one that was not well already when the apply began (for example one that
restarts itself every few minutes), is named, but the apply does not fail for
it. So a part that has been failing since yesterday does not stop every apply
of the machine. When verify fails, the apply still runs its remaining steps
and fails at its end.

## Updates

`kiwi-stack update` only fetches images when the bundle allows automatic
updates (`STACK_AUTO_UPDATE` is `registry`, the default). Otherwise images
change with an apply: it asks the registry for every image and restarts the
containers that run an earlier one. When kiwi-server holds restarts for the
machine's maintenance window, these restarts wait for it too. When the bundle asks for a weekly update, a timer
runs this command.

After an update that restarted a container of the stack, kiwi-stack starts the
host units again: a host unit can work inside a container, and that container
is another one now. An update that restarted no container leaves the host
units and their timers as they run.

An update makes a backup first, on a machine that has the `backup` module.
With podman it asks beforehand whether any image is newer
(`podman auto-update --dry-run`, which pulls nothing). When none is, it makes
no backup and updates nothing; what comes later is taken by the next update,
with its backup. It makes the backup whenever that question has no clear
answer, and always with docker.

An update waits while an apply runs on the machine. Both take the lock
`/run/kiwi-apply.lock`, which kiwi-server's apply and its machine agent use too.
The update makes its backup first and then waits for the lock. After 15 minutes
it gives up, exits with 75 and is tried again six hours later; the update timer
does not count that as a failure. `--go-back` and `--forget` wait the same way,
but nothing is tried again for them. If an apply ran during the backup, the
update makes another backup while it holds the lock.

`kiwi-stack apply DIR` says when it has to wait for an update or another apply.
It waits up to 15 minutes and exits with 75 if the lock is still taken.

With podman, a running container can carry another image name than its unit
file. That is so after an apply gave the unit file
[another name for the same image](apply.md#another-name-for-the-same-image)
and restarted nothing. `podman auto-update` asks the registry for the name the
container was made with, so the update does not let it update anything then.
It only lets podman list the containers (`podman auto-update --dry-run`), asks
the registry for the name in each unit file itself, and restarts a container
only when that name has a newer image. When the registry no longer has the
name a container was made with, podman's list fails for that container alone,
and the update goes on with the name in its unit file.

### When a new image does not work

After an update, kiwi-stack checks every container that got a new image. It
waits as [verify](#how-verify-waits) does. A container without a health check
must keep running for 30 seconds without a restart (`KS_UPDATE_SETTLE` sets
another number of seconds). A container that shares the network of another
container is restarted with that one; such a restart does not count against
it.

A container that never ran on its new image goes back to the image it had,
whatever its label: its restart failed, or the runtime could not start it.
Nothing of it can have changed its data, and a machine is never left with its
VPN, its names or its proxy down on an image that does not start. The update
says `went back: kn-db 1a2b3c4d5e6f never started, 0f9e8d7c6b5a restored`. A
container that started and stopped again a moment later did run; podman
removes such a container, but that alone does not count as "never ran".

Going back changes where the image name points. When another container uses
the same image name, ran on the new image and does not have the label, the
name stays on the new image: the container that never started stays down, the
update says so and exits with 1, and `kiwi-stack status` names it first. Go
back by hand with `kiwi-stack update --go-back NAME` once you have checked the
other container.

With podman, `podman auto-update` puts the old image back itself when a
container does not start on its new image. The update says so, exits with 1,
and notes the new image as one that container went back from, so the next
update does not try it again. Another container of the same image name that
already runs the new image starts the old one at its next start; the update
says that too, and `kiwi-stack status` shows it.

What happens to a container that ran on its new image but is not well depends
on the container:

- **A container that may go back by itself.** Its module marks it with the
  label `kiwi.update.go-back=true`, as a part without data of its own can be.
  Going back changes where the image name points, so every container on the
  machine that uses the same image name, running or not, must have the label
  too. When it is unhealthy, not running or restarting on its new image, it
  goes back:
  1. The image name the stack uses (for example
     `docker.io/library/nginx:1-alpine`) points at the image the container had
     before the update again. This is a tag on the machine. A restart, a reboot
     and the next apply all start the old image, because an apply only pulls
     images that the machine does not have.
  2. The container restarts on the old image, and kiwi-stack checks that it is
     well there.
  3. The update says `went back: kn-nginx 1a2b3c4d5e6f unhealthy, 0f9e8d7c6b5a restored`
     (the container, the new image, why, the old image).
- **Every other container** stays on its new image. A part with data, such as a
  database that has already converted its data for the new version, must not
  start the old version on that data by itself. The update says
  `update: kn-db is unhealthy on its new image 1a2b3c4d5e6f; old image 0f9e8d7c6b5a kept for a manual go-back`
  and keeps the old image on the machine. When you have checked the data, run
  `kiwi-stack update --go-back kn-db` to go back, or
  `kiwi-stack update --forget kn-db` to keep the new image and let the old one
  go. The note goes by itself when the container is healthy on the new image
  later, or, without a health check, has been running for longer than 30
  seconds without a restart.

A container whose health check never said healthy in the time its check allows
does not go back by itself either, even with the label: it may still be busy,
for example converting a database. A container that was already unhealthy
before the update keeps each new image as long as it is no worse on it.

The update writes what it found to `/var/lib/kiwi-server/update-went-back`, and
`kiwi-stack status` shows it. After a container went back, the next updates
leave it on the old image as long as the registry still has the image it went
back from. Several containers that use the same image name are kept together.
When the registry has a newer image, the next update tries it and checks it in
the same way. When the registry has the old image again, the note goes.
`kiwi-stack update --forget NAME` makes the next update try the newest image
again.

`kiwi-stack update` exits with 1 when it leaves a container that is not well,
and when a new image did not start, even if the container went back. It exits
with what podman or docker returned when their part of the update failed.

Known gaps:

- An image that the stack names by its digest (`name@sha256:…`) never changes
  with an update, so it never goes back either.
- A machine that has no copy of the old image cannot go back. A master that
  runs in RAM pulls every image again at each boot and keeps no old copies.
- With podman, while a container has gone back, the update does not run
  `podman auto-update`, because that would bring the image that went back
  again. It pulls each newer image itself, compares it with the one that went
  back, and restarts only the containers that got another one.

## Old images

An image stays on the machine under every name it was pulled by. A container
whose image is named by its version leaves one image behind with each new
version. A version that was built again under the same name leaves one behind
that has no name any more. On a master that runs in RAM, the images are kept in
memory.

After an update that ended well, and at the end of an apply that ended well,
kiwi-stack removes the old images of the stack. `kiwi-stack old-images` does
the same when you run it. An image goes when all of this is true:

- Every name of the image belongs to a repository the stack uses. For an image
  without a name, every name it had counts. A
  *repository* is the image name without its tag, for example
  `docker.io/library/nginx`. The stack uses the repositories of the image names
  it has now, for its containers and for the scripts of its modules, and the
  ones it had before, as long as an image of them is still on the machine.
- No container on the machine uses the image, whether it runs or not, and
  whether it belongs to the stack or not.
- No image name of the stack points at it now.
- It is not the image that a container of the stack ran before the one it runs
  now. That image stays on the machine, in case the new one turns out wrong
  later, until the disk is 90 % full.
- No note of an update names it
  ([When a new image does not work](#when-a-new-image-does-not-work)).

Images are only removed while every container of the stack is running and
healthy. Otherwise kiwi-stack says `old images stay for now` and looks again
the next time.

When the disk under the images is nearly full, or a new image does not fit on
it, kiwi-stack removes more, and says so:

- From 75 % full on, the old images go also while a container is not running or
  not healthy.
- From 90 % full on, if every container is well and removing the old images did
  not bring the disk below that, the images that the containers ran before go
  too. The output and the machine's log then name the containers. The image that
  `kiwi-stack update --go-back` uses always stays: a note of the update names
  it.
- When the pull of a new image fails because the disk has no room, the images
  that the containers ran before go at any level, each if its own container is
  well. The old images go too. Then the pull is tried once more. What a
  container ran before a running update stays until that update has checked it.

kiwi-stack removes an image name by name, one without a name by its ID, and
never by force, so podman or docker refuses an image that something uses after
all. It never touches an image that has or had a name from another repository,
or one that was made on the machine and never had a name. An image that was
pulled by its digest goes like one that lost its name: when its repository is
the stack's and nothing uses it.

Nothing else in kiwi-stack removes images. An image of a repository the stack
does not use stays until you remove it yourself, for example with
`sudo podman image prune`.

It says what it removed, for example
`old images removed: registry.example/app 2.1.0 2.2.0`, and then
`2 old image(s) removed: 1.4 GB more room for images`.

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
