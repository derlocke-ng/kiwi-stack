# Changelog

## 0.16.4 — The stack's inner network is closed to the machine's LAN

- **The stack's inner network is closed to the machine's LAN**, over IPv4 and IPv6, on Podman and Docker. The published ports, the machine's containers, the VPN and a gateway's LAN go on as before. The rules are the nftables table `kiwi_inner`, kept by `kiwi-inner.service`; where Docker runs on Debian, Ubuntu or Armbian, an apply installs `nftables` if it is missing. A virtual machine on the machine reaches a container through its published ports.

## 0.16.3 — A power cut during an apply leaves no empty certificate store

- **A power cut during an apply no longer leaves a machine that trusts no certificate.** Fedora CoreOS came back with every CA certificate empty and the note that the network's CA was in place, so no later apply repaired it and no image could be pulled. The system's store of certificates is written to the disk before the note now, and one that is missing or empty is made again by the next apply, also on Debian and Ubuntu.

## 0.16.2 — No damaged app after a power cut on a nearly full disk

- Nearly full disk, Podman: an app's old image that comes back from the registry is written down before its pull, like every other image. After a power cut in the middle the app no longer starts on a damaged image.

## 0.16.1 — No false error at an apply

- An apply no longer prints `the role stopped during …, in ks_stack_pull` where no pull was cut short. The apply itself had gone on.

## 0.16.0 — A power cut during a pull leaves no damaged app

- **A power cut during or right after a pull no longer leaves a machine without that container.** Podman and Docker listed the image as present with empty files, and a master stayed without its VPN server and DNS until a person came. Each pull is now written down first, and the image is written to the disk before a container starts on it. After a power cut in between, the next start goes back to the image from before, without the Internet. `kiwi-stack status` says so.
- Layers of such a pull that Podman or Docker would take for present are not used again: with Docker's containerd store the start ends the lease that holds them, with Podman and Docker's older store the next pull is done twice.
- The update on Podman pulls the new images first; `podman auto-update` then only restarts the containers.
- **A restart of the machine no longer waits three minutes** for a unit that starts before the network, such as the guard of a gateway. While the machine goes down, `kiwi-stack stop` waits for none of the stack's own units: systemd stops them in its order.

## 0.15.1 — The network's names with both families

- **A machine's Pi-hole answers the network's names with their second, IPv6 address too**, once the network has one. The IPv6 line stands beside the IPv4 line, never in its place; a network without IPv6 gets the same files as before.

## 0.15.0 — The stack's bridge can have IPv6

- **The stack's bridge can have IPv6.** When a bundle asks for it, the whole stack restarts once, at the apply or in the update window. A power cut in between is finished at the next start; when the change cannot be done, the stack starts on IPv4 and says so.
- **Containers of others stay:** one that is not of this stack is named, never stopped. ufw follows the new bridge.
- **The host keeps its own IPv6 route** while Docker forwards IPv6. A kernel without IPv6 uses the same bundle on IPv4.
- An apply that is refused no longer changes the host's network settings first.

## 0.14.0 — Docker does what Podman does

- With held restarts (`KS_HOLD_RESTARTS=1`) Docker waits for the machine's update window too: a running container is not replaced by the apply, `kiwi-stack held` does it. Services that share a network wait together. One backup is made before the first change.
- A nearly full image disk (75 %) updates one image at a time, checks each app and removes unused images before the next pull.
- When a new image cannot be fetched, an app goes on with an earlier image of the same repository until the pull works.
- `auto_update` off: `update` makes no backup and restarts nothing. `verify` asks a starting Tang server itself instead of waiting for its next check. A warning names a route that takes a container's address outside the stack.
- A kernel without IPv6 starts the containers all the same: settings of `net.ipv6` are left out there.

## 0.13.0 — A phone on a USB cable never gets the machine's address

- **A phone on a USB cable does not get the machine's fixed address.** `kiwi-stack address` prefers a LAN card to a phone, whichever
  has the first default route, and a tunnel does not take the place of a USB network card. With NetworkManager 1.26 or later the
  address's profile leaves out the phones' drivers.
- **A fixed address that systemd-networkd refuses goes back at once.** Until now the refused file stayed on the disk.
- When an apply needs a decision, it also prints a line for programs: `kiwi-asks: without-backup APP` or `kiwi-asks: data-from APP …`.
- A check of new settings that ends early leaves no copy of the certificates in `/run`. The Docker mirror file is written to the disk
  before it is put back.
- `install.sh uninstall` says what stays on the machine.

## 0.12.0 — Docker to Podman and back with the data

- **A change of the container runtime takes the data in named volumes along**, in both directions between Docker and Podman. Until now an app with a named volume started empty on the new runtime. Every volume is copied while the stack is stopped, each file is compared, and only then the new stack starts.
- The images are fetched, and the room for the copies is checked, before anything stops.
- **If something fails or the power goes, the old stack runs on with its data and its files.** Docker is off again when it was off before, so the ports of a stack on Podman stay open.
- The old copy is never deleted. The apply says where it is and how large.
- Where it is not certain which data is right, the apply asks before it touches anything: `KIWI_DATA_FROM="APP:docker"` or `"APP:podman"`.

## 0.11.5 — LAN groups with Podman, public names on Docker

- Podman with LAN groups: a group reaches the published ports it is allowed to open. In 0.11.4 such a connection counted as one that goes straight to a container, and it was dropped.
- Docker: an apply that adds a public name goes through. The check of nginx before an apply could not put its stand-in for the certificate that is still missing.
- Docker's mirror file is on the disk before it takes its place: a power cut cannot leave an empty one.

## 0.11.4 — ufw with Podman

- ufw with Podman: the containers reach their DNS and the Internet, and the ports the stack opens are open. Until now a switch from Docker to Podman with ufw on left the apps without a network.
- ufw keeps your own rules: a ban or a limit you made stays, a rule you edited is yours, and an apply without a change writes nothing.
- A switch between Docker and Podman takes the other one's rules away.

## 0.11.3 — Docker does what Podman does

- Docker: an apply during a backup waits until the backup is done with an app's files. Until now it stopped and started every container, which also ended the backup.
- Podman: an app whose health check runs seldom is asked again while it starts. An apply waited minutes for it.
- A ban of one address in ufw no longer counts as a rule of your own that closes the port for everybody, and what your own rules say stays.
- Held restarts, LAN rules, backups and names: repairs from two reviews of the whole program. On Docker the same commands now do the same as on Podman.
- A filesystem without fsync stops nothing, and an app that sleeps keeps the backup it still owes.

## 0.11.2 — searches read to the end

- What a program prints is read to its end before it is searched. On a busy machine an address, a package or a container that was there could count as missing now and then.

## 0.11.1 — An update is taken back only when every container could be looked at

- An update is taken back only when every container of the machine could be looked at. When the container engine gave no answer, that counted as nobody else using the image, and its name went back to the old one.
- On a nearly full disk an app whose image another image name keeps is no longer stopped to make room: stopping it would free nothing.
- An app that still runs on its old image because the last try had no room is tried again.
- The files that the stack writes are readable for root only from the first byte on.

## 0.11.0 — An update says which images wait, and a full disk no longer stops the VPN

- An update that has to wait for an image names each one (`not updated yet: IMAGE`) and ends with exit code 75. It tries again in six hours. An apply says the same and ends with 76. The running app keeps its image meanwhile.
- The last line of an update and of an apply lists each image with its result: `images: db:1=current dns:2=network web:1=new`.
- On a nearly full disk the VPN, the name services, the control page and the reverse proxy keep running and keep their image. An ordinary app makes room only when the registry's sizes say that the new image fits once the old one is gone.
- With docker, no container starts on a new image until the whole pull went through.
- `kiwi-stack update --go-back NAME` checks the image the container runs. If the earlier image is gone, it ends with 1 and leaves the note in place.
- An image that came late restarts its app, also while others still wait.

## 0.10.0 — Applies wait for each other; ufw rules carry a mark

- `kiwi-stack apply DIR` by hand waits for an apply or update that runs, says so, and gives up after 15 minutes with exit code 75. It also works where `flock` is missing.
- A stack-only apply leaves its mark, so an update that was making its backup meanwhile makes it again.
- ufw: the rules kiwi-stack adds carry its mark. When the last app that uses a port goes, the next apply removes the rule, for IPv4 and IPv6. A rule a person made stays, also on the same port. When IPv6 is turned on in ufw later, the next apply adds the missing half.
- `kiwi-stack ready list` and `lease list` show each container's state on Docker too. They ended with `docker_state: command not found`.
- `kiwi-stack old-images --help` shows the usage and removes nothing. An unknown argument is refused.
- `kiwi-stack start` no longer restarts the host units it has just started.
- An embedded file is read to its end: no more `base64: write error: Broken pipe` in the log.
- The guides and usage texts say what the commands do.

