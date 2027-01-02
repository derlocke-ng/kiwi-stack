# What apply does

`kiwi-stack apply DIR` installs a bundle on the machine and starts its stack.
It runs as root. It reads the file `DIR/stack.sh`, which lists everything in
the bundle, and then works through the steps below.

After reading the bundle it logs to `/var/log/kiwi-server-role.log`.

## The steps

1. **The seed.** The *seed* is the secret from which the generated passwords
   of the stack and the keys of the data disks are derived. The bundle
   carries a short name of its seed. When the machine already runs a stack
   from another known seed, the apply stops before it changes the stack. The
   databases know the old passwords, and the disks the old keys. The one
   exception is a bundle that names the running seed as one that it replaced.
   kiwi-server makes such bundles when it replaces a fleet's seed.

   When the network's `secrets/seed` was lost, restore that file from the
   network backup. When the whole network was restored from an older backup,
   it may not know the running seed: rotating its service secrets
   (`kiwi-server rotate NETWORK seed`) brings every machine onto one set
   again.
2. **The network's CA.** When the bundle carries the certificate of the
   network's own certificate authority (`kiwi/ca/kiwiCA.crt`), the machine
   adds it to the system trust store where it can.
3. **The base.** It creates the service user, installs or enables podman or
   docker, loads the kernel modules and applies the kernel settings the
   bundle names. It sets up names and the local cache. With
   `KS_STACK_NO_RESOLVED_STUB=1` it turns off systemd-resolved's local
   listener. The machine uses its own Pi-hole while the stack runs.
