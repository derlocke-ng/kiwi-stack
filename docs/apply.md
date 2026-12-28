# What apply does

`kiwi-stack apply DIR` installs a bundle on the machine and starts its stack.
It runs as root. It reads the file `DIR/stack.sh`, which lists everything in
the bundle, and then works through the steps below.

Everything it does is written to `/var/log/kiwi-server-role.log`.

## The steps

1. **The seed.** The *seed* is the secret from which the generated passwords
   of the stack and the keys of the data disks are derived. The bundle
   carries a short name of its seed. When the machine already runs a stack
   from another seed, the apply stops before it changes anything: the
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
   trusts it from now on.
3. **The base.** It creates the service user, installs or enables podman or
   docker, loads the kernel modules and applies the kernel settings the
   bundle names. When the stack runs its own DNS resolver, it turns off the
   local listener of systemd-resolved and points resolved at that resolver.
4. **A backup before a new version.** When the bundle brings another image
   for an app whose data the backup app keeps, that app is backed up first. A
   new version may change the data at its first start, and an older version
   cannot open it afterwards. If the backup fails, the app waits, as the
   section [An app that waits for its backup](#an-app-that-waits-for-its-backup)
   describes. A machine without the backup app, or whose first backup has not
   worked yet, goes on without one. Containers that keep no data (label
   `kiwi.update.go-back`) do not count. Neither does another name for the
   image a container runs already.
5. **The files.** When the container runtime or the stack's directory
   changed, it stops the old stack first. Then it copies the bundle into the
   stack's directory. Data directories belong to the service user, rendered
   files to root, and files with secrets get the mode `0600`. It installs the
   host units and the unit files of the containers, and removes units that an
   earlier apply installed and this bundle no longer has.
6. **Itself.** It installs the `kiwi-stack` command and its library, and
   writes `/etc/kiwi-server/stack.env`, which the command reads later.
7. **The firewall.** It opens the stack's ports in firewalld or ufw.
   In ufw, kiwi-stack marks each rule it adds with a comment. When the last
   app using a port goes, the next apply removes that rule. Rules you added
   yourself stay, even on the same port.
8. **The start.** A host unit that says `Before=kiwi-stack.service` starts
   first when it changed, before any container is started or made anew. Then the
   apply fetches every image, with retries. An image that an
   update [went back](usage.md#when-a-new-image-does-not-work) from is not
   taken: the image name points at the old image again. On a first apply it
   starts the whole stack. On a machine whose stack already runs under podman,
   it starts what is new and restarts only the containers whose files changed,
   and with automatic updates off also those that run an earlier image than
   their image name stands for now.
   With docker it does the same: `docker compose up` replaces the containers
   whose settings or image changed, and a container that mounts a changed file
   restarts. The reverse proxy reloads for a new configuration or certificate.
   The whole stack stops and starts when one of its networks changed,
   and when `docker compose up` fails. Then it starts the other
   host units and the timers the bundle asks for: a daily restart of the VPN client
   and a weekly update.
   A host unit with `Needed=yes` in an `[X-Kiwi]` section (systemd passes over it) has to start: when it did not, the
   apply does the rest and ends with an error and the exit code 76. While restarts are held for the update window, this
   counts only for the units that start before the containers: the others wait for the window too.
   Commands in that section, `Gone=…`, run when the unit leaves the machine for good, with its app: what stays at
   every stop goes then.
9. **The check.** It runs `kiwi-stack verify`. Every container must be
   running, and the containers this apply made, started or restarted must be
   healthy where they have a health check of their own. verify waits for
   containers whose check has not passed yet, as
   [Using kiwi-stack](usage.md#how-verify-waits) describes. A container the
   apply did not touch, or that was not well already when the apply began, is
   named, and the apply goes on. If the check fails, the apply still runs the
   steps after it and fails at its end, naming the containers.
10. **The old images.** When the check passed, it removes the images of the
   stack's own repositories that nothing needs any more, as
   [Using kiwi-stack](usage.md#old-images) describes.

## Applying again

An apply can be repeated. The same bundle a second time changes nothing. A
new render of the same machine replaces what changed and restarts only those
containers.

The steps that reach into the system are also done only when something
changed. The apply restarts systemd-resolved only for a setting it has not
read yet. It writes the files with the kernel settings and kernel modules only
when they differ. It loads the rules for the groups of the home network only
when they differ or are not loaded. It adds the network's CA to the system's
trust store once for each certificate. It writes the files of the tagged
interfaces (VLANs) and sets the interfaces up only when a file differs or an
interface is not as the bundle says. It asks again which of the parts that run
by a permission may run only when one of them changed.

## Restarts that wait

With `KS_HOLD_RESTARTS=1` in its environment, an apply on a stack that runs writes every file and
starts what is new, but restarts nothing: the services that would restart are listed in
`/etc/kiwi-server/restart-pending` and keep running as they were, and the parts' own scripts on
the machine wait with them, except those that start before the stack
(`Before=kiwi-stack.service`): these start at once when they changed. `kiwi-stack held` restarts
what waits later. kiwi-server uses this for a
change that reached the machine as an effect of something elsewhere: its agent runs
`kiwi-stack held` in the machine's update window. A first apply, and an apply without the
variable, restart at once as before.

## An app that waits for its backup

When the backup before a new version of an app fails, the app stays on the version it runs, with
its containers, files, host units and lines in the backup script as they are on the machine. The
rest of the bundle is applied. At its end the apply names the app and the reason, and returns the
exit code 76. A failed backup never counts as a backup, however recent the last good one is.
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

## A new configuration or certificate of the reverse proxy

A new `nginx.conf`, TLS certificate chain or private key of the reverse proxy (`nginx.conf` and the
`.pem` files in its `PREFIX-nginx` folder) restarts nothing. The apply writes the file in place, so
the running container sees it, and nginx reloads: it checks its configuration with the new files and
its workers finish their connections. The apply waits until the new workers run. This happens at once, also while other restarts wait. An apply
that ends before the reload does it at the next run. Another container that mounts the proxy's
certificate, such as Kanidm's, restarts for it as before. A new image, unit file or mounted file of
the proxy still restarts it.

If nginx refuses a new configuration, the file it runs with goes back in place. The apply prints
nginx's reason, runs its other steps and returns the exit code 76. While a restart of the proxy waits
anyway, the new configuration waits with it. If nginx refuses a new certificate, it restarts, or waits
with the held restarts. The same applies when its check passes but the running nginx does not take the
files, for example because a port is in use: the apply prints nginx's reason.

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

Two programs write lines into a machine's log that mean nothing for the
network. An apply silences each of them, but only while the program still
writes that line. It tests the program itself at every apply, not its
version, and undoes the change at the first apply after the line is gone.

- **systemd-ssh-generator** (systemd 257, as on Debian 13). In a virtual
  machine without AF_VSOCK, a socket type for talks between a virtual machine
  and its host, it logs `Failed to query local AF_VSOCK CID: Cannot assign
  requested address` at every reload of systemd. The apply runs the generator
  into three empty folders and reads what it says. While it says that, a link
  `/etc/systemd/system-generators/systemd-ssh-generator` to `/dev/null` masks
  it. The network does not use SSH over AF_VSOCK.
- **setroubleshoot** (uCore). Its audit plugin `sedispatch` hands every SELinux
  denial to `setroubleshootd`, which writes an analysis of it into the log.
  While setroubleshoot is installed, the apply sets `active = no` in
  `/etc/audit/plugins.d/sedispatch.conf` and tells auditd to read its plugins
  again. The denials themselves stay in the audit log. When setroubleshoot is
  removed, the apply deletes the file it changed.

What is silenced is listed in `/etc/kiwi-server/silenced`, one line for each:
the name, the date since when, and the message. kiwi-server shows the list in
a machine's details. Anything someone else silenced the same way is left as it
is and is not listed.

## When a step fails

The apply stops at the step that failed and writes
`/var/lib/kiwi-server/role.failed`. That file names the step, the command and
the last lines of the log. Fix the cause and apply again.