## 0.9.99 — A machine that had podman before: its containers get DNS

- A machine that had podman before kiwi-server gets the containers' DNS (aardvark-dns) on Debian: without it a fresh Pi-hole found no name and restarted for ever. Where it cannot be installed, the apply says so and goes on.
- An apply looks once, before the first pull, whether podman can use its image storage: a storage.conf that points at a place that is gone is named with its file, and the apply stops only when podman cannot work at all. An unpack folder that cannot be written is a warning.

## 0.9.98 — 0.9.98: an install over the VPN keeps its tunnel's routing rule

- **A machine installed over the VPN keeps its one-time tunnel's routing rule** when systemd-networkd starts for the first time in its first apply: the control node no longer loses it in the middle of the setup. A restart of systemd-networkd that fails is said and tried again by the next apply.

## 0.9.97 — A Pi-hole keeps the network's names; two applies at once

- **A Pi-hole no longer loses the network's names** when an apply moves them between its names file and the zone's view: each write of one names file has dnsmasq read the others again.
- **Two applies of one machine at once:** the first one's end no longer removes the second one's role script.

## 0.9.96 — The LAN cache serves images and packages to the network

- **The cache on a site's LAN is found by each machine itself (`kiwi-stack cache-near`)**, right before images are fetched, with a fixed address or one from DHCP. The cache says its LAN address (cache 1.1.0), and what answers there must hold its certificate. Then it is podman's first mirror and apt's proxy. When it is off, images come from elsewhere at once, without half a minute of waiting for each. Never over the VPN. The system's own updates (rpm-ostree, apt) look before they start, too.
- **A cache on the LAN that disappears in the middle of a pull no longer holds an update up.** podman waited about 16 minutes on the dead connection. The machine now notices after about half a minute and closes it, and the pull goes on from the next mirror or the registry. `kiwi-stack cache-watch` does it while an update or an apply fetches images.

## 0.9.95 — A retry waits for what the update waits for

- **The retry of a postponed update goes through the weekly update's own service**, so what that one waits for holds for the retry too: of two masters in use, one updates while the other one is up.

## 0.9.94 — Every disk an app needs

- **An app that needs two disks starts with the second one.** The wait ended with the first, and the app stayed down.
- **A disk on LVM that comes late is mounted**, also on a machine without `/etc/crypttab`: the wait for all disks ended there. A disk named by its path (`/dev/sdb1`) is asked for once it is there.
- **An apply with the stack's folder on a missing disk ends before it writes there.** The new files lay hidden under the disk once it was mounted.
- **A link on one disk to a folder on another one:** the second disk counts too.
- **docker:** a container with a folder of its own over a disk inside its data is not started again at every apply. A part kept ready does not start when what it needs may not.

## 0.9.93 — An app waits for its data disk

- **An app whose data disk is missing stays down.** When `/etc/fstab` names a disk for an app's folder and it is not mounted, the app does not start on the empty folder. The disk is named, and the app starts by itself once it is mounted.
- **A disk that comes late** is mounted when it is there (the unit `kiwi-stack-disks` waits for it). One that was mounted since the start and that somebody unmounted stays as it is.
- **A missing disk fails no apply:** the app is named, everything else arrives. An NFS server that does not answer takes no running app down. `kiwi-stack verify` still exits with 1.
- **docker:** an app that began on the empty folder starts again with the disk, and an apply no longer starts an app while its data is put back.
- **podman:** `kiwi-stack stop` ends what needs others first, so that Nextcloud finishes the upload it is writing.
- Known: after a power cut docker itself starts such an app on the empty folder, until `kiwi-stack start` looks (13 to 20 seconds in a VM).

## 0.9.92 — A role run by hand asks for the seed before it touches a disk

- **An apply with the secrets of another seed is refused before its first step.** It was refused before the stack's files, after the data disks' keys had been written: the machine kept a key that did not open its disk at the next start.
- **The refusal names the ways out:** a network whose `secrets/seed` was lost restores that file; one that was restored from an older backup rotates its service secrets, which brings every machine onto one set again.

## 0.9.91 — The journal of the unit that failed

- An apply that ends because units did not start names the journal of the one that failed, not of one that only waited for it.

## 0.9.90 — A held apply no longer fails for a service that waits for the window

- An apply whose restarts are held for the maintenance window no longer fails for a new service that waits for the window too. One that has to run before the containers still counts.

## 0.9.89 — One address for every name, a needed service that fails is an error

- **Names, one address for every name:** a site's gateway and each master answer a name with the machine's one VPN address; a second master in use also with its place in its range for phones. Needs kiwi-server's part and kiwi-modules' vpn-server 1.8.0 and dns 1.5.0.
- **Debian machines with the mesh app get `wireguard-tools`:** direct connections between machines at one site and the move to a standby master need `wg`.
- **An apply says when a needed service of the machine did not start:** it ends with an error that names the service. Until now that was one warning among the other lines. What an app's service leaves on the machine goes with the app.
- **A container can have a condition (docker):** one with `x-kiwi-check` starts only when that command succeeds. An app that may go out through the VPN only does not start without its rule.
- **An app whose restore broke off no longer keeps the rest down (docker):** docker compose could refuse to start anything of the stack.
- **An app that is new (docker):** an apply that went well no longer leaves a failed mark on the machine.
- **`kiwi-stack wg-key`:** a trial whose files are not all there leaves the tunnel's config as it is.

## 0.9.88 — The proxy reloads, docker replaces only what changed

- **The reverse proxy takes a new configuration without a restart:** a new or changed name answers at once, also while restarts wait for the update window, and open connections stay. Until now the proxy's restart was held, and until the window nobody reached the new name. If nginx refuses the new configuration, the proxy goes on with the one it had, and the apply says why and fails at its end. On docker it reloads too, instead of restarting.
- **An apply on docker leaves running what did not change:** it stopped and started the whole stack each time. Now only the containers with another setting or image are replaced, and those that mount a changed file restart, with what lives in their network. The whole stack still stops and starts when one of its networks changed, or when `docker compose up` fails.
- **What has to be there before the containers starts before them, in an apply too:** a unit of the machine that says `Before=kiwi-stack.service` started only after the containers were up when it came or changed with an apply. An app that may go out through the VPN only sent past it for that long. Such a unit now starts first, also with `kiwi-stack start`. The mesh app's WireGuard is one of them: a change to it no longer waits for the update window when a container's restart does.
- **With automatic image updates off, an apply brings newer images into use (podman):** it pulled them and restarted nothing, so a container took its new image whenever something else restarted it. The apply restarts those containers now, or in the machine's maintenance window when restarts are held for it.
- **A changed update time starts nothing at once:** a weekly update set to another day, or a daily VPN restart set to another hour, started the same day when the new time lay between the timer's last run and now: systemd counts from the last run it knows. The timer is stopped before systemd reads its new time, and counts from now. The same for a weekly update that was turned off and is turned on again.
- **A part's timer does not start at once either:** the timers of the parts (the backup, the VPN client's daily reconnect) started what they are for in the middle of an apply that gave them an hour that had passed. And the reconnect ran right after a start of the stack when its time had passed while the stack was stopped. Both now wait for the next time. A backup that was missed while the stack was stopped still runs at the start.
- **LAN groups, what is sent to everybody:** a datagram to a broadcast address or to a multicast group is looked at like one to the machine's own address, so a group's rule holds for it too. Neighbour discovery, DHCP and IGMP come through for every device, as before. The machine still hears its own broadcasts and multicasts. VRRP comes through too, also when it goes to the machine's own address (`unicast_peer`, as the vip app sets it): a pair whose addresses are in a limited group did not hear each other.
- **Only the stack's own images are removed:** an update ran podman's or docker's own prune, and an apply on a disk that was 75 % full removed every image nothing used. Both took images of any repository on the machine, and the prune took the image before a release built anew under the same name, the one to go back to. Now `kiwi-stack old-images` is the only thing that removes images, and it finds the stack's images that lost their name too. That holds for images pinned by digest as well. On a disk that is 90 % full it also removes the images the containers ran before, and names the containers. When a new image finds no room, they go at any level, except that of a container that is not well, and the pull is tried once more. The image that `kiwi-stack update --go-back` uses always stays.

## 0.9.87 — A backup before a new version, quiet applies, only the stack's own images