4. **A backup before a new version.** When the bundle brings another image
   for an app whose data the backup app keeps, that app is backed up first. A
   new version may change the data at its first start, and an older version
   cannot open it afterwards. If the backup fails, the app waits, as the
   section [An app that waits for its backup](#an-app-that-waits-for-its-backup)
   describes. A machine without the backup app, or whose first backup has not
   worked yet, goes on without one. Containers that keep no data (label
   `kiwi.update.go-back=true`) do not count. Neither does another name for the
   image a container runs already.
5. **The files.** When the container runtime or the stack's directory
   changed, it stops the old stack first. After a change of the runtime the
   [named volumes](#a-change-of-the-container-runtime) are copied to the new one. Then it copies the bundle
   into the stack's directory. New data directories belong to the service user.
   Existing directories named by an absolute path keep their owner. Rendered
   files belong to root and get the modes in the bundle. It installs the
   host units and the unit files of the containers, and removes old units
   and rendered files the bundle no longer has in this stack folder.
6. **Itself.** It writes `/etc/kiwi-server/stack.env`, which the command
   reads later, then installs `kiwi-stack` and its library.
7. **The network and clock.** It closes [the stack's network](#the-stacks-network)
   to the machine's LAN. It sets up LAN rules, router advertisement
   rules, VLANs and time servers as requested.
8. **The start.** A host unit that says `Before=kiwi-stack.service` starts
   first when due. With `KS_STACK_AUTO_UPDATE=registry` (the default), the
   apply fetches missing images. With `KS_STACK_AUTO_UPDATE=off` it asks for
   every image. If it gets an image an update [went back](usage.md#when-a-new-image-does-not-work)
   from, it tries to put the old tag back. If a pull fails after retries,
   the apply uses a local copy where it can. Both runtimes can use an
   earlier image from the same repository. Docker gives it the requested
   tag only if all services that need it already use the same image.
   The services using that earlier image wait for a successful pull.
   After checking the images, the apply opens the stack's ports in
   firewalld or [ufw](#ufw) if active.
   On a first apply it starts the stack. On a machine whose stack already runs under podman,
   it starts what is new and restarts only the containers whose files changed,
   and with automatic updates off also those that run an earlier image than
   their image name stands for now.
   With docker it does the same: `docker compose up` replaces the containers
   whose settings or image changed, and a container that mounts a changed file
   restarts. The reverse proxy reloads for a new configuration or certificate.
   Unless [restarts are held](#restarts-that-wait), the whole stack stops
   and starts when one of its networks changed or when `docker compose up`
   fails without a missing image. The bundle
   can ask for timers for a daily restart of the VPN client
   and a weekly update.
   A host unit with `Needed=yes` in an `[X-Kiwi]` section (systemd passes over it) has to start: when it did not, the
   apply does the rest and ends with an error and the exit code 76. While restarts are held for the update window, this
   counts only for the units that start before the containers: the others wait for the window too.
   Commands in that section, `Gone=…`, run when the unit leaves the machine for good, with its app: what stays at
   every stop goes then.
9. **The check.** It runs [`kiwi-stack verify`](usage.md#how-verify-waits).
   Even if that fails, it restores the master's usual names, prepares parts
   kept ready for another machine, asks for permissions when due and runs
   the host units that are due. It reports failure at the end.
10. **The old images.** When the checks passed, it removes the images of the
   stack's own repositories that nothing needs any more, as
   [Using kiwi-stack](usage.md#old-images) describes.

## The stack bridge

Keep the previous bundle and an admin connection that does not use the
stack VPN. When the bridge gains or loses IPv6, the stack stops while its
runtime replaces the bridge and starts the containers again. An apply
checks the live bridge too when the files request IPv6. Podman can keep
an old IPv4 bridge with `network create --ignore`, and Compose can leave
it in place even after the files changed.

When the kernel lacks IPv6 support, the stack uses IPv4 only. The apply
says so once and leaves the IPv6 pool, fixed IPv6 addresses and container
IPv6 settings out of the installed files. The bundle stays intact.
Applying it again with IPv6 available restores those settings.

A held change waits for the update window while the machine runs.
At boot or on `kiwi-stack start`, the stack retries a pending bridge
change. If it fails, the stack tries IPv4 and keeps the change pending.
If containers outside the stack use the bridge, kiwi-stack names them
and leaves them alone. Move them off the bridge and apply again.
During the wait the bridge keeps its firewall rules. On replacement,
kiwi-stack uses the new Podman bridge to set the ufw rules.
Check `journalctl -u kiwi-stack.service` if the change is still pending. To return to the previous network, apply its bundle again.
Do not downgrade an app whose new version has already migrated its data.

### The host's IPv6 route

[Docker's bridge driver](https://github.com/moby/moby/blob/master/daemon/libnetwork/drivers/bridge/setup_ip_forwarding.go)
can set both `net.ipv6.conf.default.forwarding` and
`net.ipv6.conf.all.forwarding` to 1.
[Podman's Netavark](https://github.com/containers/netavark/blob/main/src/network/bridge.rs)
can set `all.forwarding` to 1 and turn off router advertisements on the
bridge itself. Linux can then discard a host interface's advertised
default route or let it expire.

Before writing the incoming stack files that request IPv6, kiwi-stack checks
`/proc/net/ipv6_route` for routes the kernel learned from advertisements.
On each such interface with `accept_ra=1`, it sets `accept_ra=2` so
the kernel keeps learning routes and addresses while forwarding.
For example, on `eth0` it writes `/proc/sys/net/ipv6/conf/eth0/accept_ra`
and saves the setting in `/etc/sysctl.d/60-kiwi-stack-ra-eth0.conf`
for future boots. The runtime can leave forwarding on after the bridge
goes away, so the setting stays in place. kiwi-stack leaves forwarding
to the runtime and preserves interfaces with advertisements disabled.
The existing `KS_STACK_RA` firewall rules still decide which routers
the host trusts.

### The stack's network

A container is reached from outside the machine at the ports the stack
publishes, over IPv4 and IPv6, and nowhere else. An apply loads the nftables
table `kiwi_inner` for that before the stack starts, and `kiwi-inner.service`
loads it at boot before the network is up, and again whenever
`nftables.service` restarts or reloads. The table drops what comes in from
outside with a container's address as its source, too, and what comes in for
127.0.0.1: a port published only there is open to the machine itself.

The machine's other container networks on Podman still reach the stack's
containers. A network whose bridge has a name of its own, and one of a Docker
beside Podman, counts from the next apply on. A virtual machine on the machine
counts as outside, and so does a WireGuard tunnel or another VPN of your own
on it: use the published ports from there. The table looks at the stack's own
subnets only, so a network of your own, virtual machines and what a gateway
passes on stay as they are. It does not depend on ufw, firewalld or the LAN
groups.

A machine whose own LAN has the subnet of a stack network stays reachable from
that LAN while the network does not run.

The table follows the subnets of the stack at each apply. While a change of the
network waits for the update window, it has the old subnets and the new ones.
If it cannot be loaded or the machine has no `nft`, the apply warns, the stack
starts, and the next apply tries again. The table, its file and its unit go with
an apply that finds no network of the stack any more.

## ufw

kiwi-stack leaves ufw off if you have it off. It leaves your defaults and
your rules alone. Each rule it adds carries a `kiwi-stack` comment with
this machine's mark. New comments also identify the contents of the rule.
If you edit the rule, it becomes yours even if you keep the comment.

ufw keeps the rules across reloads and reboots. An apply removes rules
the stack no longer needs, including Podman's network rules when you
switch to Docker. When kiwi-stack turns off an unused Docker service,
it reloads ufw if active to restore your forwarding policy.
A stop is temporary. If an apply cannot read a network, a container
or a rule, it warns and leaves the old rules in place.
An unchanged apply writes nothing to ufw.

If you allow a port only from one address or in one address family,
kiwi-stack leaves that port to you in both families. It keeps existing
allows unless you deny or reject the exact port from anywhere. A deny on
one interface, for one address or for all ports leaves those allows in
place. A ban on one address does not stop kiwi-stack from opening a new
port for everyone else in either address family. Put a ban before the
allow it should override. If you add a ban after an existing host allow,
the apply warns and leaves the order alone.

On Podman, containers on each stack network can ask their gateway for
DNS and make connections out. The DNS rules use TCP and UDP port 53,
or 5533 when kiwi-stack moves Podman's resolver to make room for Pi-hole.
After you remove Pi-hole, the running resolver may still use 5533.
An apply keeps that port open until it sees the resolver on port 53
at that gateway.

For a port in `KS_STACK_PORTS` that a container publishes, ufw sees the
port **inside** the container. For example, with `8443:443/tcp` the
route rule allows TCP port 443 on that subnet. It covers that port on
the whole subnet, including direct routes to other containers there.
There are IPv6 rules only when ufw uses IPv6.

If a container keeps running on its old port while it waits for an image
or a restart, the route to that port stays open. An apply removes the old
route once no running container in the stack publishes that port on that
network and the quadlets no longer need it.

Run apply again after adding or lifting a ban. When the same ban can
apply to the forwarded port, kiwi-stack copies a deny or reject from
an address or subnet and removes the copy when the ban goes. It does
not copy rate limits. ufw cannot match the original host address after
forwarding or tell two host ports apart when they lead to the same port
on the same subnet.

If kiwi-stack cannot carry your restriction over exactly, it warns
and adds no new allow for that forwarded port in that address family.
Check existing rules with `sudo ufw show added`. Set any limits and
allow only the traffic you want by hand. If you bind a port to localhost
or a VPN address, kiwi-stack leaves it private even when it cannot find
a matching stack network.
If it cannot read a container file or understand a port mapping, it warns
and opens only host ports it can confirm are public.

Docker sets its own forwarding rules. A ufw rule for incoming traffic on
the host may leave a published Docker port reachable. Use Docker's
forwarding controls for those bans.

## Applying again

When an image could not be pulled, the apply says `not updated yet: IMAGE`
and ends with 76, even when the machine has a copy. The next apply asks
for it again. The names wait in `/etc/kiwi-server/pull-pending`, one per
line. This also covers a new name given to an earlier image to keep an
app running. With podman the apply names each service that waits and
keeps its restart due. If the new image name cannot be used here, the
old unit file goes back in place. `kiwi-stack held` also leaves a service
running while its image is missing or its pull still waits.
The last line lists the [image results](usage.md#updates).
An apply also uses `here` for a local copy it did not ask the registry
about and `backup` when the app kept its version for lack of a backup.

An apply can be repeated. It leaves unchanged files in place and picks up
work an earlier apply left unfinished. The same bundle can still bring
new images with automatic updates off. A change to a file listed in
`KS_STACK_LIVE` alone needs no restart.

The apply restarts systemd-resolved only for a setting it has not
read yet. It writes the files with the kernel settings and kernel modules only
when they differ. It loads the rules for the groups of the home network only
when they differ or are not loaded. It adds the network's CA to the system's
trust store once for each certificate. It writes the files of the tagged
interfaces (VLANs) and sets the interfaces up only when a file differs or an
interface is not as the bundle says. It asks again which of the parts that run
by a permission may run when their list changes, one was restarted or the
whole stack started anew.

## Restarts that wait

With `KS_HOLD_RESTARTS=1`, an apply writes the files and lists the services
that need a restart in `/etc/kiwi-server/restart-pending`. On a running
stack these services keep running as they were. Their host units wait too,
except those that start before the stack (`Before=kiwi-stack.service`).
Those start at once when they change.

Podman starts what is new. Docker starts new services without replacing
running containers. If a Docker network changes or the Podman bridge gains
or loses IPv6, new services also wait until `kiwi-stack held` restarts
the stack to create the network. A proxy can still reload its configuration
and certificates while restarts wait.

The kiwi-server agent runs `kiwi-stack held` in the machine's update window.
Run it yourself to apply the changes now. A failed backup or a pending
image pull keeps all restarts waiting on Docker. The same applies on
Podman when the bridge needs to gain or lose IPv6. Apply again to fetch
missing images. A first start, a stopped stack and an apply without the
variable do the work at once.

## An app that waits for its backup

When the backup before a new version of an app fails, the app stays on the version it runs, with
its containers, files, host units and lines in the backup script as they are on the machine. The
rest of the bundle is applied. At its end the apply names the app and the reason, and returns the
exit code 76. If the backup failed because the app's data disk is missing, the app still
waits but the apply returns exit code 0 if all else went well. A failed backup never counts
as a backup, however recent the last good one is.
`/etc/kiwi-server/backup-waits` lists the apps that wait, and `kiwi-stack status` shows them. The
next apply tries the backup again.

`KIWI_NO_BACKUP_FOR=APP` in the environment of an apply gives that app its new version without a
backup, this once. Several names are separated by spaces. `KIWI_UPDATE_NO_BACKUP=1` leaves the
backup out for every app. `kiwi-stack held` makes a new backup right before it restarts such an
app, and takes both variables too.

An app cannot stay as it is when the container runtime, the stack's directory or its network
changes in the same apply. On docker the same holds when an earlier apply broke off and left files
that name the new image. Then the apply stops before it changes the stack.

With `auto_update` off, an apply also fetches newer images under the same names. It asks for those
of the apps with a backup first, so a newer one counts as a new version here.

## A change of the container runtime

Docker and Podman each keep named volumes in a folder of their own, `/var/lib/docker/volumes` and
`/var/lib/containers/storage/volumes` by default. When a bundle changes the runtime, the apply copies
the stack's named volumes to the new one, in either direction:

1. It checks the new settings, which volumes the stack has, who else uses them, and the free room:
   the size of the data and 10 % more. It fetches the images that the new runtime does not have. What
   does not fit ends the apply here, and the stack runs on.
2. It makes the backups that are due before a new version, then stops the stack.
3. It copies each volume into one of its own, `kiwi-copy.NAME`, and compares every file's content,
   owner, mode and time with the original.
4. It writes the new stack's files. Then the copies take their places, and the stack starts on the new
   runtime.

The old runtime's volumes are only read. If a step fails before the copies take their places, the old
stack starts again with its data and its files. After a power cut the machine starts the old stack
with its data, or the new one once the copies are in their places. Apply again to finish the change.
It removes what is left of unfinished copies and makes them anew.

The old copy stays where it is, and the apply says once where that is and how large. No app uses it.
When the runtime changes back, the apply copies the newer data over again. It keeps what the volume
had before as `NAME.left-TIME` beside it, and says so.

The apply ends before it stops anything, and names the volume, when

- a volume has a driver or options of its own, such as an NFS folder,
- a container that is not the stack's uses it,
- the new stack has no volume for the data of an app that stays. Apply such a change on its own first,
- the new runtime has other data in a volume of that name. This is so on a machine whose runtime was
  changed with kiwi-stack before 0.12.0, which left the volumes behind. The apply shows both folders,
  their sizes and when they were last written. Say which data the app goes on with in the environment
  of the apply: `KIWI_DATA_FROM="paste:docker"`, or `paste:podman`. Several are separated by spaces.
  The other data is kept.

Volumes of an app that left the stack are not copied. They stay with the runtime the app had.

## A new configuration or certificate of the reverse proxy

A change to the reverse proxy's existing `nginx.conf` or `.pem` files in its `PREFIX-nginx` folder
normally needs only a reload. The apply writes the file in place so the running container sees it.
When nginx reloads, it checks its configuration with the new files and
its workers finish their connections. The apply waits until the new workers run. This happens at once, also while other restarts wait. An apply
that ends before the reload does it at the next run. Another container that mounts the proxy's
certificate, such as Kanidm's, restarts for it as before. A new image, unit file or mounted file of
the proxy still restarts it.

If nginx refuses a new configuration or another program holds a new port it needs,
the apply puts `nginx.conf-before` back in place, prints the reason and finishes with
exit code 76. If a restart of the proxy was already due, a refused configuration
waits with it. If nginx refuses a new certificate or otherwise fails to take the
files after its check passed, the proxy restarts or waits with the held restarts.

A power cut during the write leaves the complete file next to the cut-off one, as `FILE.whole`.
`kiwi-stack start`, which every boot runs, puts it in place before the proxy starts.

## Another name for the same image

An image can have several names: a tag for a major version, a tag for each
release, a digest. With podman, when the unit file of a container changes in
nothing but the name of its image, the apply fetches the images first and then
looks at the image that the new name points at on the machine. When it is the
image the running container was made from, the container is not restarted. The
apply says `left as they run, their image has another name and is the same`
and names the containers. The unit file is written, so the next start of the
container and the next [update](usage.md#updates) use the new name.

The container restarts as for any other change when the new name points at
another image, when that image is not on the machine, or when the container
does not run. An apply that ends before it has looked notes the containers in
`/etc/kiwi-server/images-pending`, and the next apply looks.

## Known noise in the log

An apply checks two sources of repeated messages in the machine's log.

- **systemd-ssh-generator** (systemd 257, as on Debian 13). In a virtual
  machine without AF_VSOCK, a socket type for talks between a virtual machine
  and its host, it logs `Failed to query local AF_VSOCK CID: Cannot assign
  requested address` at every reload of systemd. The apply runs the generator
  into three empty folders and reads what it says. While it says that, a link
  `/etc/systemd/system-generators/systemd-ssh-generator` to `/dev/null` masks
  it. The mask goes when the message stops. The network does not use SSH over AF_VSOCK.
- **setroubleshoot** (uCore). Its audit plugin `sedispatch` hands every SELinux
  denial to `setroubleshootd`, which writes an analysis of it into the log.
  While the plugin is installed and executable, the apply sets `active = no` in
  `/etc/audit/plugins.d/sedispatch.conf` and tells auditd to read its plugins
  again. The denials themselves stay in the audit log. When setroubleshoot is
  removed, the apply deletes the file it changed.

What is silenced is listed in `/etc/kiwi-server/silenced`, one line for each:
the name, the date since when, and the message. kiwi-server shows the list in
a machine's details. Anything someone else silenced the same way is left as it
is and is not listed.

## When a step fails

An unexpected command failure during the stack steps stops the apply and
writes `/var/lib/kiwi-server/role.failed` with the step, command and last
lines of the log. An explicit refusal can stop the apply without that file.

If an image is still missing, the apply tries to start the rest and exits
with 76. A failed check, a missing required unit or a refused proxy
configuration can also give 76. Read the message, fix the cause and apply again.
