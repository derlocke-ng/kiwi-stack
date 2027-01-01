# Using kiwi-stack

Run kiwi-stack as root on the machine.

`apply`, `address`, `mounted`, `when-mounted`, `cache-near` and `cache-watch`
run before kiwi-stack reads `stack.env`. The other commands need the
stack's settings and its disk.

| Command | What it does |
|---|---|
| `kiwi-stack apply DIR` | Installs the bundle in `DIR` and starts the stack. [What apply does](apply.md) lists the steps. An unknown `KS_STACK_` setting at the start of a line stops the apply before bash runs `stack.sh`. |
| `kiwi-stack status` | Shows containers, host units, apps waiting for a backup and [update notes](#when-a-new-image-does-not-work). Runs the checks of `verify` once, without waiting. |
| `kiwi-stack verify` | Checks which containers run, then their health checks. Exits with 1 on failure. See [How verify waits](#how-verify-waits). |
| `kiwi-stack start` | At boot or on request, it retries a [pending bridge change](apply.md#the-stack-bridge). If the change fails, it tries IPv4 and keeps the change pending. It starts the host units that say `Before=kiwi-stack.service`, starts the stack, then asks systemd to restart the other host units and retry any that failed to start. A calendar timer whose time passed while stopped waits for its next time, unless it sets `Persistent=true`, as the backup does. That one runs now. |
| `kiwi-stack stop` | Stops the host units and the stack. |
| `kiwi-stack restart` | Stops and starts the stack. |
| `kiwi-stack logs [service]` | Follows the logs of one service or all of them. With docker you can name several services. |
| `kiwi-stack update` | Fetches newer images when automatic updates are on, restarts the containers that got one and checks them ([Updates](#updates)). |
| `kiwi-stack update --go-back NAME` | Puts `NAME` back on the image an update kept for it and checks it there. Check the data of all containers that share the image name first. |
| `kiwi-stack update --forget NAME` | Drops the update note for `NAME`. A later update can try that image again. |
| `kiwi-stack vpn-restart` | Restarts the VPN client and its dependents. A stopped dependent that needs permission stays stopped. A daily timer runs this when the bundle asks for it. |
| `kiwi-stack held` | Runs the restarts in `/etc/kiwi-server/restart-pending`. With podman, an app whose [backup fails](apply.md#an-app-that-waits-for-its-backup) waits, the others restart and the host units wait until all are done. With Docker, a failed backup or pending image pull holds all restarts. Compose replaces changed containers and kiwi-stack restarts those still using old files. A Docker network change or a change to IPv6 on the Podman bridge restarts `kiwi-stack.service` after the images and backups are ready. kiwi-server's agent runs this in the update window or when asked. With nothing waiting it says `nothing is held`. |
| `kiwi-stack old-images [quiet\|room]` | Removes [old images](#old-images) of the stack and reports the space freed when it can measure it. An apply and an update use `quiet` to skip the message when nothing goes. **`room` can also remove previous versions at any disk level.** |
| `kiwi-stack endpoint` | Resolves the master's name in `wg0.conf` for `wg0.resolved.conf`. A plain address replaces an existing resolved config too. If the file changes and `kiwi-stack.service` is active, it runs `vpn-restart`. For a named master, `kiwi-stack-endpoint.timer` checks every minute. |
| `kiwi-stack mesh-route` | Sets the route to the mesh through the stack's VPN server or client. Its unit calls this after each start. With a mesh subnet but no `STACK_MESH_VIA`, it removes old routes through container networks so the machine can use its own WireGuard. Without a mesh subnet it does nothing. |
| `kiwi-stack names [ZONE]` | Writes the network's names to Pi-hole's `names/zone.hosts` from the agent's zone (`/var/lib/kiwi-server/engine/names/zone.tsv`, or `ZONE`). A gateway or master answers each name at its one address. A second master also answers in its range for phones. Without `STACK_NAMES_VIEW` any old view goes. The agent runs this at every report. An apply writes the view too. |
| `kiwi-stack ready [list\|start\|stop] [CONTAINER...]` | Lists, starts or stops the containers kept ready for another machine (a standby). An apply stops any still running here. A switch starts them and tries to reload the proxy for their sites. |
| `kiwi-stack lease [list\|start\|stop] [CONTAINER...]` | Lists, starts or stops this machine's containers that have a standby. `kiwi-lease` decides when they may run and calls this command. |
| `kiwi-stack wg-key make` | Makes a [WireGuard key on this machine](#wireguard-keys-made-on-the-machine) and prints its public half. |
| `kiwi-stack wg-key has PUBLIC` | Succeeds if the machine holds the matching private key. |
| `kiwi-stack wg-key state` | Lists each tunnel, its public key and its state (`works`, `trial` or `back`). |
| `kiwi-stack wg-key tidy [PUBLIC...]` | Removes unused keys. Keeps keys named here or in a current or trial config. |
| `kiwi-stack backup [APP...]` | Saves the machine's data or the named apps. |
| `kiwi-stack snapshots` | Lists the saved states. |
| `kiwi-stack restore [ARGS...]` | Passes the restore request to the [backup module](#backups), for example `kiwi-stack restore photos` for an app called `photos`. |
| `kiwi-stack mounted [--above] FOLDER...` | Names the first missing disk in `/etc/fstab` and exits with 1. Checks disks above and below each folder, or only the ones it lies on with `--above`. [Containers ask this](reference.md#a-container-with-a-condition) before they start. |
| `kiwi-stack address` | Shows the card with the default IPv4 route and its addresses. A phone on a USB cable does not count. A card with the driver `cdc_ether` or `cdc_ncm` can be a phone or a network adapter: it counts only when no other card has a default route. `fixed` means the kiwi network file is there or the active NetworkManager profile is `kiwi-static`. Otherwise it says `dhcp`. |
| `kiwi-stack address ADDRESS/PREFIX GATEWAY [DNS...]` | Sets a fixed IPv4 address on that card with systemd-networkd (Armbian) or NetworkManager (Fedora CoreOS, uCore). If another device answers at that address, nothing changes. With NetworkManager 1.26 or later a phone on a USB cable (drivers `rndis_host`, `ipheth`, `cdc_ether`, `cdc_ncm`) never gets this address. If the card itself uses `cdc_ether` or `cdc_ncm`, that driver is not left out. If the card fails to get the address or see the router in 20 tries, it tries to restore the previous settings. |

A *host unit* is a systemd unit that a module needs on the host itself and
not in a container, for example the routing of a gateway.

`ready` and `lease` list by default. Each takes all its containers unless
you name some. The list has the state of each, with podman its unit's and
with docker its container's.

## Commands the software runs

| Command | What it does |
|---|---|
| `kiwi-stack up` | Starts the units that come before the stack and brings up the containers. An apply uses this to leave the other host units for later. |
| `kiwi-stack when-mounted MOUNT...` | The unit `kiwi-stack-disks.service` waits for these mount points. As disks come back it runs `up` or starts the stack service. |
| `kiwi-stack wg-key fill FILE` | Fills in the private key in a tunnel config. |
| `kiwi-stack wg-key trial DEST NEW` | Keeps both configs for a change of key. |
| `kiwi-stack wg-key watch` | Checks whether a tunnel's master answers with the key in use. |
| `kiwi-stack leave` | Before a master stops, if another master is in use and a VPN peer was heard in the last three minutes, points names at the other master, stops answering VPN pings and waits 35 seconds. |
| `kiwi-stack stay` | Restores the master's usual names and answers to pings. `kiwi-leave.service` calls `stay` at start and `leave` at stop. |
| `kiwi-stack cache-near` | Checks which caches answer on this LAN. Updates `/etc/hosts`, the image mirrors and the list apt uses. An absent cache drops out. |
| `kiwi-stack cache-watch PID` | While process `PID` runs, checks the cache mirrors every ten seconds. After three misses it asks `ss` to close **all established connections to that address on port 443** so pulls can continue elsewhere. |

## WireGuard keys made on the machine

`kiwi-server rotate NETWORK machine-key NAME` asks for `kiwi-stack wg-key make`.
It prints the public key. The private key stays in `/etc/kiwi-server/wireguard/`.

A VPN config whose private key was made on this machine comes without it: its
`PrivateKey` line is empty and `# PublicKey = …` names the key. An apply uses
`fill FILE` to fill in that line. A missing key stops the apply before it
copies the stack's files.

When a tunnel keeps its address but changes its private key and either config
names a key made here, `trial DEST NEW` keeps both configs in
`/etc/kiwi-server/wireguard/trial/` until the master answers a ping through the
tunnel. `kiwi-wg-key.timer` runs `watch` every minute. After at least 150
seconds of silence the tunnel takes the other config and starts again, and so
on, waiting twice as long each time (at most an hour). A restart that waits for
the update window is not a silence: the tunnel still runs with the key it had.

## How verify waits

A *health check* is a command that a container runs every few seconds to say
whether it works. Its state is `starting` until the check passes for the first
time, then `healthy`, or `unhealthy` once it has failed too often.

`verify` and `status` skip sleeping containers, parts run by permission and
Tang servers switched off on purpose. If a restore is running, `verify`
waits up to 15 minutes (`KS_RESTORE_WAIT` in seconds). If the restore still
runs, it says to check later and exits with 0. A failed check that overlapped
a restore is tried again once the restore ends.

`verify` gives containers about a minute to start. If any still count as
down, it names them and exits before checking health. Otherwise it checks
the running containers. `status` takes one look at each step.

Both commands warn when this machine routes a container’s address outside
the stack network. Check the routes supplied by DHCP.
A route warning does not fail the check.

- `healthy` is fine.
- `unhealthy` fails at once. verify names the container and shows up to 100
  characters of the last nonempty answer.
- `starting` is waited for. A container gets as long as its own check may take
  to decide: its start period, plus its interval times its retries, plus
  10 seconds. The health checks share a limit of 300 seconds. Set
  `KS_HEALTH_WAIT` to another number of seconds to change that. A container
  that is still starting when its own time is over fails. One whose own time is
  longer than that limit is named as still starting, and that is not a failure.

When Tang is still starting and its check runs less often than once a minute,
Docker runs Tang’s health check once inside the container for `verify`.
If it passes, `verify` can finish before the next scheduled check. Otherwise
it keeps waiting as usual. This does not change the health that `status` reports.

A container without a health check only has to run, as before. A container
that `kiwi-stack verify` cannot find at all counts as not running once its
time is over.

An apply runs `kiwi-stack verify` after it has started the stack. There, verify
judges what this apply did. When the whole stack starts anew, every checked
container counts. Otherwise the apply notes each container at its start, and
verify fails only for a container that the apply made, started or restarted,
or that was restarted with one of those. A container the apply did not touch,
and one that was not well already when the apply began (for example one that
restarts itself every few minutes), is named, but the apply does not fail for
it. A missing data disk is [reported separately](reference.md#a-container-with-a-condition).
So a part that has been failing since yesterday does not stop every apply
of the machine. When verify fails, the apply still runs its remaining steps
and fails at its end.

## Updates

`kiwi-stack update` asks the registry for newer images when the bundle allows
automatic updates (`STACK_AUTO_UPDATE` is `registry`, the default). Otherwise images
change with an apply: it asks the registry for every image and restarts the
containers that run an earlier one. On both runtimes these restarts can
[wait for the update window](apply.md#restarts-that-wait). With automatic
updates off, `update` skips the pull, backup and restarts on both runtimes. On Docker it says
“Automatic updates are off. Docker skips the pull, backup and restarts.”
The weekly timer, when set, adds a fixed delay of up to two hours per machine.

After an update that restarted a container of the stack, kiwi-stack starts the
host units again: a host unit can work inside a container, and that container
is another one now. A new or missing container counts as a change too. With
no change, the host units and timers keep running as they were.

With the `backup` module, kiwi-stack backs up the apps before starting a new image.
A failed backup stops the update. Set `KIWI_UPDATE_NO_BACKUP=1` to skip this backup.
The two manual options below also skip it.

An update shares the lock `/run/kiwi-apply.lock` with every apply.
Docker takes the lock and pulls the images once. It compares each image ID
with the one its running container uses. If they all match, it skips the backup
and leaves the containers alone.

When the image disk is at least 75 % full, Docker updates one image at a time
if it can match each image to a service. It makes one backup before the first
change. It checks the containers that changed and removes unused images before
the next pull. It can pull an image for a sleeping app without waking it.
If it cannot match the images, Compose pulls them in sequence
and starts the changed containers after all the pulls succeed.

Podman asks the registry with `podman auto-update --dry-run` without pulling.
It skips the backup when nothing is newer and no notes or changed names need checking.
If the answer is unclear, it makes the backup. Podman backs up before waiting
for the lock and repeats the backup if an apply ran meanwhile.

After 15 minutes waiting for the lock
it exits with 75 and asks systemd for another try six hours later. The update
timer counts that exit as a success. `--go-back` and `--forget` wait the same way,
but nothing is tried again for them.

`kiwi-stack apply DIR` says when it has to wait for an update or another apply.
It waits up to 15 minutes and exits with 75 if the lock is still taken.

If a registry does not answer during a pull with docker or an automatic
update with podman, kiwi-stack tries again after 60 and then 180 seconds.
After three misses it postpones the update. A postponed update or a failed
pull during a one-at-a-time update gets another try in six hours
when `systemd-run` is available.

When a pull has to wait, the update says `not updated yet: IMAGE` for each
image that waits. It exits with 75 and tries again in six hours. A failure
of podman, docker or a container keeps its own exit code. The running app
keeps its image. During a one-at-a-time update, services already updated
keep their new images. Otherwise Docker waits for the whole pull to succeed
before starting any new image.

The last line lists the images the update checked, in order by name.
Each word after `images:` is an image name, an equals sign and its result.

```
images: db:1=current dns:2=network web:1=new
```

`new` means a new image came, `current` that the image was up to date,
`back` that a container went back and `held` that it stayed on the earlier
image. An image that waits says why with `network`, `rate-limit`, `no-space`,
`unavailable` (the earlier image could not be put back) or `failed` (see
the error above). With docker, `fetched-` before the reason means the new
image is here but has to wait for the rest.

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

After an update, kiwi-stack checks containers it saw move to a new image. It
waits as [verify](#how-verify-waits) does. A container without a health check
must keep running for 30 seconds without a restart (`KS_UPDATE_SETTLE` sets
another number of seconds). A container that shares the network of another
container is restarted with that one; such a restart does not count against
it.

If a container never ran on its new image, kiwi-stack tries to put the old
one back whatever its label. The new one cannot have changed its data.
On success the update says `went back: kn-db 1a2b3c4d5e6f never started, 0f9e8d7c6b5a restored`. A
container that started and stopped again a moment later did run; podman
removes such a container, but that alone does not count as "never ran".

Going back changes where the image name points. When another container uses
the same image name, lacks the label and might have run on the new image, the
name stays on the new image: the container that never started stays down, the
update says so and exits with 1, and `kiwi-stack status` names it first. Go
back by hand with `kiwi-stack update --go-back NAME` once you have checked the
other container.

When `podman auto-update` puts the old image back itself, kiwi-stack
reports failure. If it can identify the rejected image, it writes a
note so the next update skips it. Another container of the same image name that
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
     and an apply use that image while the name points at it. If an apply
     pulls the rejected image again, it tries to put the old tag back.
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
After `kiwi-stack update --forget NAME`, a later update can try that image
again unless another note holds the same image name back.

`kiwi-stack update --go-back NAME` checks the image the container runs.
If it runs the earlier image already, the command says so and leaves it
running. If that image is gone or is itself the one that failed, the
command exits with 1 and leaves the note in place.

An update reports failure if it leaves a newly failing container on its new
image, cannot put the old image back or finds it fails there too. A failed
restart or a rollback reported by podman can still mean failure after
the container goes back. A postponed update exits with 75.

Known gaps:

- An image that the stack names by its digest (`name@sha256:…`) never changes
  with an update, so it never goes back either.
- A machine that has no copy of the old image cannot go back. A master that
  runs in RAM pulls every image again at each boot and keeps no old copies.
- With podman, while a container has gone back, the update does not run
  `podman auto-update`, because that would bring the image that went back
  again. It pulls each newer image itself, compares it with the one that went
  back, and restarts only the containers that got another one.

## A power cut during a pull

Podman and Docker list a new image as present before its files are on the
disk. If the power goes within about half a minute, the image can be there by
its name with empty files. Its container then fails at every start.

An apply and `kiwi-stack update` therefore write a line to
`/var/lib/kiwi-server/image-pulls` before each pull. After the pull they write
the images to the disk, remove the line, and only then start a container on the
new image. A pull that brought nothing new is not written.

If the power goes in between, the next start of the stack finds the line before
it starts the first container:

- It removes the image that came and gives the name back to the image from
  before. This needs no Internet. The next update brings the new image.
- Without an image from before, it removes the image, and the start pulls it
  again.
- With Docker's containerd store, it also ends the lease that the pull left
  behind. Otherwise Docker would use the unfinished layers again for up to
  8 hours. A lease stays if the clock was set since the start of the machine and
  its age is not certain.
- If the image had not come yet, Podman, and Docker without the containerd
  store, may have kept unfinished layers of it.
  The line then stays, marked `again`, and the next pull is done twice: what
  comes first is removed and pulled once more. The name leads to the image from
  before all the while. If that fails, the app keeps its image, as after any
  failed pull. Images share layers, so other images are pulled twice as well,
  until this one has come.

Nothing is removed by force. An image that a container uses stays. One case
stays open with Docker: if there was no image from before, and someone already
runs a container on the new one by hand, the name stays on the new one.
`kiwi-stack status` and the machine's log say what was done.

An image that Podman or Docker pulls by itself, because it is missing when a
container starts, has no such line.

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

Normally the quick check used by `status` must pass with no container still
starting. Otherwise kiwi-stack says `old images stay for now` and looks again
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
  that the containers ran before can go at any level (`old-images room`).
  If the stack is unwell, each goes only if its own containers are well.
  The old images go too. If any went, the pull gets another try. What a
  container ran before a running update stays until that update has checked it.

kiwi-stack removes an image name by name, one without a name by its ID, and
never by force, so podman or docker refuses an image that something uses after
all. For an image without a tag, podman supplies its old names and docker
its digests. If the runtime knows no names for it, the image stays.

An apply can also make room **before** a pull. From 85 % full,
if both versions may not fit and the registry has the new image, it first
tries `old-images room`. The VPN, name services, control page and the
stack's reverse proxy keep running. An app whose restart waits for the
update window keeps running too. Docker leaves every running container
and its image in place while making room. If Docker cannot measure the
available space or the image size, it waits for a pull to report a full
disk before removing previous versions.

On Podman an ordinary app can stop briefly if another name the stack needs keeps
its image here. To remove the only copy, the sizes from the registry must
show that the new image fits once the old one goes. Without those sizes or
Python 3 to read them, the only copy stays. Before it goes, the apply writes
a packed copy of it to `/var/lib/kiwi-server/image-copy`, if at least 200 MB
stay free and the new image still fits. Without room for that copy, the old
image goes only if a registry has it, by its digest. If the pull fails, the
apply puts the old image back, from the registry or from the copy, and the
next apply asks for the new one again. The copy is removed afterwards.

`old-images` says what it removed, for example
`old images removed: registry.example/app 2.1.0 2.2.0`, and then
`2 old image(s) removed: 1.4 GB more room for images`.

## Backups

`backup`, `snapshots` and `restore` pass all arguments to the stack's
`kiwi/backup.sh`. Without that script they say the backup module is missing
and stop. If a restore breaks off, the affected containers stay down to
protect their data. `verify` names the app to restore again. kiwi-server's page
[Backups](https://kiwi-network.eu/docs/server/operations/#backing-up-the-machines-data) describes
how backups are set up and restored.

## A first run by hand

```bash
sudo kiwi-stack apply /tmp/sh3.bundle
sudo kiwi-stack status
```

The bundle `/tmp/sh3.bundle` was rendered with kiwi-modules on another
computer and copied to the machine.