- **A backup before an update only when an image is newer:** a weekly update that found nothing newer still made its backup first, and the backup stops the apps that must stand still for it. With podman the update asks first; nothing newer, no backup and no update.
- **Three more steps of an apply that changes nothing do nothing:** the names files of the Pi-hole are no longer put in their place again at every apply (a repair from 0.9.66 that nothing needs any more), the tagged interfaces' files are written and their script run only when something differs, and the parts that run by a permission are asked about again only when one of them changed.
- **Router advertisements, when the network says so:** with `KS_STACK_RA` a machine takes no router's advertisement (`none`), or only those of the routers named by their MAC address. Not set, nothing changes on a machine: every router's is taken as before.
- **Old images go:** after an update or an apply that ended well, kiwi-stack removes the images of the stack's own repositories that no container uses and no image name of the stack points at. The image each container ran before stays, and what a note of an update keeps. A control node held 80 images of its control service, 6.5 of 7.0 GB unused; a master in RAM keeps them in its memory. It says what went and how much room that gave. `kiwi-stack old-images` does it by hand.
- **Another name for the same image restarts nothing:** an apply that changes nothing of a container's unit file but the name of its image leaves the container running when that name points at the image it runs (podman). A control node's unit file named its image `…:2` at one apply and `…:2.415.0` at the next: it restarted each time, its page was away for a second, and the log of the job that ran was gone. Another image, or one that is not on the machine, restarts as before. The next update asks the registry for the name in the unit file.
- **An update that restarts no container restarts nothing else:** `kiwi-stack update` restarted every host unit and every timer of the stack each time, also when no image was newer. On a master that was the blocklist and fail2ban timers and the conntrack and sshd-log services, at every update of an unchanged network. They start again only after an update that restarted a container.
- **An apply that changes nothing leaves the system alone:** systemd-resolved is restarted only for a setting it has not read (every apply of a machine with a Pi-hole restarted it), the rules for the groups of the home network are loaded only when they differ or are not loaded, and the network's CA goes into the trust store once, not at every apply.
- **The kernel settings survive a power cut:** the files with the kernel settings and modules were written anew at every apply, into the files themselves. They are written whole, and only when they differ.

## 0.9.86 — Masters that leave quietly

- **A master that is about to stop answers no ping.** A machine asks its DNS server whether it stops only then. Asked every few seconds, the question went into Pi-hole's log, which keeps 91 days: 48 MB for each machine.
- **A bundle from a newer kiwi-modules** that sets something this kiwi-stack does not know is refused by `kiwi-stack apply DIR` before anything is touched. It was left out without a word.

## 0.9.85 — a master says that it stops

- **A master says that it stops:** with two masters in use, one that stops on purpose (a restart of the machine, an update or an apply that restarts its VPN server or DNS, `kiwi-stack stop`) first answers every name with the other master's address for 35 seconds, and `_kiwi-leaving.DOMAIN` for the agents that ask. Every device is on the other master before it goes, a phone with any WireGuard app too. Not with one master, or while nobody is connected.
- **A data folder that is a link is left as it is:** an apply gave the folder behind it to the stack's user. No module of today puts a data folder where a container could swap it (a point the security scan of 20 December left open).

## 0.9.84 — the weekly update emptied means never

- **Weekly image update emptied means never:** the timer of a machine that had one stayed, and it went on updating every week. The timer goes now, and a retry that waits.

## 0.9.83 — a restart takes 90 seconds less

- **A restart takes 90 seconds less:** on a machine with plain WireGuard the stack's stop waited for the VPN, whose stop waits for the stack, until systemd gave up. `systemctl stop kiwi-stack` hung the same way.
- **No update without its backup:** a machine that has the backup app and lost `kiwi/backup.sh` updated without a backup and without a word. It stops now and says what brings the script back. When an apply ran between that backup and the update, there is a second one.
- **A nearly full disk:** from 85 % on, an app whose image changed was stopped and its old image removed before the new one was there. With the registry away the app was gone; on a master in RAM that is the network. Now both images stay when both fit, nothing stops while the registry does not answer, and when the pull breaks off the app runs on its earlier image again.
- **An image that cannot be pulled** leaves its app on the image it has, when that is the same software.

## 0.9.82 — an app whose restore broke off stays down

- An app whose restore broke off stays down, also through an apply, an update and a restart (kiwi-modules 0.215.0 decides it): `docker compose up` leaves it out, and `status` and `verify` say why it is down.

## 0.9.81 — a status looks once

- `kiwi-stack status` asked for a minute whether a stopped service came back. It looks once now and answers within a second or two; `verify` and an apply ask again as before.

## 0.9.80 — an apply waits for a restore

- `kiwi-stack verify` waits while apps are being restored from the backup (15 minutes at most) and looks again when that is done. An apply that ran at the same time failed because they were stopped for it.

## 0.9.79 — a postponed update starts nothing

- On a Docker machine, an update that a registry was away for said that the running containers stay, and then ran `compose up`: images that had come before the registry went away were started beside the old others. It ends there now and is tried again in 6 hours.

## 0.9.78 — one start after a switchover

- `ks_nameless`: a quadlet that differs only in its `[Install]` lines is the same container. A warm standby's has none; the apply after a switchover added them and restarted every container of the app, which had just started (Nextcloud: uploads refused for 54 s, now 34 s).

## 0.9.77 — shellcheck's array warning

- `ks_names_resolved`: its list of the old name servers is called `upstream`, not `was` (another function's string): newer shellcheck saw one array, and every role script failed its check.

## 0.9.76 — machines ask for names instead of copying them

- A machine whose agent holds the network's zone (`KS_STACK_NAMES_ASK`, kiwi-server backlog 4, engine step 3 PR 6) asks for the network's names: systemd-resolved gets `Domains=~DOMAIN` and its own Pi-hole, its site's gateway, then the masters in use (`StaleRetentionSec`), and the hosts block shrinks to the control node and its own names. Resolved is set up while the full block is still there; the block shrinks only after, and stays when anything fails. Debian and Armbian without resolved get it, with their old servers kept for the rest of the Internet (`kiwi-names-upstream.service`). Without the ask line, the full block comes back first, then the resolved config goes.
- `own_dns` puts the asked servers after the machine's own Pi-hole. `kiwi-stack names` exits at once when there is no view and no zone.hosts.

## 0.9.75 — a DNS server answers the network's names from its zone

- `ks_stack_names` (lib.sh): a master's Pi-hole or a gateway's dns part that kiwi-server has moved (`KS_STACK_NAMES_VIEW`) gets the network's names as `names/zone.hosts` from the zone the machine's agent holds: a master its own column, a gateway its site's LAN addresses and the first master that answers. Written before the records go and removed only after they are back: no gap. Duplicate names: the last line wins. `kiwi-stack names` is a thin wrapper around it. kiwi-server backlog 4 (engine step 3, PR 5).

## 0.9.74 — known noise in the log silenced, and listed

- At every apply, two known messages are tested on the program that writes them, and silenced only while it still does:
  systemd-ssh-generator's `Failed to query local AF_VSOCK CID` (systemd 257 in a virtual machine, at every reload of systemd) is
  masked, and setroubleshoot's analysis of each SELinux denial (uCore) is switched off at its audit plugin; the denials stay in
  the audit log. Once a program no longer writes its message, the change is undone.
- The list is in `/etc/kiwi-server/silenced` (name, since when, the message), for kiwi-server to show in a machine's details.

## 0.9.73 — Debian time servers with NTS too

- A Debian or Armbian machine that no time server of the network is above (a master, one that serves the time itself) gets chrony in
  place of systemd-timesyncd, so that it asks the servers that prove who they are (NTS) as Fedora CoreOS and uCore do since 0.9.72.
  Machines that ask the network's time servers keep what they have.

## 0.9.72 — the network's time from servers that prove who they are

- A machine that asks none of the network's time servers (a master, one that serves the time itself) asks two that prove who they are
  first, with NTS: Germany's national metrology institute (PTB) and Netnod. chrony prefers them; where their port 4460 is closed, the
  public pool keeps the clock as before. Debian's systemd-timesyncd cannot do NTS: it stays as it is.

## 0.9.71 — a Tang server switched off is named as switched off

- `kiwi-stack verify` and the end of an apply named it among the running ones ("all kn-nginx, kn-tang-away running"). Now: "all kn-nginx
  running, switched off: kn-tang-away".
- Tried on a Fedora CoreOS machine: a stack's first start with an image that cannot be pulled. The rest runs, the apply fails at its end and
  names the image, and the next apply with the right image brings the missing one (0.9.61).

## 0.9.70 — a fixed address arrives on Fedora CoreOS and uCore too

- `kiwi-stack address` works where NetworkManager runs the network, as it did under systemd-networkd: the new address is taken at
  once, and when the router is not there with it, the connection from before comes back. Until now a machine of these
  systems kept the address it had, and a machine that came in place of a lost one had another than its name said.

## 0.9.69 — a Tang server switched off is not down

- A Tang server stopped on purpose (automated unlocking off for a machine) no longer fails every apply of the machine it
  runs on.

## 0.9.68 — a crash loop from before does not fail an apply

- A container that was between two of its restarts, or had failed, when an apply began is named ("not running, from before this
  apply: …") and the apply goes on, as it already did for one that was running but unhealthy. One such container failed every
  apply of its machine.

## 0.9.67 — an exit of its own for "something is not up"

- An apply that did all it had to and finds a container not up, or an image it could not pull, ends with 76 instead of 1.
  Whoever asked for an update as well can go on with it: a newer image may be what that container needs.

## 0.9.66 — new DNS names stay

- **A machine or site added to the network keeps its name.** An apply's temporary file lay in the folder Pi-hole watches: Pi-hole
  read the names from it and forgot them when it went. A new name was "no such name" from the next apply on, until
  Pi-hole restarted. What becomes a file lies hidden beside it now, and an apply has a running Pi-hole read its names
  once more, which brings lost ones back.

## 0.9.65 — an empty file is a file

- A role that brings an empty file no longer stops with "no file for …": a backup server that keeps nobody's backups yet
  (a machine added as one) has an empty list of users.

## 0.9.64 — every machine keeps its time

- **A machine without a time service gets one**: a Debian or Armbian adopted as it runs may have none, and its clock drifts
  (one was 23 minutes ahead after half a year). systemd-timesyncd is installed there, and a service that is there but off is
  switched on. A masked one stays off. The clock is right before the VPN starts: WireGuard refuses a machine whose clock is
  set back later.
- chrony on Debian asks the network's own time servers first too: its settings were looked for in Fedora's place only.

## 0.9.63 — verify waits for healthy; a new image that fails goes back

- **`kiwi-stack verify` waits for healthy** (backlog 11): a container with a health check of its own must say healthy.
  "starting" is waited for as long as its own check may take (start period + interval × retries + 10 s), 300 s at most
  (`KS_HEALTH_WAIT`), never longer for one container; "unhealthy" fails, naming the container and the last line its
  check wrote. One whose own time is longer than the limit is named as still starting, no failure. A check that runs
  seldom (Tang's, every 5 minutes) is asked once at once on podman. A container without a check only has to run; one
  that cannot be found counts as not running. `status` looks once and waits for nothing.
- **An apply judges what it did**: it notes each container at its start (`/run/kiwi-stack/apply-snapshot`), and its
  check fails only for a container it made, started or restarted, or that was restarted with one of those. One it did
  not touch, or that was not well already at its start (a part that restarts itself every few minutes), is named and
  the apply goes on. When the check fails, the apply still runs its later steps (the parts kept ready, the units, the
  parts' own scripts) and fails at its end, as for an image it could not pull.
- **An update checks each container that got a new image** (as verify waits; one without a check must stay up 30 s
  without a restart, `KS_UPDATE_SETTLE`; a restart that comes from the container whose network it shares does not
  count). One that never ran on its new image (its restart failed, the runtime says why it could not start it; not one
  that is only gone, as podman removes one that ran and stopped) goes back whatever its label: nothing can have changed
  its data, and no machine is left with its VPN, names or proxy down on an image that does not start. Unless another
  container of that image name ran on the new image without the label: then the name stays, the container stays down
  with a note, the update exits 1, and `status` names it first. With podman, `podman auto-update` puts the old image
  back itself; the update reads its report (`--format`, "rolled back"), exits 1, notes the new image as one that
  container went back from (not tried again while the registry has it), and notes each other container of that name
  that runs the new image and starts the old one at its next start. One that ran and is not well:
  - goes back when that is its own choice (the label `kiwi.update.go-back=true`, for parts without data of their own,
    and only when every container on the machine that uses that image name, running or not, has it): the image name the stack uses points at the image it had
    again (a tag on the machine, so a restart, a reboot and the next apply start that one), it restarts, and the update
    says `went back: NAME NEW unhealthy, OLD restored`. Later updates keep it there while the registry still has that
    image (matched by image name, so containers sharing it stay together), try a newer one when it comes, and drop the
    note when the registry has the old one again; an apply that pulls it puts the old one back too.
  - else stays on the new image (no part with data moves by itself), the old image is kept on the machine, and the
    update exits 1: `kiwi-stack update --go-back NAME` goes back by hand, `--forget NAME` drops the note. A container
    whose check never said healthy in its time, or that was unhealthy before the update and is no worse, never goes
    back by itself. A kept note goes once the container is healthy, or without a check up longer than 30 s.
  The notes are in `/var/lib/kiwi-server/update-went-back` (`NAME REF NEW OLD WHEN back|kept WHY`, for kiwi-server to
  read); `status` shows them. A new image that does not start no longer ends the update early: it is judged, the old
  copies are dropped after the check, and the update exits non-zero. podman and docker; on podman, while a container has gone back, the update pulls image by image
  instead of `podman auto-update` (with the same handling of a registry that does not answer), and on a nearly full
  disk each container is checked before its old copy goes. Not covered: images named by digest, and a machine without
  a copy of the old image (a master in RAM after a boot).
- **An update and an apply never run at the same time**: after its backup the update takes the apply's lock
  (`/run/kiwi-apply.lock`, as kiwi-server's apply and machine agent do), waits up to 15 minutes, else exits 75 and is
  tried again in 6 hours; `kiwi-stack-update.service` takes 75 as done (`SuccessExitStatus=75`). `--go-back` and
  `--forget` wait the same way and schedule nothing.

## 0.9.62 — the network's names as a view, when asked

- **`kiwi-stack names` writes a master's or a site gateway's view of the network's zone** (kiwi-server's engine step
  3, docs/design/names.md there): from the zone kiwi-server's agent keeps, with awk, into `names/zone.hosts` of the
  Pi-hole's names folder (read again within a second, nothing restarts). A master answers with the addresses in its
  master's range, a gateway with its site's LAN addresses. Only when the bundle says so (`KS_STACK_NAMES_VIEW`, in
  stack.env as `STACK_NAMES_VIEW`); nothing sets it yet, so nothing changes on any machine.

## 0.9.61 — one missing image no longer stops the rest

- **An image that cannot be pulled, with no copy on the machine, no longer stops the whole stack** (backlog 72,
  the research of 13 Dec 2026, C1): a RAM master has no copy of anything at every boot, and one registry away
  (Tor was on Docker Hub only) kept every part of it down. Now the rest is pulled and started, what needs the
  missing image waits, and the apply still fails at its end, naming the image, so the next apply tries again.

## 0.9.60 — the daily VPN restart goes when emptied

- **The daily VPN restart goes when its setting is emptied** (backlog 76): its timer and service are disabled and
  removed. Before, an empty `daily_vpn_restart` only wrote no new timer, and the old one kept restarting the VPN
  client every morning.

## 0.9.59 — the weekly update spread out

- **Each machine updates its apps at its own fixed time within two hours of the set one** (`RandomizedDelaySec=2h`,
  `FixedRandomDelay=true`), not every machine in the same ten minutes: a master and the nodes behind it restarted
  their VPN at once (the research of 13 Dec 2026; the owner's yes).

## 0.9.58 — a retry that retries, marks that clear

- **A postponed or half done update is tried again every 6 hours until it goes through** (the review of 13 Dec 2026):
  the retry ran as `kiwi-stack-update-again`, and a second one under that name could not start while the first still
  ran, without a word. Each retry has a name of its own, and one that waits gives way to the newer one.
- **An update that went through clears both marks**: "postponed" (a registry away) and "not updated" (a full disk's
  images) were each cleared only by their own path, so a warning stayed until a reboot; with `auto_update` off both go.

## 0.9.57 — the role log keeps its last lines

- **The role log no longer grows for ever** (the research of 13 Dec 2026; a master in RAM keeps it in memory): once
  `/var/log/kiwi-server-role.log` passes 5 MB, an apply keeps its last 5,000 lines, root's alone from the first byte
  and put in its place as the stack's files are.

## 0.9.56 — system files written so that a power cut leaves the old one or the new one

- **The home's group rules (`lan.nft`), podman's DNS port, systemd-resolved's drop-in and `chrony.conf`** are written
  beside the file and put in its place on the disk, as the stack's own files are; `chrony.conf` was rewritten in
  place, so a power cut in the middle could leave it empty, and the others came back empty after a power cut in
  the next minute (the research of 13 Dec 2026).

## 0.9.55 — kiwi-stack address works again

- **`kiwi-stack address` works again**: it called a function only the library has, which is not loaded for this verb,
  and failed since 0.9.9 (the research of 13 Dec 2026). A check keeps such verbs from calling the library.

## 0.9.54 — an update that did not finish is tried again soon, and said

- **A postponed update is tried again in six hours** (`KS_UPDATE_AGAIN`, a transient timer), not at the next weekly
  window (the research of 13 Dec 2026).
- **A full disk's one-by-one update names what it did not get**: an image whose pull failed is said, written to
  `/run/kiwi-stack/update-not-done` (kiwi-server reports it), and tried again in six hours; the rest goes on.

## 0.9.53 — several mirrors per registry

- **A registry may have several mirrors, asked in order** (`KS_ROLE_REGISTRY_MIRRORS[reg]` space-separated): the LAN's
  cache, then the network's copy of the image elsewhere (kiwi-modules' GHCR copies of Docker Hub's core images), the
  registry itself last; signatures are read at each.

## 0.9.52 — a registry away postpones the update, it does not fail it

- **`kiwi-stack update` asks a registry that does not answer again** (after 1 and 3 minutes); still away, the update is
  postponed to the next window (`/run/kiwi-stack/update-postponed`) and the unit does not fail. The running containers
  stay as they are. A failure of any other kind fails as before (kiwi2, 13 Dec 2026: Docker Hub away for a minute
  turned a machine's update into a failed unit and a warning).

## 0.9.51 — new certificates without a restart

- **A new certificate of the reverse proxy is taken with a reload, at once.** Its TLS certificate
  chains and private keys (`PREFIX-nginx/*.pem`) are written in place, since the container mounts
  each file by itself, and nginx checks its configuration and reloads: no restart, no connection
  dropped. Until now a changed certificate restarted nginx, and with `KS_HOLD_RESTARTS` (kiwi-server's
  engine) that restart waited for the machine's update window. In the lab on 9 Dec 2026 the
  certificates a CA rotation issued again were served only after *Now* on each machine's page. An
  nginx that refuses restarts instead, or waits with the held restarts; an apply that ends before the
  reload does it at the next run (`/etc/kiwi-server/reload-pending`). Another container that mounts the
  proxy's certificate (Kanidm serves its sign-in with it) restarts for it as before: it reads it at its start.

## 0.9.50 — a master keeps its route of the mesh

- **A restart noted for a part that is gone is dropped.** A restart still due from an earlier run
  (`/etc/kiwi-server/restart-pending`) for a part taken off the machine since could not run: its unit
  is gone. The failure kept the whole list, so every later apply restarted the rest again and
  warned. Seen in the lab on 8 Dec 2026: a VPN client replaced by the mesh part, and the control
  node's proxy restarted at every apply. `kiwi-stack held` skips such a part too.
- **A master keeps its route of the mesh when its VPN server restarts alone.** An apply restarts what
  changed after `kiwi-stack up`. A master's VPN server restarted that way takes its stack network with
  it (the proxy and DNS share its network namespace), and the host's route of the mesh went too. The
  master then reached no machine of the mesh, and its own reports to the control node failed until the
  next start. In the lab on 8 Dec 2026 that lasted three hours on gate. The route is set again after
  those restarts and after `kiwi-stack held`, as `update` already did.
- **`kiwi-stack mesh-route`: the route of the mesh, set again.** The same loss came with any other
  restart of the VPN server alone: by hand, after a crash, by an update of its image. The unit of the
  container the stack routes the mesh through (the VPN server on a master, the VPN client on a node)
  runs this after each of its starts (kiwi-modules 0.159.0). Tried in the lab on gate: the VPN server
  restarted by hand and killed (systemd started it again), the route stayed and its reports went on.

## 0.9.49 — the mesh without a VPN client

- **A route of the mesh into a VPN client that is gone goes.** A machine whose stack lost its VPN
  client (kiwi-modules' mesh part: the machine's own WireGuard) kept its route into that container's
  network until the next restart, and it won over the machine's own interface.

## 0.9.48 — a named master with a standby

- **`kiwi-stack endpoint` follows an address the switch wrote.** With a master reached by name the
  VPN client reads `wg0.resolved.conf`; the switch to the standby writes the standby's address into
  `wg0.conf`, and `endpoint` stopped there, as for any address, so the client stayed on the
  master's address. Now an address in `wg0.conf` is taken into `wg0.resolved.conf` where that file
  exists, and the timer restarts the client when it changed.

## 0.9.47 — restarts that wait, and a master that is named

- **`KS_HOLD_RESTARTS=1`: what must restart waits.** For kiwi-server's engine, where a machine
  fetches a change by itself: when the change came as an effect of something elsewhere, the
  stack's files are written and what is new starts, but the services that would restart are
  kept in `restart-pending` and left running (`ks_stack_hold`). A part's own script on the
  machine waits with them. `kiwi-stack held` restarts them and runs those scripts: the agent
  calls it in the machine's update window, or at once when a person says so. Without the
  variable nothing changes.
- **A master that is named, not numbered.** gluetun takes only an address in its WireGuard
  config, so with a name for the master (a dynamic DNS name) a node's VPN client ended at once.
  Where `wg0.conf` names its endpoint, `kiwi-stack start` and `up` resolve the name on the
  machine first and write `wg0.resolved.conf` with the address, which the VPN client reads
  (kiwi-modules 0.146.0 mounts it). `kiwi-stack endpoint`, run every minute by the new
  `kiwi-stack-endpoint.timer`, writes it anew when the name answers with another address and
  restarts the VPN client and what lives in its network. A name that does not resolve keeps
  the address it had. Tried on Debian, Fedora CoreOS and Armbian in a lab: nodes were back on
  the VPN within a minute of the master moving.

## 0.9.46 — a file a part reads by itself restarts nothing

- A module can mark a file it renders as read again by its running part (`live`, carried in the
  manifest as `KS_STACK_LIVE`). Its change is noted (`read again while running:` beside the
  times) and restarts no container, though the container mounts it; any other changed file in
  the same folder still does. kiwi-modules 0.140.0 gives the DNS names this way: before, a new
  or removed site restarted Pi-hole on every DNS machine of the network. A manifest without
  the list (an older kiwi-server) restarts as before.

## 0.9.45 — firewalld is asked over D-Bus

- The firewall steps of an apply asked firewalld up to seven times with `firewall-cmd`, which
  starts Python each time: 0.7 s per question on a small machine. They ask over D-Bus now
  (`busctl`, a hundredth of a second), and `firewall-cmd` only where busctl does not answer and
  for what has to be added. An apply that changes nothing on a uCore machine: the role 9.9 s
  became 7.1 s. Drilled: `tests/drills/firewall-reload.sh` of kiwi-server (an apply, then a
  reload of firewalld by hand; the stack network stays trusted and the sites are served).
- The firewall checks no longer ask this computer's own firewalld when busctl is there.

## 0.9.44 — Debian's package lists once a day, not with every apply

- Every apply of a Debian machine fetched the package lists again (`apt-get update`), with
  nothing to install: 18 of an apply's 43 seconds on a Rock Pi E, a few seconds on a virtual
  machine. Now once a day (`ks_apt_fresh`, a mark in the state folder); a first apply and any
  install of a missing package fetch them as before. An apply that changes nothing on the
  Rock Pi: 43 s became 24 s.

## 0.9.43 — an apply that changes nothing no longer makes systemd read its units again

- Every `systemctl daemon-reload` makes systemd read all its units again: a quarter of a second
  on a small virtual machine, 0.8 s on a server with many units, a second and a half on a Rock
  Pi. `systemctl enable` and `disable` do the same each time, changed or not. A role that
  changed nothing did it ten times. Now: a unit is enabled only when it is not yet
  (`ks_enable`), disabled only when it is there (`ks_disable`), and systemd reads its units
  again only when a unit or quadlet was written or removed, or when a file under the units'
  folders is newer than this tool's last reload (`ks_reload`; someone else wrote a unit, or
  the machine started since).
- The quadlets are written first and the ones no module has any more removed after. Until now
  every quadlet was removed and written anew with each apply, so each apply had to make systemd
  read them again.
- `kiwi-stack up` leaves its own reload out when an apply calls it (`KS_RELOADED`).
- Measured with kiwi-server's own steps changed the same way (2.321.0), an apply that changes
  nothing: 17 reloads became none; 67 s became 43 s on a Rock Pi E, 29 s became 21 s and 14 s
  became 10 s on two virtual machines.

## 0.9.42 — a question for an image without a shell

- `KS_STACK_CHECKS`: a command written as `exec PROGRAM ARGS` runs the program itself in the
  throwaway container, without `sh -c`. Kanidm's image has no shell, and its own config test
  (`kanidmd configtest`) could not be asked.

## 0.9.41 — verify names a service that runs but is not well

- `kiwi-stack verify` (and so the end of every apply, and `kiwi-stack status`) names the
  stack's containers that run and fail their own health check: "unhealthy (it runs, and its
  own check fails): kn-vault". It is no failure by itself: an apply that changed something
  else does not fail for a part that hangs since yesterday. A container the apply just
  restarted is "starting" and is not named.

## 0.9.40 — a part is asked before its new files are written

- **`KS_STACK_CHECKS`** (`container|command`): before an apply writes anything of the stack, the
  command runs in a throwaway container made like the named one will be: its image, its mounts,
  its names, no network, nothing it writes kept. The files the apply brings are mounted from a
  copy, the rest from the machine. A command that fails stops the apply there: "kn-nginx would
  not start with its new settings", with the part's own words, and every service runs as
  before. Until now an nginx that refused its config was found when it did not start again,
  with every site of the machine gone. Not asked when the image is not on the machine yet or
  when nothing of that container changes (no cost for an apply that leaves it alone); a
  question that fails by itself (podman, time) is a warning. Podman only.
  `KS_NO_PREFLIGHT=1` leaves the questions out.

## 0.9.39 — no false alarm from a unit that names no script

- 0.9.38's look for a unit's own files failed in a subshell for every unit that names no script
  under `kiwi/`, and the role's error trap printed "the role stopped … in ks_unit_claims" for
  each. The role went on and ended well, and the units were judged right, but the lines read
  like a failed apply (seen on a master with eight such units, 27 Nov 2026).

## 0.9.38 — a part's script runs again when its own files changed

- 0.9.37 started all of the stack's units again for any change in the stack. A setting of one
  part then restarted a gateway's routes too. A unit now starts again when a file of its own
  changed: the unit, a script it runs, a file beside the script of the same name
  (`cloud-accounts.sh` and `cloud-accounts.env`) or in a folder of that name (`backup/`). A
  changed file under `kiwi/` that no unit claims starts them all, to be sure, as does a start
  from nothing or an apply that ended before its units ran; a unit that is not fine starts
  alone. A restarted container is no reason.
  Tried on a gateway with the accounts: a vault's setting restarted the vault's container and
  left four units; the accounts' password length ran the accounts' script and left the other
  three.

## 0.9.37 — a quicker role

Measured on a machine with 34 containers, a gateway and 15 open ports (papaya, 27 Nov 2026): the
role of an apply that changes nothing went from 70 to 38 seconds.

- **The stack's units start again only when there is a reason**: something of the stack changed
  (a file, a quadlet, a unit), a container restarted, the stack started from nothing, or a unit
  is not fine. An apply that changed nothing restarted them all: 17 seconds there, a gateway's
  routes gone for a moment, and a backup started. A timer's service counts as fine while its
  timer runs.
- **The stack-only path runs the units too** when something changed. Until now it left them, and
  a setting that a part's own script applies (shared folders, a sign-in set-up) waited for the
  next full apply.
- **firewalld is asked once** which ports are open; only missing ones are added. Four questions
  a port took 12 seconds with 15 ports.
- **A file that is there already as it should be is left alone**: no rewrite, no sync, the same
  inode. A unit that did not change costs no reload of systemd (fifteen a run before).
- The stack's target was looked for among the quadlets and counted as changed at every apply.
- `KS_TIMES=1` (kiwi-server: `KIWI_APPLY_TIMES=1`): each step of the role with its time, and the
  names of the files that changed. Names only, never a value.

## 0.9.36 — the role's log is root's alone, and never a trace

- `/var/log/kiwi-server-role.log` was readable by every user of the machine. It is root's alone
  now (0600), set at every run.
- A role or stack script run under `bash -x` switches the trace off before its output goes into
  that log: the script carries the stack's files (keys, passwords) in its variables, and a trace
  would write them all there (27 Nov 2026, a timing trace on a test machine).

## 0.9.35 — a new name restarts nothing

- A new site on a machine gives every container one more name (an `AddHost` line in its
  quadlet), and until now every one of them restarted for it: adding a vault to a machine
  restarted the eleven containers of its Nextcloud (27 Nov 2026). A quadlet that changed in
  nothing but these lines no longer restarts its container: the names are written into the
  running container's hosts file, in place, and are there at once; names that went are taken
  out. Whatever else changed in a quadlet restarts as before. Names an apply did not get to hand
  over (it ended before) become a restart at the next one. Tried on a uCore machine: a third
  site added and taken away again, the proxy restarted, eleven containers kept running and
  resolved the name.

## 0.9.34 — an apply no longer cuts the containers' DNS

- On a Podman machine with firewalld, every apply reloaded firewalld to open the stack's ports.
  The reload dropped the stack network from the trusted sources (netavark adds it to the running
  configuration only, when a container starts), the containers could no longer ask their DNS, and
  two minutes later the reverse proxy answered 502 for every site until a restart. Seen on a
  machine without the gateway module, which already kept that source. Ports go into the permanent
  and the running configuration now, without a reload.
- The stack network is kept as a permanent trusted source, so a reload by anything else does no
  harm either; an apply puts it back on a machine a reload already hit.

## 0.9.33 — updates run again

- `kiwi-stack update` called the backup module's script without its `backup` verb, so the script
  printed its usage, the backup before the update counted as failed and nothing was updated on
  any machine with a backup module since 0.9.31. It asks for a backup now; tests/check.sh runs
  that call against a stand-in script.

## 0.9.32 — only the stack

- A role script run with `--stack-only` does only the stack's steps: the fleet's names in
  /etc/hosts, the stack's files and quadlets, a restart of what changed, the check that every
  container runs. kiwi-server sends it so when nothing else of the machine changed (a part's
  settings, the network's names): seconds instead of minutes. Without a stack on the machine yet,
  the whole role runs as before.

## 0.9.31 — a backup before an update

- `kiwi-stack update` (an apply with `--update`, and the weekly update) makes a backup first, on a
  machine that has the backup module. When the backup fails, nothing is updated.
  `KIWI_UPDATE_NO_BACKUP=1` leaves it out.

## 0.9.30 — the role script does not stay

- The role script (`/var/lib/kiwi-server/role.sh`) carries every secret of its machine. It removes
  itself once it has done its work: nothing reads it again (an apply sends a fresh copy, the version
  is in stack.env). One that failed stays, for the next boot's try; a copy run from elsewhere is left.

## 0.9.29 — parts that run by a permission

- `kiwi-stack lease [list|start|stop] [CONTAINER...]`: the containers of this machine's parts that
  have a standby (`STACK_LEASED`, kiwi-modules 0.116.0). They run only while the machine holds a
  permission for them; kiwi-server's `kiwi-lease` calls this.
- An apply leaves them to that permission: `verify` does not count them as down, a changed one is
  restarted only when it runs (`try-restart`), docker gets them made, and `kiwi-lease tick` runs at
  the end of the apply. The daily VPN restart restarts one only when it runs.

## 0.9.28 — a part this machine no longer runs stops

- **Fixed: a machine a part was switched away from kept running it after its apply**, now that it
  keeps the part ready (kiwi-server's pair): its containers moved from `KS_STACK_SERVICES` to
  `KS_STACK_READY`, which no apply stopped. The apply stops one that runs, before the standby's
  fetch writes under it.

## 0.9.27 — the proxy with the ready parts' sites

- `kiwi-stack ready start` puts the proxy's config with the sites of the parts kept ready in
  place (kiwi-modules' `nginx-ready.conf`, written over `nginx.conf` in place) and reloads it, so
  their names answer at once; a config nginx refuses is put back as it was.

## 0.9.26 — parts kept ready for another machine

- `KS_STACK_READY` (kiwi-modules 0.112.0): the containers of a part this machine keeps ready for
  another one. Their images are pulled with the others, docker makes their containers (profile
  `kiwi-ready`), podman has their quadlets without `[Install]`; nothing an apply or a restart does
  starts them. `kiwi-stack ready list|start|stop [CONTAINER...]`: kiwi-server's switch starts them.

## 0.9.25 — the time from the network

- A machine asks the time servers its stack names (`KS_STACK_NTP`: its site's Pi-hole, else the
  master's) first, the public pool behind them: a drop-in for timesyncd (which takes its
  fallbacks only when no server is named, so the pool is named after them), or `server … iburst
  prefer` lines at the top of chrony.conf between kiwi-server's markers. None named: the
  drop-in and the lines go again.
- The groups of the home network may always ask the time (udp 123), as they may always ask DNS.

## 0.9.24 — the host's second resolver answers every name

- While the stack runs, the host asks its own Pi-hole and, behind it, a public resolver: that
  one is Cloudflare's now (1.1.1.1, 1.0.0.1), not Quad9's, which leaves out names it holds to be
  malicious. What is blocked is what the network's blocklist says.

## 0.9.23 — a unit's state without its log

- `kiwi-stack status` (and so `kiwi-server status`) shows each host unit's state without its
  journal lines: a timer's last run (the ACME client's output) filled the status. A failed unit
  still shows its last 10 lines, which say why it failed.

## 0.9.22 — a quieter status

- `kiwi-stack status` (and so `kiwi-server status`) leaves out podman's
  `conmon … <nwarn>: Failed to open cgroups file` lines: conmon writes one for every exec into a
  container under systemd (a health check, a cron run), and in a unit's status they hid
  everything else. Nothing else is left out.

## 0.9.21 — only the container whose image changed

- **Fixed (0.9.20):** making room on a full disk compared the images' full IDs with the short
  ones `podman ps` shows, so every container of the stack counted as changed: on crumble all
  seven stopped, their images went and came back at the start (a minute without the master's
  VPN). Both are compared by their first 12 hex digits now: only a container whose image the
  stack no longer names goes. The check's fake podman shows IDs as podman does, and fails
  against 0.9.20.

## 0.9.20 — room for a changed image on a full disk

- An apply that changes a container's image (nginx:1 to nginx:1-alpine) pulled the new one while
  the container still held the old: on a master in RAM (crumble: 55 MB free of 913 MB) the pull
  failed and the apply stopped (safely: nothing had changed). With the disk 85 % full or more, a
  container of the stack whose image it no longer names stops (its unit first) and goes with its
  image before the pull; the units bring it back on the new one.
- tests/check.sh: two checks that could not fail (`! grep` does not stop a `set -e` script) fail
  now when they should.

## 0.9.19 — a tagged interface at boot

- `kiwi-vlans.service` runs before the network, when the card may still be down: a tagged
  interface cannot come up then ("Network is down"), and the unit failed although the kernel
  brought the interface up with its card a moment later. The script brings the card up first.
  Seen on a Debian test machine after a restart.

## 0.9.18 — tagged interfaces (VLANs)

- `kiwi-stack apply` makes the machine's tagged interfaces (`KS_STACK_VLANS`: "ID ADDRESS
  [CARD]", kiwi-modules 0.98.0, kiwi-server docs/design/lans.md step 2): `eth0.20` on the card
  named, or on the card of the default route, with its address and no default route
  (`vlan20` where the name would be too long). `kiwi-vlans.service` makes them again at boot,
  after their card and before the network and the containers. A VLAN that is gone or changed
  loses its interface first. Without VLANs the interface, `/etc/kiwi-server/vlans` and the unit
  are gone. A bundle from before has none and changes nothing.
- Proven in kiwi-server's `tests/drills/vlan-netns.py`: a switch with VLAN filtering, the node
  on a trunk, a device on an access port of VLAN 20 reaches it there, an untagged device with
  an address of VLAN 20 does not.

## 0.9.17 — the groups of the home network

- `kiwi-stack apply` keeps what each group of the home network may open on this machine
  (`KS_STACK_LAN_RULES`, kiwi-modules 0.96.0, kiwi-server docs/design/lans.md) in the nftables
  table `kiwi_lan`: per group all, nothing, or some ports; only what is addressed to this
  machine is looked at, before a published port's DNAT; DNS, DHCP and ping stay open, and
  answers to what the machine started come back. The rules are checked (`nft -c`) before they
  replace the old ones in one transaction, and `kiwi-lan.service` loads them at boot. Without
  groups the table is gone.

## 0.9.16 — an update with little room

- `kiwi-stack update` on a nearly full disk (75 % or more where the images are) takes one image at
  a time: it pulls it, restarts what runs it and drops the old copy before the next. `podman
  auto-update` pulls every new image first, and a master in RAM (crumble: 95 % with its own
  images) had no room for that.

## 0.9.15 — an apply asks only for what is missing

- An apply pulls only the images the machine does not have yet; newer ones come with the update
  (the weekly timer, `kiwi-stack update`, `kiwi-server apply --update`). A settings change on
  papaya asked 31 registries each time, and a registry out of reach (codeberg.org on medlar)
  cost three tries. With `auto_update: off` the apply still asks for every image, as it is the
  only way they change there.
- Packages that are installed already are not looked up again: no `apt-get update` at every
  apply.

## 0.9.14 — images nothing uses go when the disk runs full

- After an apply the stack drops the old copies of its images, and when the disk under them is
  75% full or more also every image that no container and no module of the stack uses. A master
  in RAM (913 MB for /var) had filled it to 95%, 145 MB of it images of modules it no longer ran.

## 0.9.13 — verify with a game server asleep

- 0.9.12's `verify` said every container ran, then failed: its last look (is a container
  reached on the stack's network) asked podman about the sleeping server, whose container does
  not exist while it sleeps, and under `set -e` that ended it. An apply then called the stack
  not up (medlar, 18 Nov 2026). A container asleep is left out of that look now; the test calls
  `verify` the way `kiwi-stack verify` runs it.

## 0.9.12 — asleep is not down

- `verify` and `status` count a service with a file in `/run/kiwi-stack/sleeping/` as asleep,
  not as down: a game server that the games module stopped while nobody plays on it, and
  starts again for the first player. One stopped without that file is still down.

## 0.9.11 — the owed restarts say nothing when none are owed

- 0.9.10's look for owed restarts read a file that is usually not there; under the role
  script's error trap that printed "the role stopped" although the apply went on, and the list
  of restarts could come out empty. It checks for the file first now; the checks run it under
  the same trap.

## 0.9.10 — a restart an apply owes is not forgotten

- What an apply changed and has not restarted yet is written down
  (`/etc/kiwi-server/restart-pending`) before the images are pulled, and only cleared once it
  restarted. An apply that ended at a pull (a master in memory out of room, 17 Nov 2026) had
  written its files; the next run found them the same, restarted nothing, and the old VPN
  server went on with the old settings.

## 0.9.9 — a power cut during an apply leaves whole files

- Each file an apply replaces is on the disk before it takes the old one's place, and the
  rename is too. A power cut in the middle of an apply leaves the old file or the new one,
  never an empty one (XFS, the root of Fedora CoreOS, keeps nothing back for a rename).
  0.9.7 had made sure of it at the end of an apply only.

## 0.9.8 — a removed service leaves no failed unit behind

- A service that no module runs any more is stopped and removed, as before; its failed
  state is cleared too. A service that ended with an error on its way out (seen with a
  Jabber server moved to another machine) stayed listed under the machine's failed units
  though nothing was wrong.

## 0.9.7 — what an apply wrote survives a power cut

- After the stack is written and started, and at the end of the role, the machine's
  files are forced to the disk. Before, a power cut in the minute after an apply could
  bring the stack's files back empty (seen with kiwi-server's control node, whose files
  were written the same way).

## 0.9.6 — the file in /run has a name of its own

- 0.9.5 wrote the running stack's DNS setting to `/run/systemd/resolved.conf.d/` under
  the name of the file in `/etc`, which hides it: the machine did not ask its Pi-hole at
  all. It is `91-kiwi-stack-dns.conf` now.

## 0.9.5 — a machine with its own Pi-hole has somebody to ask at boot

- The machine asks its own Pi-hole only while the stack runs (`/run/systemd/resolved.conf.d`,
  set by `kiwi-stack up`, taken away by `stop`). Set for good, it had nobody to ask at
  boot until the stack was up: the time service could not find its servers by name, and
  the stack, which waits for the clock, started 90 seconds late.
- The wait for the clock ends after 90 seconds without counting as a failed unit.
  `chrony-wait.service` ran into systemd's timeout at every boot of such a machine, and
  `status` showed "failed units: chrony-wait.service" on a machine that had no problem.

## 0.9.4 — systemd-networkd leaves the stack's routes and rules alone

- Where systemd-networkd runs the network (Armbian), it removed routes and routing rules
  it had not made whenever it set a card up anew. The stack's route to the mesh and the
  gateway's rule for LAN clients vanished with a new address or a link that came back,
  until the stack was restarted. `ManageForeignRoutes=no` and
  `ManageForeignRoutingPolicyRules=no` are set once.

## 0.9.3 — the cache script is put right before the first apt

- The script that sends apt to the LAN's cache is written before the first `apt-get` of
  a run, not after it: a machine with the older script could not get past its own apt
  to receive the new one.

## 0.9.2 — packages on an Armbian board behind the LAN's cache

- Only Debian's own sources go through the LAN's package cache. Every other source
  (Armbian's own, a vendor's) goes direct: the cache keeps Debian only and answered 403,
  so `apt-get update` failed and nothing could be installed on a board.

## 0.9.1 — what an Odroid met as the home's gateway

- `kiwi-stack address` said "not run by systemd-networkd" on a machine that is: the
  check piped into `grep -q`, and `pipefail` counted its early exit.
- Debian and Armbian with podman: `iptables` is installed when it is missing. The
  gateway's routing script needs it, and Armbian's image has nft only.
- `kiwi-stack verify` names a container whose address the machine routes somewhere else
  than to the stack's own network: a router that hands out a route for that address
  (seen: 172.128.0.4 via another gateway) leaves the container without a network, and
  nothing said why. A fixed address for the machine ends it.

## 0.9.0 — a board gets its fixed address

- `kiwi-stack address ADDRESS/PREFIX GATEWAY [DNS...]`: this machine's fixed address at
  home, where systemd-networkd runs the network (Armbian). A board starts from an image
  and asks the router; until now the address in the fleet file never reached it. The
  new address is checked (the card has it, the router is there, nobody else uses it);
  when it does not work, what the machine had before is back within a minute.
  `kiwi-stack address` alone says what the machine has. kiwi-server runs it after an
  apply.
- The dns module added to a machine whose stack already runs (podman): Pi-hole did not
  start, "address already in use", because podman's own resolver kept port 53 until
  its network was empty. The stack now stops once and starts from the beginning when
  the resolver's port is moved.

## 0.8.3 — system updates work behind the LAN's image cache

- A uCore machine that fetches its images through the LAN's cache never got a system
  update: the update checks the image's signature where it fetches it, the cache counted
  as a place without signatures ("A signature was required, but no signature exists"),
  and `rpm-ostreed-automatic.service` stayed failed. The cache is now named as a place
  that carries signatures (`/etc/containers/registries.d/50-kiwi-mirrors.yaml`).

## 0.8.2 — a setup right after a Debian install waits for apt

- A fresh Debian fetches its own package lists after its first boot and holds their lock.
  An apply started in that minute stopped at `apt-get update`. It waits for the lock now.

## 0.8.1 — a docs/ folder, and a short README

- `docs/`: install and supported systems, every command, what an apply does, the files and
  variables, development. kiwi-network.eu shows these pages from the next release on.
- The README is the short front page now; it had not named `backup`, `snapshots` and
  `restore`.

## 0.8.0 — a replaced seed is taken when the bundle says so

- A bundle from another seed than the running stack's is still refused, unless it names the
  running one as the seed it replaced (`KS_SEED_FROM`, kiwi-modules 0.30.1): kiwi-server's
  `rotate seed` replaces the secrets that containers read at every start, and those
  containers restart.

## 0.7.1 — minimal Debian and Armbian

- nftables comes with podman: netavark needs `nft`, which a minimal Debian (a cloud image,
  Armbian minimal) does not have. Found on an arm64 node.
- Docker CE from Docker's Ubuntu repository on Ubuntu and Ubuntu-based Armbian.

## 0.7.0 — the LAN's cache first

- `KS_ROLE_REGISTRY_MIRRORS` (registry → mirror) becomes podman's
  `registries.conf.d/50-kiwi-mirrors.conf`: the mirror first, the registry itself when it does
  not answer. `KS_ROLE_APT_PROXY` becomes apt's `Proxy-Auto-Detect` script on Debian: the
  proxy while it answers, else direct. Both go away again when the settings are empty.

## 0.6.2 — verify waits for the containers that follow

- `kiwi-stack verify` asks again for a minute before it calls a container down: the containers
  sharing a restarted container's network follow it a few seconds later, and an apply that
  restarted the WireGuard server failed its check although everything came up.

## 0.6.1 — an apply leaves a data directory's owner alone

- An apply set every existing data directory to the stack user, also one its container owns
  as another (Tang runs as 999). Every container restarted at every apply then and put its
  owner back; since 0.6.0 restarts only what changed, Tang could not read its keys after an
  apply and answered 500. Only a directory owned by root is changed now.
- An image that cannot be pulled, its registry down, no longer stops an apply when the
  machine has a copy of it: it warns and goes on.

## 0.6.0 — an apply restarts only what changed

- On a running podman stack an apply restarts only the containers whose quadlet changed, or
  a file they mount or read (`Volume=`, `EnvironmentFile=`), and starts what is new; the rest
  goes on serving. It restarted every container before (problem 55), and on a master that
  dropped every VPN client. A container in another's network follows it by its binding. The
  first apply, a stopped stack and a recreated network still start everything.
- `kiwi-stack up`: start what is not running, without touching what is or the host units.

## 0.5.0 — what a module leaves behind goes with it

- An apply removes the files a module rendered once it has left the stack, as it already did
  with its host units. A backup script left behind still looked like a configured backup to
  `kiwi-server status`, which would have called it late after a day and a half. The list is
  kept in stack.env from this release on; what earlier ones left stays.

## 0.4.0 — docker goes when the stack has left it

- On a podman machine an apply switches off a Docker daemon that runs nothing, and warns if it
  does run something. Docker sets iptables' FORWARD policy to DROP at every start, which kept
  the machine's published ports from the network after a reboot while every container looked
  healthy: found on a node that had tried `runtime: docker` and gone back, when another
  machine's nightly backup could no longer reach it.

## 0.3.0 — backups have a verb

- `kiwi-stack backup`, `snapshots` and `restore MODULE...` run the script the backup
  module of kiwi-modules puts on the machine, and say so on a machine without it.

## 0.2.4 — behind chrony, wait with chrony

- A stack with a VPN client uses `chrony-wait.service` where chronyd runs.
  `systemd-time-wait-sync` only wakes when the clock is stepped or timesyncd says
  so, and chrony trims a clock that is already close, so on uCore it sat out its
  whole 90 seconds at every boot and failed (kiwi-server problem 62). Measured on
  a mini PC: 94 seconds of userspace boot before, 25 after, and the stack still
  starts after the clock is good.

## 0.2.3 — a VPN client waits for the clock at boot

- `kiwi-stack.service` starts after `time-sync.target`, and a stack with a VPN
  client enables `systemd-time-wait-sync`, bounded at 90 seconds so a machine
  without NTP still comes up. WireGuard ignores a handshake older than the
  newest it has seen from that peer: a machine that booted with its clock
  ahead and opened its tunnel before NTP stepped the clock back was shut out
  of the mesh, in silence, until real time caught up (kiwi-server problem 60).

## 0.2.2 — bridged traffic tracked on every podman host with a mesh

- `ks_firewall_trust_mesh` loads `br_netfilter` and sets
  `bridge-nf-call-iptables` on every podman host that routes a mesh through
  the stack, not only where firewalld runs: netavark's own forward chain
  drops the untracked reply of a DNAT'd mesh connection as invalid (seen on a
  Debian node without any firewall; kiwi-server 2.7.1, problem 57).

## 0.2.1 — the mesh trusted on a firewalld host

- `ks_firewall_trust_mesh`: with firewalld active and a mesh routed through
  the stack, `br_netfilter` is loaded, `bridge-nf-call-iptables` set and
  persisted, and the mesh subnet added to the trusted zone — a mesh client's
  DNAT'd connection to a service answered through the host, whose conntrack
  saw only the reply (kiwi-server 2.7.1, problem 57, found with the first
  device).

## 0.2.0 — what the first hardware round found

`lib.sh` and the command as kiwi-server 2.7.0 embeds them. Found on
30 October 2026 on the first master and the first gateway+cloud node:

- **The first boot waits for name resolution** (two minutes at most) before
  its first apt or pull: `network-online.target` is satisfied before the
  resolver is, and apt had failed with "Temporary failure resolving".
- **The first podman apply on a fresh machine no longer fails** in the
  quadlet cleanup (a grep over empty globs exited 2 under `pipefail`);
  `role.failed` names the function the failing command sat in.
- **A changed `.network` quadlet gets its network recreated**: the apply
  stops the stack, removes the podman network and stops the quadlet's
  oneshot unit, which stays "active (exited)" and would not run again.
- **podman's own resolver moves off port 53** (`dns_bind_port` in
  `containers.conf.d`) when the stack runs one, so Pi-hole may publish it.

## 0.1.0 — the machine side carved out of kiwi-server

The `kiwi-stack` command and `lib.sh` as kiwi-server 2.6.0 embeds them,
unchanged, with `kiwi-stack apply DIR` for a bundle rendered by kiwi-modules,
an installer, and the contracts (stack.sh variables, stack.env keys, the
kiwi-stack.service unit, the quadlet marker) written down in the README.
Nothing here has run on hardware yet.
