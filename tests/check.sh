#!/usr/bin/env bash
# What can be checked without a machine: the scripts parse and shellcheck,
# the CLI's argument handling, the library's pure functions.
set -euo pipefail
cd "$(dirname "$0")/.."
shellcheck -S warning kiwi-stack install.sh tests/check.sh tests/lan-netns.sh tests/timer-systemd.sh tests/docker-only-changed.sh tests/bridge-ipv6.sh tests/images.sh tests/pull-power.sh
shellcheck -S warning -s bash lib.sh
bash -n kiwi-stack lib.sh install.sh
shellcheck -S warning tests/ra-netns.sh tests/inner-netns.sh

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# A missing stand-in, also in a child of timeout, must never reach the machine's containers.
mkdir "$tmp/bin"
for tool in podman docker systemctl systemd-run; do
    # (info: where the images are, asked after a pull through timeout. network ls: which networks are there, asked once held restarts are
    # through. No answer is allowed for)
    printf '#!/bin/sh\ncase "$1 $2" in "info "*|"network ls") exit 1 ;; esac\necho "$0 $*" >> "%s"\nexit 127\n' "$tmp/unexpected" > "$tmp/bin/$tool"
    chmod +x "$tmp/bin/$tool"
done
export PATH="$tmp/bin:$PATH"
export KS_PULLS=$tmp/image-pulls KS_PULLS_SAID=$tmp/said/images-said       # (never the machine's own: tests/pull-power.sh)
export KS_INNER_FILE=$tmp/inner.nft          # (never the machine's own)
(cd tests && python3 -m unittest test_stack test_ufw test_usage test_go_back test_volumes)
export KS_STARTS_LOCK=$tmp/starts.lock       # (never the machine's own, which only root may write)
# what looks at the disks and at what needs one, for each script below that starts or looks at the stack; no disk in the way there
export KS_DISKS_SH=$tmp/disks.sh KS_FSTAB=$tmp/fstab-none
sed -n "$(printf '/^%s() {/p;' plain_path table_path no_links disks_away disk_gone compose_needs same_folder; printf '/^%s() {/,/^}/p;' disks_look real_folder disk_missing wait_for_disks \
    mount_late with_what_needs off_disk there_now mounted_in disk_of wait_for_stack_disks down_for_disk compose_look)" kiwi-stack > "$KS_DISKS_SH"

# apply without a directory: usage, exit 1
if KIWI_STACK_LIB=$PWD/lib.sh ./kiwi-stack apply 2>"$tmp/err"; then echo "apply without DIR must fail"; exit 1; fi
grep -q 'usage: kiwi-stack apply DIR' "$tmp/err"
# a directory that is not a bundle: a message naming stack.sh (as root), or the root check first
mkdir -p "$tmp/nobundle"
if KIWI_STACK_LIB=$PWD/lib.sh ./kiwi-stack apply "$tmp/nobundle" 2>"$tmp/err"; then echo "apply on a non-bundle must fail"; exit 1; fi
grep -Eq 'must run as root|not a stack bundle' "$tmp/err"
# a bundle that sets something this kiwi-stack does not know is refused by name; what it knows, and what is only said, passes
known() { ( . ./lib.sh; ks_die() { echo "$*"; exit 1; }; ks_bundle_known "$tmp/stack.sh" ); }
printf '%s\n' "KS_VERSION='kiwi-modules 9'" "KS_ROLE_PRESET='x'" "KS_STACK_DIR='/x'" 'KS_STACK_UNITS=(a b)' "KS_STACK_RUNTIME='podman'" > "$tmp/stack.sh"
known > "$tmp/err" || { echo "a bundle of today is refused: $(cat "$tmp/err")"; exit 1; }
printf '%s\n' "KS_STACK_TELEPORT='yes'" 'KS_STACK_WARP=(1 2)' >> "$tmp/stack.sh"
if known > "$tmp/err"; then echo "a bundle with a setting nobody here knows must be refused"; exit 1; fi
grep -q 'it sets KS_STACK_TELEPORT KS_STACK_WARP, which' "$tmp/err" || { cat "$tmp/err"; exit 1; }
# any other verb without a stack on this machine: says so, exit 1
if [[ ! -f /etc/kiwi-server/stack.env ]]; then
    if ./kiwi-stack status 2>"$tmp/err"; then echo "status without a stack must fail"; exit 1; fi
    grep -q 'no stack on this machine yet' "$tmp/err"
fi
# the library loads and its pure helpers work
bash -c '
set -euo pipefail
. ./lib.sh
[[ $(ks_detect_os) =~ ^(debian|ostree|other)$ ]]
KS_BUNDLE_DIR=/b
[[ $(ks_bundle_path stack/x/y) == /b/x/y ]]
[[ $(ks_bundle_path unit/a.service) == /b/host-units/a.service ]]
[[ $(ks_bundle_path quadlet/a.container) == /b/quadlets/a.container ]]
[[ $(ks_bundle_path ca_cert) == /b/kiwi/ca/kiwiCA.crt ]]
[[ $(ks_bundle_path kiwi-stack) == /usr/local/bin/kiwi-stack ]]
'
# a replaced file is whole: the new content, its mode, nothing left behind
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/rep; mkdir -p "$d"; echo old > "$d/f"
echo new | ks_write "$d/f" 0640 "$(id -u):$(id -g)"
[[ $(cat "$d/f") == new && $(stat -c %a "$d/f") == 640 && $(ls -A "$d") == f ]]
printf x > "$d/t"; ks_replace "$d/t" "$d/f"; [[ $(cat "$d/f") == x && ! -e $d/t ]]
'
# what becomes a file lies hidden beside it: whoever watches the folder (dnsmasq: a hostsdir) reads whole files only, and
# loses nothing when it goes. (From 0.9.66 on every apply also put each names file in its place once more, for a Pi-hole
# that had lost names before that release: nothing loses any now, and an apply that changes nothing writes none of them.)
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/hosts/kn-pihole/names; mkdir -p "$d"; me=$(id -u):$(id -g); KS_STACK_DIR=$KS_TMP/hosts
ks_put() { ls -A "$d" >> "$KS_TMP/hosts/seen"; mv -f "$1" "$2"; }
echo "10.0.0.1 a.home" | ks_write "$d/kiwi.hosts" 0644 "$me"
declare -A KS_FILES=([stack/x]="$(printf y | base64)"); ks_file stack/x "$d/x" 0600 "$me"
[[ $(grep -vc "^\." "$KS_TMP/hosts/seen" || true) == 1 ]]       # (kiwi.hosts, there when x came)
[[ $(ls -A "$d" | grep -c "^\." || true) == 0 ]]
'
if grep -q "ks_names_again" lib.sh; then echo "an apply must not put the names files in their place again when nothing changed"; exit 1; fi
# an embedded file that is empty is written; one that nobody provided stops the role
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
declare -A KS_FILES=([stack/a/htpasswd]="" [stack/b]="$(printf hello | base64)"); me=$(id -u):$(id -g)
ks_file stack/a/htpasswd "$KS_TMP/ef/htpasswd" 0600 "$me"; [[ -f $KS_TMP/ef/htpasswd && ! -s $KS_TMP/ef/htpasswd ]]
ks_file stack/b "$KS_TMP/ef/b" 0600 "$me"; [[ $(cat "$KS_TMP/ef/b") == hello ]]
if (ks_file stack/c "$KS_TMP/ef/c" 0600 "$me") 2>"$KS_TMP/ef/err"; then exit 1; fi; grep -q "no file for .stack/c." "$KS_TMP/ef/err"
'
# the role log keeps its last KS_LOG_KEEP lines once it passes 5 MB, root's alone (it grew for ever: the research of
# 13 Dec 2026); a small one is left as it is
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
KS_LOG=$KS_TMP/role.log; KS_LOG_KEEP=100
seq 1 50 > "$KS_LOG"; ks_log_open; [[ $(wc -l < "$KS_LOG") == 50 ]]
(yes "a line of the role log, long enough to fill five megabytes soon" || true) | head -n 90000 > "$KS_LOG"; echo last >> "$KS_LOG"
ks_log_open
[[ $(wc -l < "$KS_LOG") == 100 && $(tail -n 1 "$KS_LOG") == last && $(stat -c %a "$KS_LOG") == 600 && ! -e $KS_LOG.tmp ]]
'
# every machine keeps its time: a service that runs stays as it is; one that is off goes on; a masked one stays off; a
# Debian without any gets one, waits for the right time, and an apt that fails does not end the role
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
T=$KS_TMP/time; mkdir -p "$T"; KS_TIME_WAIT=2
systemctl() {       # $T/have, $T/on, $T/masked: the units, one a line
    local v=$1 u="${*: -1}"; echo "$*" >> "$T/log"
    case $v in
        is-active) grep -qx "$u" "$T/on" ;;
        is-enabled) if grep -qx "$u" "$T/masked"; then echo masked; return 1; fi; grep -qx "$u" "$T/on" ;;
        cat) grep -qx "$u" "$T/have" ;;
        enable) ;;
        start) echo "$u" >> "$T/on" ;;
    esac
}
timedatectl() { cat "$T/synced"; }
sleep() { echo yes > "$T/synced"; }
ks_is_debian() { grep -qx debian "$T/os"; }
ks_apt() { echo "apt $*" >> "$T/log"; [[ ! -e $T/noapt ]] || ks_die "no Internet"; echo "$1.service" >> "$T/have"; }
new() { : > "$T/have"; : > "$T/on"; : > "$T/masked"; : > "$T/log"; echo debian > "$T/os"; echo no > "$T/synced"; rm -f "$T/noapt"; }
new; echo chronyd.service > "$T/on"; [[ -z $(ks_time_service) ]]; [[ $(grep -c "^apt\|^start" "$T/log" || true) == 0 ]]
new; echo systemd-timesyncd.service > "$T/have"; ks_time_service | grep -q "was off: on from now on"; grep -qx systemd-timesyncd.service "$T/on"
new; echo systemd-timesyncd.service | tee "$T/have" > "$T/masked"; ks_time_service | grep -q "masked on this machine: left as it is"; [[ ! -s $T/on ]]
new; ks_time_service > "$T/said"; grep -qx "apt systemd-timesyncd" "$T/log"; grep -qx systemd-timesyncd.service "$T/on"; [[ $(cat "$T/synced") == yes ]]
new; touch "$T/noapt"; ks_time_service > "$T/said" 2>&1; grep -q "could not be installed" "$T/said"
new; echo ostree > "$T/os"; ks_time_service 2>&1 | grep -q "nothing on this machine keeps its clock right"; [[ $(grep -c "^apt" "$T/log" || true) == 0 ]]
# a Debian that no time server of the network is above (a master): chrony takes timesyncd'"'"'s place, for NTS; others keep it
new; echo systemd-timesyncd.service | tee "$T/have" > "$T/on"; KS_STACK_NTP=(); ks_time_service | grep -q "chrony instead of systemd-timesyncd"
grep -qx "apt chrony" "$T/log"; grep -qx chrony.service "$T/on"
new; echo systemd-timesyncd.service | tee "$T/have" > "$T/on"; KS_STACK_NTP=(10.8.0.1); [[ -z $(ks_time_service) ]]; ! grep -q "^apt" "$T/log"
new; echo systemd-timesyncd.service | tee "$T/have" > "$T/on"; touch "$T/noapt"; KS_STACK_NTP=(); ks_time_service 2>&1 | grep -q "keeps the clock, without NTS"
new; echo systemd-timesyncd.service > "$T/have"; KS_STACK_NTP=(); ks_time_service | grep -q "was off: on from now on"; ! grep -q "^apt" "$T/log"
new; echo ostree > "$T/os"; echo systemd-timesyncd.service | tee "$T/have" > "$T/on"; KS_STACK_NTP=(); [[ -z $(ks_time_service) ]]
# chrony on Debian keeps its file in a folder: the network'"'"'s time servers go into that one
new; echo chrony.service | tee "$T/have" > "$T/on"; KS_CHRONY_CONF=$T/none KS_CHRONY_CONF_DEBIAN=$T/chrony.conf KS_STACK_NTP=(10.8.0.1)
echo "pool 2.debian.pool.ntp.org iburst" > "$T/chrony.conf"; ks_time_servers | grep -q "asks 10.8.0.1 first (chrony)"
grep -qx "server 10.8.0.1 iburst prefer" "$T/chrony.conf"; grep -q "^pool 2.debian" "$T/chrony.conf"; grep -qx "restart chrony.service" "$T/log"
# no time server of the network above it (a master): servers that prove who they are first; the pool stays; nothing twice
: > "$T/log"; KS_STACK_NTP=(); ks_time_servers | grep -q "asks ptbtime1.ptb.de ptbtime2.ptb.de nts.netnod.se first, which prove who they are (NTS)"
[[ $(grep -c " iburst nts$" "$T/chrony.conf") == 3 ]]; ! grep -q "10.8.0.1" "$T/chrony.conf"; grep -q "^pool 2.debian" "$T/chrony.conf"
grep -qx "restart chrony.service" "$T/log"; : > "$T/log"; [[ -z $(ks_time_servers) ]]; ! grep -q restart "$T/log"
'
# the mesh app on Debian: `wg` and `nft` are installed where they are missing, and a machine without the Internet goes on
KS_TMP=$tmp bash -c '
set -euo pipefail
source ./lib.sh; T=$(mktemp -d "$KS_TMP/tools.XXXXXX"); os=debian; got=0
ks_is_debian() { [[ $os == debian ]]; }; ks_warn() { echo "warn: $*"; }
command() { if [[ $1 == -v ]]; then [[ " $has " == *" $2 "* ]]; else builtin command "$@"; fi; }
ks_apt() { echo "apt $*" >> "$T/log"; return "$got"; }
said() { : > "$T/log"; ks_app_tools; cat "$T/log"; }
KS_STACK_MODULES=(mesh dns); has=""; [[ $(said) == "apt wireguard-tools"$'"'"'\n'"'"'"apt nftables" ]]
has="wg nft"; [[ -z $(said) ]]
has=nft; os=ostree; [[ -z $(said) ]]
os=debian; KS_STACK_MODULES=(vpn-client dns); has=""; [[ -z $(said) ]]
KS_STACK_MODULES=(mesh); has=nft; got=1; [[ $(said) == *"warn: wireguard-tools could not be installed"* ]]
'
# a machine that had podman before: what podman only recommends is installed there too, aardvark-dns (the containers' DNS) as
# catatonit; where it cannot be, one sentence says so and the apply goes on
KS_TMP=$tmp bash -c '
set -euo pipefail
source ./lib.sh; T=$(mktemp -d "$KS_TMP/podman.XXXXXX"); H=$T/helpers; mkdir "$H"; KS_PODMAN_HELPERS=("$T/none" "$H")
KS_CONTAINERS_DIR=$T/etc         # (never the settings of the machine this runs on)
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
command() { return 0; }; ls() { return 0; }; install() { :; }; ks_enable() { :; }; ks_warn() { echo "warn: $*"; }
podman() { [[ $1 != --version ]] || echo "podman version 5.4.2"; }
ks_apt() { echo "apt $*" >> "$T/log"; [[ -e $T/noapt ]] && ks_die "no Internet"; [[ $1 != aardvark-dns ]] || { : > "$H/$1"; chmod +x "$H/$1"; }; }
said() { : > "$T/log"; ks_ensure_podman 2>/dev/null; cat "$T/log"; }
KS_OS=debian; [[ $(said) == "apt aardvark-dns" ]] || { echo "podman without aardvark-dns: it is not installed"; exit 1; }
[[ -z $(said) ]] || { echo "aardvark-dns is there: nothing to install"; exit 1; }
chmod -x "$H/aardvark-dns"; [[ $(said) == "apt aardvark-dns" ]] || { echo "an aardvark-dns that cannot run counts as there"; exit 1; }
rm "$H/aardvark-dns"; touch "$T/noapt"; [[ $(said) == "warn: containers have no DNS on this machine: "*"apt aardvark-dns" ]] || { said; exit 1; }
ks_ensure_podman >/dev/null 2>&1          # (plainly: the error trap counts)
KS_OS=ostree; ks_ensure_podman >/dev/null 2>&1; [[ $(said) == "warn: containers have no DNS on this machine: podman"*"Install the package aardvark-dns, then apply again" ]] || { said; exit 1; }
'
# container storage that cannot be written (a storage.conf from before that points at a disk no longer there): the apply stops
# before anything is pulled, with the file and the place in one sentence. Only then: a podman that works otherwise, an error
# about another place and a folder to unpack in that is away are said, and the apply goes on
KS_TMP=$tmp bash -c '
set -euo pipefail
export KS_CONTAINERS_DIR=$KS_TMP/etc-containers; source ./lib.sh; C=$KS_CONTAINERS_DIR; mkdir -p "$C/containers.conf.d" "$KS_TMP/unpack"
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
sleep() { :; }; broken=""; ps=1; after=""
podman() {
    if [[ $1 == ps ]]; then echo x >> "$KS_TMP/ps"; return "$ps"; fi
    [[ -n $broken ]] || return 0
    printf "%s\n" "level=warning msg=another" "Error: $broken" >&2; [[ -z $after ]] || printf "%s\n\n" "$after" >&2; return 125
}
says() {    # (one that goes on is called plainly: left of || the error trap would not count)
    local out rc=0
    if [[ $1 == 0 ]]; then out=$(ks_podman_storage 2>&1); else out=$(ks_podman_storage 2>&1) || rc=$?; fi
    [[ $rc == "$1" && $out == $2 ]] || { echo "podman storage, expected $1 $2: exit $rc: $out"; exit 1; }
}
stops="error: podman cannot use its container storage: $C/storage.conf puts it at"; goes="warning: podman info does not work on this machine:"
says 0 ""
broken="mkdir /srv/disk: read-only file system"; says 0 "$goes mkdir /srv/disk: read-only file system"          # no storage.conf
printf "[storage]\n# graphroot = \"/other\"\n  graphroot = \"/srv/disk/containers/root\"\n" > "$C/storage.conf"
broken="creating runtime static files directory \"/srv/disk/containers/root/libpod\": mkdir /srv/disk/containers: operation not permitted"
says 1 "$stops /srv/disk/containers/root (creating*operation not permitted). Correct graphroot*"
after="level=warning msg=later"; says 1 "$stops /srv/disk/containers/root (creating*"; after=""
: > "$KS_TMP/ps"; broken="mkdir /srv/disk/containers: read-only file system"; says 1 "$stops /srv/disk/containers/root (mkdir*"
[[ $(wc -l < "$KS_TMP/ps") == 3 ]]
ps=0; says 0 "$goes mkdir /srv/disk/containers*"; ps=1            # podman works otherwise: the apply goes on
broken="something else"; says 0 "$goes something else"
printf "[storage]\ngraphroot = '\''/var/lib/containers/storage'\''\n" > "$C/storage.conf"
for broken in "mkdir /var/run/x: permission denied" "stat /var/tmp: no such file" "open /mnt/var: x" "open /var/lib/containers/storage2: x"; do says 0 "$goes $broken"; done
broken="mkdir /var/lib/containers/storage/overlay: permission denied"; says 1 "$stops /var/lib/containers/storage (mkdir*"
broken=""; says 0 ""
unpack="warning: podman cannot unpack new images: $C/containers.conf puts them at"
printf "[engine]\nimage_copy_tmp_dir = \"%s\"\n" "$KS_TMP/gone" > "$C/containers.conf"
says 0 "$unpack $KS_TMP/gone (image_copy_tmp_dir), which cannot be written.*"
F=$C/containers.conf.d
echo "image_copy_tmp_dir = \"\"" > "$F/50-x.conf"; says 0 ""                               # back to its own place
echo "image_copy_tmp_dir = '\''$KS_TMP/unpack'\''" > "$F/50-x.conf"; says 0 ""
[[ -z $(ls "$KS_TMP/unpack") ]]
echo "image_copy_tmp_dir = \"storage\"" > "$F/60-x.conf"; says 0 ""
rm "$F"/*; mkdir "$KS_TMP/slow"; printf "#!/bin/sh\nexec sleep 60\n" > "$KS_TMP/slow/mktemp"; chmod +x "$KS_TMP/slow/mktemp"; SECONDS=0
PATH="$KS_TMP/slow:$PATH" KS_TMP_LOOK=1 says 0 "$unpack*"; (( SECONDS < 20 )) || { echo "a dead disk holds the apply up"; exit 1; }
'
[[ $(sed -n "/^ks_ensure_podman() {/,/^}/p" lib.sh | grep -c "^    ks_podman_storage$") == 1 ]] || { echo "the container storage must be looked at before the first pull"; exit 1; }
# known noise in the log (the owner, 18 Dec 2026: "silence both, but make that visible"): silenced only while the program
# itself still says it, listed with its message and since when; once it no longer says it, the silence and the line go.
# What someone else silenced is left alone and not listed. Under the role's error trap, inherited by subshells
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
N=$KS_TMP/noise; mkdir -p "$N/plugins.d"; me=$(id -u):$(id -g)
trap "echo \"the error trap fired: \$BASH_COMMAND\" >&2; exit 1" ERR; set -E
KS_SILENCED=$N/silenced KS_GENERATORS_ETC=$N/generators KS_SSH_GENERATOR=$N/ssh-generator KS_SEDISPATCH_CONF=$N/plugins.d/sedispatch.conf
ks_write() { mkdir -p "$(dirname "$1")"; cat > "$1.tmp"; ks_put "$1.tmp" "$1" "${2:-0644}" "$me"; }    # (root'"'"'s on a machine)
auditctl() { echo "auditctl $*" >> "$N/log"; }
restorecon() { :; }
MASK=$N/generators/systemd-ssh-generator MSG="Failed to query local AF_VSOCK CID: Cannot assign requested address"
# the generator: three folders, systemd'"'"'s words on stderr (as systemd runs it, they go to the kernel log); $N/says: the message
printf "%s\n" "#!/bin/sh" "echo \"\$# \$SYSTEMD_LOG_TARGET \$SYSTEMD_LOG_LEVEL\" > $N/args" "mkdir -p \"\$1\" && touch \"\$1/sshd-unix-local.socket\"" \
    "[ -e $N/says ] || exit 0" "echo \"$MSG\" >&2" "echo \"Generator failed\" >&2" "exit 1" > "$N/ssh-generator"
chmod +x "$N/ssh-generator"
# it says it: masked, and listed with its message and today
touch "$N/says"; ks_silence > "$N/said"
[[ $(readlink "$MASK") == /dev/null && $(cat "$N/args") == "3 console info" ]]; grep -q "systemd-ssh-generator masked" "$N/said"
[[ $(grep -v "^#" "$N/silenced") == "systemd-ssh-generator $(date -u +%F) $MSG" ]]
# again: nothing said, the date it was first silenced stays
sed -i "s/ $(date -u +%F) / 2026-12-01 /" "$N/silenced"; [[ -z $(ks_silence) ]]
[[ $(grep -v "^#" "$N/silenced") == "systemd-ssh-generator 2026-12-01 $MSG" && $(readlink "$MASK") == /dev/null ]]
# fixed: it no longer says it. The mask goes, and the list with its only line
rm "$N/says"; ks_silence | grep -q "its mask is gone"; [[ ! -e $MASK && ! -L $MASK && ! -e $N/silenced ]]
[[ -z $(ks_silence) ]]
# the generator gone (another system), with a mask from before: the mask goes too
touch "$N/says"; ks_silence >/dev/null; mv "$N/ssh-generator" "$N/ssh-generator.away"; ks_silence >/dev/null; [[ ! -L $MASK && ! -e $N/silenced ]]
mv "$N/ssh-generator.away" "$N/ssh-generator"
# a mask someone else made: left alone, not listed, while it says it and once it does not
ln -s /dev/null "$MASK"; [[ -z $(ks_silence) && ! -e $N/silenced && -L $MASK ]]; rm "$N/says"; ks_silence >/dev/null; [[ -L $MASK ]]; rm "$MASK"
# setroubleshoot (uCore): its audit plugin off with its own switch, auditd told; the rest of the file as it was
printf "%s\n" "active = yes" "direction = out" "path = $N/sedispatch" "type = always" "format = string" > "$KS_SEDISPATCH_CONF"
chmod 0640 "$KS_SEDISPATCH_CONF"; printf "#!/bin/sh\n" > "$N/sedispatch"; chmod +x "$N/sedispatch"; : > "$N/log"
ks_silence | grep -q "setroubleshoot.s audit plugin (sedispatch) off"
[[ $(head -n 1 "$KS_SEDISPATCH_CONF") == "active = no" && $(sed -n 3p "$KS_SEDISPATCH_CONF") == "path = $N/sedispatch" ]]
[[ $(stat -c %a "$KS_SEDISPATCH_CONF") == 640 && $(cat "$N/log") == "auditctl --signal reload" ]]
grep -q "^setroubleshoot [0-9-]* SELinux is preventing ... (one analysis per denial; the denials stay in the audit log)$" "$N/silenced"
# again: nothing changes, auditd is not told again, the line stays
[[ -z $(ks_silence) && $(cat "$N/log") == "auditctl --signal reload" ]]; grep -q "^setroubleshoot " "$N/silenced"
# both at once: two lines
touch "$N/says"; ks_silence >/dev/null; [[ $(grep -vc "^#" "$N/silenced") == 2 ]]; rm "$N/says"; ks_silence >/dev/null
# setroubleshoot removed: the file it left (switched off by us) goes, and its line
rm "$N/sedispatch"; ks_silence | grep -q "setroubleshoot is gone"; [[ ! -e $KS_SEDISPATCH_CONF && ! -e $N/silenced ]]
# switched off by someone else: left alone, not listed; no setroubleshoot at all: nothing
printf "%s\n" "active = no" "path = $N/sedispatch" > "$KS_SEDISPATCH_CONF"; printf "#!/bin/sh\n" > "$N/sedispatch"; chmod +x "$N/sedispatch"
[[ -z $(ks_silence) && ! -e $N/silenced && $(head -n 1 "$KS_SEDISPATCH_CONF") == "active = no" ]]
rm "$KS_SEDISPATCH_CONF"; [[ -z $(ks_silence) && ! -e $N/silenced ]]
'
# a rendered file whose module left goes; a kept one, data and a moved stack stay
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
ks_say() { :; }
d=$KS_TMP/stack; mkdir -p "$d/kiwi" "$d/kn-vault"
touch "$d/kiwi/backup.sh" "$d/kiwi/gw.sh" "$d/kn-vault/data.db" "$d/kn-vault/config.hcl"
KS_STACK_ENV=$KS_TMP/stack.env
printf "STACK_DIR=%s\nSTACK_FILES=\"kiwi/backup.sh kiwi/gw.sh kn-vault/config.hcl ../etc/passwd\"\n" "$d" > "$KS_STACK_ENV"
KS_STACK_FILES=("kiwi/gw.sh:0755")
ks_stack_drop_files "$KS_TMP/elsewhere"
[[ -f $d/kiwi/backup.sh ]]
ks_stack_drop_files "$d"
[[ ! -e $d/kiwi/backup.sh && ! -e $d/kn-vault/config.hcl ]]
[[ -f $d/kiwi/gw.sh && -f $d/kn-vault/data.db ]]
'
# a unit whose module left is stopped while its script is still there: what the script does at the stop (the rules of a gateway,
# of apps through the VPN) was left undone, the unit failed with "No such file" (a lab VM, 22 Dec 2026)
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
ks_say() { :; }; ks_reload() { :; }
d=$KS_TMP/leaves; mkdir -p "$d/stack/kiwi" "$d/units"
echo "echo gone >> $d/said" > "$d/stack/kiwi/gw.sh"
echo "ExecStopPost=/usr/bin/env bash $d/stack/kiwi/gw.sh stop" > "$d/units/kn-gateway.service"
KS_STACK_ENV=$d/stack.env KS_SYSTEMD_DIR=$d/units KS_STACK_FILES=() KS_STACK_UNITS=()
printf "STACK_DIR=%s\nSTACK_FILES=\"kiwi/gw.sh\"\nSTACK_UNITS=\"kn-gateway.service\"\n" "$d/stack" > "$KS_STACK_ENV"
systemctl() { [[ $1 != is-active ]] || return $stopped; [[ -f $d/stack/kiwi/gw.sh ]] && echo "$*" >> "$d/said"; }
cp -r "$d/stack" "$d/units" "$d/said" "$KS_TMP/" 2>/dev/null || true
stopped=0 ks_stack_drop_old "$d/stack"
[[ $(cat "$d/said") == "disable --now kn-gateway.service" ]]
[[ ! -e $d/stack/kiwi/gw.sh && ! -e $d/units/kn-gateway.service ]]
# the same when it had been stopped with the stack: systemd does not run its ExecStopPost again
rm "$d/said"; mkdir -p "$d/stack/kiwi"; cp "$KS_TMP/stack/kiwi/gw.sh" "$d/stack/kiwi/"; cp "$KS_TMP/units/kn-gateway.service" "$d/units/"
stopped=3 ks_stack_drop_old "$d/stack"
[[ $(tr "\n" " " < "$d/said") == "disable --now kn-gateway.service gone " ]]
# what a unit leaves on the machine at every stop goes with it, whether it ran or not, one line after the other; one that stays
# keeps it, and a line that fails or reads its input ends nothing
printf "[Service]\nExecStart=true\n[X-Kiwi]\nGone=cat; false\nGone=echo left >> %s\n" "$d/said" > "$d/units/kn-mesh.service"
cp "$d/units/kn-mesh.service" "$d/units/kn-stays.service"
printf "STACK_DIR=%s\nSTACK_UNITS=\"kn-mesh.service kn-stays.service\"\n" "$d/stack" > "$KS_STACK_ENV"
for stopped in 0 3; do
    : > "$d/said"; cp "$d/units/kn-stays.service" "$d/units/kn-mesh.service"
    KS_STACK_UNITS=(kn-stays.service); ks_stack_drop_units
    [[ $(tr "\n" " " < "$d/said") == "left " && ! -e $d/units/kn-mesh.service && -e $d/units/kn-stays.service ]]
done
'
# a running stack restarts what changed: a quadlet, a mounted file, a file under a mounted dir, an env file
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/changed; q=$d/quadlets; mkdir -p "$d/stack/kn-nginx" "$d/stack/kn-vault" "$d/stack/kiwi/env" "$q"
KS_STACK_DIR=$d/stack KS_QUADLET_DIR=$q
KS_STACK_SERVICES=(kn-nginx kn-vault kn-pihole kn-portainer)
KS_STACK_FILES=("kn-nginx/nginx.conf:0644" "kn-vault/config.hcl:0644" "kiwi/env/kn-pihole.env:0600")
KS_STACK_QUADLETS=(kn-nginx.container kn-vault.container kn-pihole.container kn-portainer.container)
for f in kn-nginx/nginx.conf kn-vault/config.hcl kiwi/env/kn-pihole.env; do echo old > "$d/stack/$f"; done
printf "Volume=%s:/etc/nginx/nginx.conf:ro,z\n" "$d/stack/kn-nginx/nginx.conf" > "$q/kn-nginx.container"
printf "Volume=%s:/data:z\n" "$d/stack/kn-vault" > "$q/kn-vault.container"
printf "EnvironmentFile=%s\n" "$d/stack/kiwi/env/kn-pihole.env" > "$q/kn-pihole.container"
printf "Image=portainer\n" > "$q/kn-portainer.container"
ks_stack_remember
ks_stack_compare
[[ -z $(ks_stack_changed_services) ]]                         # nothing written: nothing restarts
echo new > "$d/stack/kn-vault/config.hcl"                      # under a mounted directory
echo new > "$d/stack/kiwi/env/kn-pihole.env"                   # an env file
printf "Image=portainer\nEnvironment=TZ=UTC\n" > "$q/kn-portainer.container"     # a quadlet
ks_stack_compare
[[ $(ks_stack_changed_services | tr "\n" " ") == "kn-vault kn-pihole kn-portainer " ]]
# a run that ends before its restarts (an image did not pull): the next one still restarts them
KS_PENDING=$d/restart-pending
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
[[ -z $(ks_stack_restart_due) ]] || true                       # no file, nothing changed: quiet
ks_stack_note_pending
ks_stack_remember; ks_stack_compare                             # the next run: the files are the same now
[[ -z $(ks_stack_changed_services) ]]
[[ $(ks_stack_restart_due | tr "\n" " ") == "kn-pihole kn-portainer kn-vault " ]]
# a part taken off the machine since it was noted (its unit is gone): not restarted, not kept
echo kn-vpn-client >> "$KS_PENDING"
[[ $(ks_stack_restart_due | tr "\n" " ") == "kn-pihole kn-portainer kn-vault " ]]
ks_stack_note_pending
[[ $(tr "\n" " " < "$KS_PENDING") == "kn-pihole kn-portainer kn-vault " ]]
'
# after a restart of its own, a master's VPN server has lost the host's route of the mesh: it is set again
out=$(bash -c '
set -euo pipefail
. ./lib.sh
ip() { echo "ip $*"; }
KS_STACK_RUNTIME=podman KS_STACK_MESH_SUBNET=10.59.0.0/16 KS_STACK_MESH_VIA=172.64.0.3 ks_mesh_route_again
KS_STACK_RUNTIME=podman KS_STACK_MESH_SUBNET=10.59.0.0/16 KS_STACK_MESH_VIA= ks_mesh_route_again
KS_STACK_RUNTIME=docker KS_STACK_MESH_SUBNET=10.59.0.0/16 KS_STACK_MESH_VIA=172.64.0.3 ks_mesh_route_again
echo end')
[[ $out == "ip route replace 10.59.0.0/16 via 172.64.0.3"$'\n'"end" ]] || { echo "mesh route again: $out"; exit 1; }
# a file its part reads again by itself (a module's live output: the DNS names in dnsmasq's
# hostsdir) restarts nothing when it changes; another file in the same mounted folder still does
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/live; q=$d/quadlets; mkdir -p "$d/stack/kn-pihole/names" "$q"
KS_STACK_DIR=$d/stack KS_QUADLET_DIR=$q
KS_STACK_SERVICES=(kn-pihole)
KS_STACK_FILES=("kn-pihole/names/kiwi.hosts:0644" "kn-pihole/names/other:0644")
KS_STACK_LIVE=("kn-pihole/names/kiwi.hosts")
KS_STACK_QUADLETS=(kn-pihole.container)
for f in kn-pihole/names/kiwi.hosts kn-pihole/names/other; do echo old > "$d/stack/$f"; done
printf "Volume=%s:/etc/kiwi-names:ro,z\n" "$d/stack/kn-pihole/names" > "$q/kn-pihole.container"
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
ks_stack_remember
echo "10.9.0.7 new.home" > "$d/stack/kn-pihole/names/kiwi.hosts"
ks_stack_compare
[[ -z $(ks_stack_changed_services) ]]                         # a new name: Pi-hole goes on running
[[ ${KS_LIVE_CHANGED[*]##*/} == kiwi.hosts && -z ${KS_CHANGED[*]:-} ]]
echo new > "$d/stack/kn-pihole/names/other"
ks_stack_compare
[[ $(ks_stack_changed_services) == kn-pihole ]]
unset KS_STACK_LIVE                                           # the manifest of an older kiwi-server
ks_stack_remember; echo "10.9.0.8 new.home" > "$d/stack/kn-pihole/names/kiwi.hosts"; ks_stack_compare
[[ $(ks_stack_changed_services) == kn-pihole ]]
'
# a service asleep (a game server nobody plays on) is not down; a stopped one without the mark is
bash -c '
set -euo pipefail
eval "$(sed -n "/^# The health checks of the containers/,/^# (the end of the health part)/p" kiwi-stack)"
. "$KS_DISKS_SH"
eval "$(sed -n "/^compose_look() {/,/^}/p; /^verify() {/,/^}/p" kiwi-stack)"
eval "$(sed -n "/^misrouted() {/,/^}/p" kiwi-stack)"
podman() { if [[ $1 == container && ${5:-} == kn-up ]]; then echo "running|||a|1|"; else return 125; fi; }   # one asleep does not exist
ip() { :; }
systemctl() { [[ $2 == kn-up.service ]] && echo active || echo inactive; }
STACK_RUNTIME=podman STACK_SERVICES="kn-up kn-game-a" KS_VERIFY_TRIES=0 KS_SLEEPING='"$tmp"'/sleeping
mkdir -p "$KS_SLEEPING"
if verify 2>/dev/null; then echo "a stopped service without the mark must fail"; exit 1; fi
touch "$KS_SLEEPING/kn-game-a"
[[ $(verify) == "all kn-up, kn-game-a running, asleep until someone comes: kn-game-a" ]]
# a Tang server switched off on purpose is not down; another that stopped is
mkdir -p '"$tmp"'/rings; touch '"$tmp"'/rings/away; export KS_RINGS_STOPPED='"$tmp"'/rings
(STACK_SERVICES="kn-up kn-tang-away"; verify >/dev/null) || { echo "a Tang server switched off failed verify"; exit 1; }
[[ $(STACK_SERVICES="kn-up kn-tang-away"; verify) == "all kn-up running, switched off: kn-tang-away" ]] || { echo "a Tang server switched off is named among the running ones"; exit 1; }
if (STACK_SERVICES="kn-up kn-tang-home"; verify >/dev/null 2>&1); then echo "a Tang server that is down passed"; exit 1; fi
# as `kiwi-stack verify` runs it: set -e alive (inside `x || y` bash switches it off, and the bug hid)
set +e; (set -e; verify >/dev/null); rc=$?; set -e
(( rc == 0 )) || { echo "verify failed ($rc) with a container asleep (its inspect fails)"; exit 1; }
(
    STACK_RUNTIME=docker STACK_SERVICES="kn-up kn-game-a missing"
    docker() { [[ $1 == inspect && $4 != missing ]] || return 1; echo 172.18.0.4; }
    ip() { [[ $devname != gone ]] || return 1; echo "$4 dev $devname"; }
    for devname in br-123 docker0 lo gone; do [[ -z $(misrouted 2>&1) ]]; done
    devname=eth0
    [[ $(misrouted 2>&1) == *"kn-up"*"172.18.0.4 through eth0."* ]]
)
# a restore from the backup stops apps while an apply looks: looked at again when it is done, and then judged
(
    eval "$(sed -n "/^restoring() {/,/^}/p;/^restored_since() {/,/^}/p;/^verify_settled() {/,/^}/p" kiwi-stack)"
    T=$(mktemp -d); export KS_RESTORING=$T/restoring KS_RESTORE_POLL=0.1
    looks=$T/looks
    verify() { echo look >> "$looks"; (( $(wc -l < "$looks") > ${FAILS:-0} )); }
    tries() { rm -f "$looks" "$KS_RESTORING"*; "$@" 2>"$T/said"; rc=$?; n=$(wc -l < "$looks" 2>/dev/null || echo 0); }
    bad() { echo "verify with a restore: $1 (rc $rc, $n looks: $(cat "$T/said"))"; exit 1; }
    set +e
    tries verify_settled;                       (( rc == 0 && n == 1 )) || bad "nothing restored"
    FAILS=9 tries verify_settled;               (( rc == 1 && n == 1 )) || bad "a failure without a restore is one"
    # (its end a moment ahead: made before the look, it was the second before when the clock went on in between)
    during() { touch -d "+2 seconds" "$KS_RESTORING.ended"; verify_settled; }
    FAILS=1 tries during;                       (( rc == 0 && n == 2 )) || bad "one that ended meanwhile: looked at again"
    FAILS=9 tries during;                       (( rc == 1 && n == 2 )) || bad "still down after the restore: fails"
    running() { sleep 0.5 & echo $! > "$KS_RESTORING"; verify_settled; }
    tries running;                              (( rc == 0 && n == 1 )) || bad "one that runs is waited for"
    grep -q "being restored" "$T/said" || bad "says so"
    long() { sleep 5 & echo $! > "$KS_RESTORING"; KS_RESTORE_WAIT=0 verify_settled; }
    tries long;                                 (( rc == 0 && n == 0 )) || bad "a long one does not fail the apply"
    grep -q "still runs" "$T/said" || bad "a long one is named"
    dead() { sleep 0 & echo $! > "$KS_RESTORING"; wait $!; verify_settled; }
    FAILS=9 tries dead;                         (( rc == 1 && n == 1 )) || bad "a mark left behind is no restore"
) || exit 1
# one that runs but fails its own health check fails verify now (backlog 11), with what its check said last
podman() { case $4 in *Health.Log*) printf "%s\n" "\"ok\"" "\"curl: (7) refused\\n\"" "\"\"" ;; *) echo "running|unhealthy|0 0 0|a|1|" ;; esac; }
if said=$(verify 2>&1 >/dev/null); then echo "verify must fail on an unhealthy one"; exit 1; fi
[[ $said == "unhealthy: kn-up (its check: curl: (7) refused) — kiwi-stack logs kn-up" ]] || { echo "verify on an unhealthy one said: $said"; exit 1; }
# one its runtime cannot show (gone at the look) is not running, once its time is over (the review of #84)
sleep() { :; }; podman() { return 0; }
if said=$(verify 2>&1 >/dev/null); then echo "verify must fail on a container that is gone"; exit 1; fi
[[ $said == "not running: kn-up (gone)" ]] || { echo "verify on a gone one said: $said"; exit 1; }
# an apply, and one that was between two of its restarts when it began: named, and the apply goes on (the first-use walk
# of 15 December 2026: Nextcloud'"'"'s push service in a loop failed every apply of its machine, and kept every update away)
podman() { if [[ $1 == container && ${5:-} == kn-up ]]; then echo "running|||a|1|"; else return 125; fi; }
systemctl() { case $2 in kn-up.service) echo active ;; *) echo activating ;; esac; }
STACK_SERVICES="kn-up kn-loop"; export KS_VERIFY_SNAPSHOT='"$tmp"'/snap-loop KS_VERIFY_RESTARTED=""
printf "kn-up a running -\nkn-loop - restarting -\n" > "$KS_VERIFY_SNAPSHOT"
said=$(verify 2>&1) || { echo "one in a loop from before failed the apply: $said"; exit 1; }
[[ $said == "not running, from before this apply: kn-loop (activating)
the others are running" ]] || { echo "verify on a loop from before said: $said"; exit 1; }
printf "kn-up a running -\nkn-loop b running -\n" > "$KS_VERIFY_SNAPSHOT"
if said=$(verify 2>&1); then echo "one this apply brought down must fail it"; exit 1; fi
[[ $said == "not running: kn-loop (activating)" ]] || { echo "verify on one brought down said: $said"; exit 1; }
# a status looks once: nothing waited for
( sleep() { echo waited; }; KS_VERIFY_TRIES=4
  said=$(verify now 2>&1 || true); [[ $said != *waited* && $said == *"not running: kn-loop"* ]] || { echo "verify now said: $said"; exit 1; }
  said=$(verify 2>&1 || true); [[ $(grep -c waited <<<"$said") == 3 ]] || { echo "verify no longer asks again: $said"; exit 1; } ) || exit 1
'
bash tests/images.sh
bash tests/pull-power.sh
# a registry that does not answer: asked again, then postponed (exit 75, a mark); anything else still fails
bash -c '
set -euo pipefail
eval "$(sed -n "/^KS_UPDATE_WAITS=/,/^# one image at a time/p" kiwi-stack)"
KS_UPDATE_WAITS="0 0" POSTPONED='"$tmp"'/postponed; c='"$tmp"'/count; again='"$tmp"'/again
sleep() { :; }
systemd-run() { echo "$*" >> "$again"; }
stopped='"$tmp"'/stopped
unit=""
systemctl() { case $1 in list-units) echo "kiwi-stack-update-again-1700000000.timer loaded active waiting x" ;; stop) echo "$2" >> "$stopped" ;; cat) [[ -n $unit ]] ;; esac; }
away() { echo x >> "$c"; echo "Error: pinging container registry registry-1.docker.io: Get: dial tcp: i/o timeout"; return 125; }
rc=0; out=$(tries away) || rc=$?; [[ $rc == 75 ]]
[[ $(wc -l < "$c") == 3 && -f $POSTPONED && $out == *"update postponed"* ]] || { echo "a registry away three times: $out"; exit 1; }
# and tried again in a few hours, not at the next weekly window (the research of 13 Dec 2026)
grep -qE -- "--on-active=6h --unit=kiwi-stack-update-again-[0-9]+ /usr/local/bin/kiwi-stack update" "$again" || { echo "no retry: $(cat "$again" 2>/dev/null)"; exit 1; }
# a name of its own each time, and the one that waited gives way (a retry that runs holds its own name: the review)
[[ $(cat "$stopped") == kiwi-stack-update-again-1700000000.timer ]] || { echo "the waiting retry was not stopped"; exit 1; }
# where the weekly update has its service, the retry starts that one: what it waits for (a drop-in) holds for the retry too
rm -f "$again"; unit=yes; again_later; unit=""
grep -qE -- "--on-active=6h --unit=kiwi-stack-update-again-[0-9]+ systemctl start --no-block kiwi-stack-update.service$" "$again" || { echo "the retry goes past its service: $(cat "$again" 2>/dev/null)"; exit 1; }
rm -f "$stopped"
# an update that went through clears a full disk'"'"'s mark too; a postponed one keeps it
NOT_UPDATED='"$tmp"'/nu; echo x > "$NOT_UPDATED"; update_done; [[ -e $NOT_UPDATED ]] || { echo "postponed: the mark went"; exit 1; }
rm -f "$POSTPONED"; update_done; [[ ! -e $NOT_UPDATED ]] || { echo "done: the full disk mark stayed"; exit 1; }
rm -f "$again" "$stopped"
rm -f "$c" "$POSTPONED"
flaky() { echo x >> "$c"; (( $(wc -l < "$c") > 1 )) && return 0; echo "dial tcp: connection refused"; return 125; }
tries flaky >/dev/null && [[ $(wc -l < "$c") == 2 && ! -f $POSTPONED ]] || { echo "a registry back at the second try"; exit 1; }
broken() { echo "Error: no space left on device"; return 125; }
old_images() { echo "$*" >> "$c.room"; OLD_GONE=${gives:-0}; }
if tries broken >/dev/null; then echo "a full disk must still fail"; exit 1; fi
rm -f "$c"; full() { echo x >> "$c"; (( $(wc -l < "$c") > 1 )) && return 0; echo "Error: write /var/tmp/x: no space left on device"; return 125; }
if tries full >/dev/null || [[ $(wc -l < "$c") != 1 ]]; then echo "nothing to remove: no second pull"; exit 1; fi
rm -f "$c"; gives=2; tries full >/dev/null && [[ $(wc -l < "$c") == 2 ]] || { echo "no room: earlier images go, and once more"; exit 1; }
always() { echo x >> "$c"; echo "no space left on device"; return 125; }
rm -f "$c"; if tries always >/dev/null || [[ $(wc -l < "$c") != 2 ]]; then echo "once more, and not again"; exit 1; fi
[[ $(sort -u "$c.room") == room ]]
'
# a full disk, one image at a time: one whose pull fails is named and marked, and tried again in a few hours
KS_WENT_BACK=$tmp/went-back-none KS_POSTPONED=$tmp/postponed-none bash -c '
set -euo pipefail
eval "$(sed -n "/^KS_UPDATE_WAITS=/,/^# one image at a time/p" kiwi-stack)"
eval "$(sed -n "/^# The health checks of the containers/,/^# (the end of the health part)/p" kiwi-stack)"
eval "$(sed -n "/^pulls_end() {/,/^}/p; /^update_plan() {/p; /^pull_new() {/,/^}/p; /^pull_tries() {/,/^}/p; /^pulled_update() {/,/^}/p; /^update_one_by_one() {/,/^}/p" kiwi-stack)"
pulls() { :; }
STACK_RUNTIME=podman STACK_SERVICES="kn-tor kn-dns kn-ok"
NOT_UPDATED='"$tmp"'/not-updated; again='"$tmp"'/again2; looked='"$tmp"'/looked
systemd-run() { echo "$*" >> "$again"; }
systemctl() { :; }; leans() { return 1; }
old_images() { echo "$*" >> "$looked"; }      # (room for the next image: what was the prune of the runtime)
podman() {
    case "$1 ${2:-}" in
        "auto-update --dry-run") printf "kn-tor.service docker.io/dockurr/tor pending\nkn-dns.service docker.io/pihole/pihole pending\nkn-ok.service x false\n" ;;
        "pull -q") [[ $3 != *tor* ]] ;;
        *) return 0 ;;
    esac
}
out=$(update_one_by_one)
[[ $(cat "$NOT_UPDATED") == "docker.io/dockurr/tor" && $out == *"dockurr/tor not updated: its pull failed"* ]] || { echo "one by one: $out"; exit 1; }
[[ -s $again ]] || { echo "one by one: no retry"; exit 1; }
[[ $(tr "\n" " " < "$looked") == "quiet quiet " ]] || { echo "one by one: the old images are looked at after each image"; exit 1; }
# its pull finds no room: the earlier images go at any level, and it is pulled once more
old_images() { echo "$*" >> "$looked"; OLD_GONE=1; }; rm -f "$looked"
podman() { case "$1 ${2:-}" in "auto-update --dry-run") printf "kn-dns.service docker.io/pihole/pihole pending\n" ;;
    "pull -q") [[ -e $looked ]] || { echo "Error: writing blob: no space left on device" >&2; return 125; } ;; *) return 0 ;; esac; }
out=$(update_one_by_one 2>&1)
[[ $(head -n 1 "$looked") == room && ! -e $NOT_UPDATED && $out != *"not updated"* ]] || { echo "one by one, no room: $out"; exit 1; }
podman() { case "$1 ${2:-}" in "auto-update --dry-run") printf "kn-dns.service docker.io/pihole/pihole pending\n" ;; *) return 0 ;; esac; }
update_one_by_one >/dev/null
[[ ! -e $NOT_UPDATED ]] || { echo "the mark stays after all came"; exit 1; }
'
# several mirrors of one registry: each asked in order (the LAN's cache, then the network's copy), signatures at each
bash -c '
set -euo pipefail
. ./lib.sh
out='"$tmp"'/mirrors; : > "$out"
ks_write() { cat >> "$out"; }; ks_say() { :; }; install() { :; }; systemctl() { return 1; }; ks_apt_proxy() { :; }
KS_STACK_RUNTIME=podman
declare -A KS_ROLE_REGISTRY_MIRRORS=([docker.io]="cache.a.home/docker.io ghcr.io/o/mirror")
ks_local_cache
grep -q "location = \"cache.a.home/docker.io\"" "$out" && grep -q "location = \"ghcr.io/o/mirror\"" "$out" || { cat "$out"; exit 1; }
(( $(grep -n "cache.a.home/docker.io" "$out" | head -1 | cut -d: -f1) < $(grep -n "ghcr.io/o/mirror" "$out" | head -1 | cut -d: -f1) ))
grep -q "^  ghcr.io:" "$out" && grep -q "^  cache.a.home:" "$out"
(( $(grep -c "^ExecStartPre=-/usr/local/bin/kiwi-stack cache-near$" "$out") == 3 ))     # (before the system updates too)
: > "$out"; KS_UNIT_DIR='"$tmp"'/units; mkdir -p "$KS_UNIT_DIR/apt-daily.service.d"; touch "$KS_UNIT_DIR/apt-daily.service.d/60-kiwi-cache.conf"
KS_ROLE_REGISTRY_MIRRORS=([docker.io]="ghcr.io/o/mirror"); ks_local_cache
(( KS_RELOAD_DUE ))
! grep -q ExecStartPre "$out" && [[ ! -e $KS_UNIT_DIR/apt-daily.service.d/60-kiwi-cache.conf ]]
# Docker accepts the HTTPS spelling too. Refresh it before system updates.
rm() { :; }
: > "$out"; KS_STACK_RUNTIME=docker
KS_ROLE_REGISTRY_MIRRORS=([docker.io]="https://cache.a.home/")
ks_local_cache
grep -qx "# docker.io cache.a.home" "$out"
grep -qx "ExecStartPre=-/usr/local/bin/kiwi-stack cache-near" "$out"
'
# Docker can reclaim unused images, but must never take down the running container for room.
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/docker-room; mkdir "$d"
KS_STACK_RUNTIME=docker KS_STACK_DIR=$d KS_PENDING=$d/restart-pending KS_STACK_SERVICES=(kn-a kn-b)
KS_STACK_IMAGES=(db:2)
printf "services:\n  kn-a:\n    image: db:2\n  kn-b:\n    image: db:2\n" > "$d/docker-compose.yml"
df() { [[ ${!#} == "$d" && $percent != unknown ]] || return 1; if [[ $* == *avail* ]]; then echo "${free_bytes:-10000}"; else echo "${percent}%"; fi; }
/usr/local/bin/kiwi-stack() { echo "$*" >> "$d/actions"; }
docker() {
    case "$1 $2" in
        "info --format") [[ $3 == "{{.DockerRootDir}}" ]] && echo "$d" ;;
        "manifest inspect") [[ ! -e $d/offline ]] ;;
        "container inspect") if [[ $4 != *Config.Image* ]]; then echo sha256:aaa
            elif [[ ${!#} == kn-a ]]; then echo "sha256:aaa db:1"; else echo "sha256:${other:-aaa} ${second:-db:1}"; fi ;;
        "image inspect") [[ $* == *Size* ]] || return 1; echo "${image_size:-100000000}" ;;
        *) echo "$*" >> "$d/actions" ;;
    esac
}
percent=unknown; ks_stack_make_room db:2; [[ ! -s $d/actions ]]
percent=84; ks_stack_make_room db:2; [[ ! -s $d/actions ]]
percent=85
free_bytes=unknown ks_stack_make_room db:2; [[ ! -s $d/actions ]]
image_size=unknown ks_stack_make_room db:2; [[ ! -s $d/actions ]]
free_bytes=400000000 ks_stack_make_room db:2; [[ ! -s $d/actions ]]
free_bytes=0 ks_stack_make_room db:2; grep -qx "old-images room" "$d/actions"
: > "$d/actions"; touch "$d/offline"; ks_stack_make_room db:2 2>"$d/warn"
grep -q "kn-a keeps its current image." "$d/warn"
if other=bbb ks_earlier_image db:2 || second=else:1 ks_earlier_image db:2 || ks_earlier_image db@sha256:aaa; then exit 1; fi
if (ks_replace() { return 1; }; ks_earlier_image db:2) 2>/dev/null; then exit 1; fi
[[ ! -s $d/actions ]]
ks_earlier_image db:2 2>"$d/warn"
[[ $(cat "$d/actions") == "tag sha256:aaa db:2" ]]
grep -qx db:2 "$d/pull-pending"
'
# a nearly full disk: what the pull goes through (VPN, names) or the way in keeps its image; another one makes room
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/room; mkdir -p "$d"
df() { if [[ $* == *avail* ]]; then echo 55000000; else echo 99; fi; }
/usr/local/bin/kiwi-stack() { echo "$*" >> "$d/cleanup"; }
systemctl() { if [[ $1 == stop ]]; then echo "$2" >> "$d/stopped"; fi; }
podman() {
    case "$*" in
        info*) echo / ;;
        ps*) echo "$NAME old" ;;
        "container inspect"*) echo true ;;
        "image inspect"*Size*old) echo 120000000 ;;
        "image inspect"*old) echo oldref ;;
        image*) return 1 ;;
        "manifest inspect"*) echo "{\"layers\":[{\"size\":46000000}]}" ;;
        rm*|stop*) echo "$NAME" >> "$d/removed" ;;
    esac
}
KS_STACK_RUNTIME=podman KS_QUADLET_DIR=$d KS_STACK_IMAGES=(new) KS_STACK_VPN_CONTAINER=kn-tunnel
for NAME in km-vpn-server kn-vpn-client km-pihole kn-dns-up km-fed-link km-fed-dns kn-control kn-control-public kn-tunnel km-nginx kn-photos kn-fan-control; do
    echo "Image=new" > "$d/$NAME.container"
    KS_STACK_SERVICES=("$NAME") KS_STACK_PREFIX=${NAME%%-*}
    ks_stack_make_room new 2>>"$d/said" >/dev/null
done
[[ $(sort -u "$d/cleanup") == "old-images room" ]]
[[ $(sort "$d/stopped") == "kn-fan-control.service
kn-photos.service" ]] || { cat "$d/stopped"; exit 1; }
[[ $(sort -u "$d/removed") == "kn-fan-control
kn-photos" ]]
grep -q "km-vpn-server keeps its image until new is here" "$d/said"
'
# install into a prefix
KIWI_PREFIX=$tmp/p bash install.sh install >/dev/null
test -x "$tmp/p/bin/kiwi-stack" && test -f "$tmp/p/lib/kiwi-stack/lib.sh"
KIWI_PREFIX=$tmp/p bash install.sh uninstall >/dev/null
test ! -e "$tmp/p/bin/kiwi-stack"
# the groups of the home network: one rule set, only what is for this machine, a bad entry left out
bash -c '
set -euo pipefail
. ./lib.sh
KS_STACK_LAN_RULES=("192.168.20.0/24 tcp:443,tcp:80" "192.168.30.0/24 none" "192.168.40.0/24 all" "bad x")
out=$(ks_lan_nft 2>/dev/null)
grep -q "^delete table inet kiwi_lan$" <<<"$out"
# two chains with the same rules: what is addressed to the machine itself, before a published port is rewritten
# (prerouting), and what is sent to everybody or to an anycast address of the machine, where only its own copy passes
# (input: on a bridge of the machine, prerouting sees the frames it only carries too)
chain() { sed -n "/^  chain $1 {/,/^  }/p" <<<"$out"; }
[[ $(grep -c "^  chain " <<<"$out") == 2 ]]
chain pre | grep -q "^    type filter hook prerouting priority -160; policy accept;$"
chain pre | grep -q "^    fib daddr type != local accept$"
chain everybody | grep -q "^    type filter hook input priority -160; policy accept;$"
chain everybody | grep -q "^    fib daddr type != { broadcast, multicast, anycast } accept$"
[[ $(chain pre | sed "1,/^    fib daddr type != local accept$/d") == "$(chain everybody | sed "1,/^    fib saddr type local accept$/d")" ]]
# what the machine sends to everybody itself is no group (the line before the rules); what only claims its address over
# IPv6 goes before, while IPv6 is limited
[[ $(chain everybody | sed -n 4p) == "    fib saddr type local accept" ]]
[[ $(chain pre | sed -n 3p) == "    meta nfproto ipv6 meta l4proto != ipv6-icmp fib daddr type { multicast, anycast } fib saddr type local fib saddr . iif oif missing drop" ]]
out=$(chain everybody)
grep -q "ip saddr 192.168.20.0/24 tcp dport 443 accept" <<<"$out"
grep -q "ip saddr 192.168.20.0/24 drop" <<<"$out"
grep -q "ip saddr 192.168.30.0/24 drop" <<<"$out"
grep -q "ip saddr 192.168.40.0/24 accept" <<<"$out"
if grep -q "bad" <<<"$out"; then exit 1; fi
# over IPv6 no group is known: only what every group may open. Here one group may open nothing
grep -q "^    iifname \"lo\" accept$" <<<"$out"
grep -q "^    meta nfproto ipv6 udp dport { 546, 547 } accept$" <<<"$out"
[[ $(grep -c "nfproto ipv6" <<<"$out") == 2 && $(tail -n 2 <<<"$out" | head -n 1) == "    meta nfproto ipv6 drop" ]]
KS_STACK_LAN_RULES=("192.168.20.0/24 tcp:443,tcp:80,udp:5000-5010" "192.168.40.0/24 all" "192.168.30.0/24 udp:5000-5010,tcp:443")
out=$(ks_lan_nft); out=$(chain pre)
[[ $(grep "nfproto ipv6" <<<"$out" | tail -n 3) == "    meta nfproto ipv6 tcp dport 443 accept
    meta nfproto ipv6 udp dport 5000-5010 accept
    meta nfproto ipv6 drop" ]]
if grep -q "nfproto ipv6 tcp dport 80 " <<<"$out"; then exit 1; fi
# every group may open everything: nothing to keep from IPv6
KS_STACK_LAN_RULES=("192.168.40.0/24 all")
if ks_lan_nft | grep -q "nfproto ipv6 drop\|oif missing"; then exit 1; fi
'
# the same table on this kernel, with a device beside it that tries the ports over both families
# (tests/lan-netns.sh), wherever a network namespace can be made
if command -v nft >/dev/null 2>&1 && command -v ip >/dev/null 2>&1 && command -v nsenter >/dev/null 2>&1; then
    if [[ $EUID == 0 ]] && unshare -n ip link set lo up 2>/dev/null; then unshare -n bash tests/lan-netns.sh
    elif unshare -rn ip link set lo up 2>/dev/null; then unshare -rn bash tests/lan-netns.sh
    elif sudo -n true 2>/dev/null; then sudo unshare -n bash tests/lan-netns.sh
    else echo "left out: tests/lan-netns.sh (no network namespace to be had here)"; fi
else
    echo "left out: tests/lan-netns.sh (no nft, ip or nsenter here)"
fi
# the stack's own network on this kernel: what reaches a container with the table kiwi_inner and without it (tests/inner-netns.sh)
if command -v nft >/dev/null 2>&1 && command -v ip >/dev/null 2>&1 && command -v nsenter >/dev/null 2>&1; then
    if [[ $EUID == 0 ]] && unshare -n ip link set lo up 2>/dev/null; then unshare -n bash tests/inner-netns.sh
    elif sudo -n true 2>/dev/null; then sudo unshare -n bash tests/inner-netns.sh
    elif unshare -rn ip link set lo up 2>/dev/null; then unshare -rn bash tests/inner-netns.sh
    else echo "left out: tests/inner-netns.sh (no network namespace to be had here)"; fi
else
    echo "left out: tests/inner-netns.sh (no nft, ip or nsenter here)"
fi
# tagged interfaces: names that fit, a bad entry left out, the card of the default route when none is named
bash -c '
set -euo pipefail
. ./lib.sh
[[ $(ks_vlan_name eth0 20) == eth0.20 && $(ks_vlan_name enp0s20f0u1u2 4000) == vlan4000 ]]
ip() { [[ $* == "-o -4 route show default" ]] && echo "default via 192.168.1.1 dev enp1s0 proto static"; }
KS_STACK_VLANS=("20 192.168.20.5/24" "30 192.168.30.5/24 eth1" "5000 10.0.0.1/24" "x y")
out=$(ks_vlan_lines 2>/dev/null)
[[ $out == "enp1s0 20 192.168.20.5/24 enp1s0.20"$'"'"'\n'"'"'"eth1 30 192.168.30.5/24 eth1.30" ]]
unset KS_STACK_VLANS
[[ -z $(ks_vlan_lines) ]]
bash -n <<<"$KS_VLANS_UP"
'
# Only an ordinary app can stop to make room. A digest alone does not say that the new image fits.
mkdir -p "$tmp/room"
printf '[Container]\nImage=docker.io/library/photos:1-alpine\n' > "$tmp/room/km-photos.container"
printf '[Container]\nImage=docker.io/pihole/pihole:latest\n' > "$tmp/room/km-pihole.container"
Q=$tmp/room L=$tmp/room/log bash -c '
set -euo pipefail
. ./lib.sh
KS_STACK_PREFIX=km KS_QUADLET_DIR=$Q KS_PENDING=$Q/restart-pending; log=$L; avail=55000000; registry=1; pulls=1
podman() {
    case "$1 $2" in
        "info --format") if [[ $3 == *Arch* ]]; then echo arm64; else echo /var/lib/containers/storage; fi ;;
        "container inspect") echo "${running:-false}" ;;
        # Only the two names of the same image have the same ID.
        "image inspect") case "$4 $5" in
            *Size*) echo 190000000 ;;
            *RepoDigests*) echo docker.io/library/photos@sha256:0ld ;;
            *photos:1-alpine) if (( ${same:-0} )); then echo sha256:333333333333; else echo 1111111111111111111111111111111111111111111111111111111111111111; fi ;;
            *photos:keep) echo sha256:333333333333 ;;
            *pihole*) echo 2222222222222222222222222222222222222222222222222222222222222222 ;;
            *) return 1 ;; esac ;;
        "image exists") [[ $3 != *alpine ]] || (( ${same:-0} )) ;;
        "manifest inspect") echo "ask $3" >> "$log"; if [[ $3 == *@sha256:* ]]; then echo "$fits"; else echo "$reply"; fi; (( registry )) ;;
        "pull -q") echo "podman $*" >> "$log"; (( pulls )) || [[ $3 == *@sha256:0ld ]] ;;
        "ps -a") if [[ $4 == *Image}}* ]]; then echo "km-photos 333333333333 docker.io/library/photos:1"
                 else printf "%s\n" "km-photos 333333333333" "km-pihole 222222222222" "other 444444444444"; fi ;;
        # (the old image is gone, unless another container uses it: tag=1)
        "tag 333333333333") echo "podman $*" >> "$log"; (( ${tag:-0} )) || [[ " ${KS_STACK_IMAGES[*]} " == *" photos:keep "* ]] ;;
        *) echo "podman $*" >> "$log" ;;
    esac
}
systemctl() { echo "systemctl $*" >> "$log"; }
/usr/local/bin/kiwi-stack() { echo "kiwi-stack $*" >> "$log"; }
df() { case "$*" in *avail*) printf "Avail\n$avail\n" ;; *) printf "Use%%\n 94%%\n" ;; esac; }
KS_STACK_RUNTIME=podman
KS_STACK_IMAGES=(docker.io/library/photos:1-alpine docker.io/pihole/pihole:latest)
KS_STACK_SERVICES=(km-photos km-pihole)
room() { : > "$log"; ks_stack_make_room docker.io/library/photos:1-alpine > "$log.said" 2>&1; }
# 245 MB after removal. The size of an index entry alone says nothing about the layers.
fits="{\"config\":{\"size\":1000},\"layers\":[{\"size\":50000000},{\"size\":26000000}]}"      # (times three: unpacked)
for reply in "" "{\"manifests\":[{\"size\":1400}]}" "{\"layers\":[{\"size\":4000},{}]}" "${fits/26000000/32000000}"; do
    for running in true false; do
        room
        if grep -q "systemctl\\|rmi\\|podman rm" "$log"; then echo "took the only image without room for the new one" >&2; exit 1; fi
        grep -q "km-photos" "$log.said"
    done
done
digest=sha256:$(printf %064d 1)
reply="{\"manifests\":[{\"platform\":{\"os\":\"linux\",\"architecture\":\"arm64\"},\"digest\":\"$digest\",\"size\":640}]}"
room
grep -qx "ask docker.io/library/photos@$digest" "$log" && grep -qx "systemctl stop km-photos.service" "$log" || exit 1
reply=$fits; running=true; room
grep -q "systemctl stop km-photos.service" "$log"
grep -q "podman rmi 333333333333" "$log"
grep -q "podman pull -q docker.io/library/photos:1-alpine" "$log"
if grep -q "pihole\|other\|podman tag" "$log"; then exit 1; fi    # on an image the stack names, or not the stack'"'"'s: stays
# With restarts held, even an ordinary app stays up until the window.
KS_HOLD_RESTARTS=1 room
if grep -q "systemctl\|rmi\|podman rm" "$log"; then exit 1; fi
/usr/local/bin/kiwi-stack() { echo "kiwi-stack $*" >> "$log"; [[ $2 != room ]] || avail=900000000; }
room                                         # the earlier images give room enough: nothing stops
[[ $(cat "$log") == "ask docker.io/library/photos:1-alpine
kiwi-stack old-images room" ]] || { cat "$log" >&2; exit 1; }
/usr/local/bin/kiwi-stack() { echo "kiwi-stack $*" >> "$log"; }; avail=55000000
registry=0; room                             # the registry is away: it runs on, and says why
if grep -q "systemctl\|rmi\|podman rm" "$log"; then echo "stopped with the registry away" >&2; exit 1; fi
grep -q "km-photos keeps the image it has" "$log.said"
registry=1; avail=900000000; room            # 94 % full, and room for both all the same: pulled beside it, nothing stops
[[ ! -s $log ]]
avail=55000000; pulls=0; tag=0; room         # the pull broke: the old image again, under the new name its quadlet has
grep -q "podman pull -q docker.io/library/photos@sha256:0ld" "$log"
grep -q "podman tag docker.io/library/photos@sha256:0ld docker.io/library/photos:1-alpine" "$log"
grep -q "runs on its earlier image again" "$log.said"
grep -qx "kiwi-stack old-images quiet" "$log"      # (room for it: old images of the stack itself, no prune of the runtime)
if grep -q "prune" "$log"; then exit 1; fi
tag=1; room                                  # ...still here, another container uses it: no registry is asked for it
grep -q "runs on its earlier image again" "$log.said"
if grep -q "@sha256:0ld" "$log"; then exit 1; fi
tag=0
# A second name the stack still needs keeps the image here. It must not be removed by ID.
KS_STACK_IMAGES+=(photos:keep)
reply=""
room
if grep -q "podman rmi\|systemctl" "$log"; then echo "stopped an app that would give no room" >&2; exit 1; fi
grep -q "km-photos keeps its image until there is room" "$log.said"
KS_STACK_IMAGES=("${KS_STACK_IMAGES[@]:0:2}")
# The try before had no room, and the new name leads to the image it runs: this one makes room again
reply=$fits pulls=1 same=1
room
if grep -q "systemctl" "$log"; then echo "a name that is no retry made room" >&2; exit 1; fi
echo docker.io/library/photos:1-alpine > "$Q/pull-pending"
room
grep -qx "systemctl stop km-photos.service" "$log"
rm "$Q/pull-pending"; same=0
df() { printf "Use%%\n 50%%\n"; }; pulls=1
room
[[ ! -s $log ]]                              # room enough: nothing stops
# a pull of an apply that finds no room: once more after the earlier images went, at any level, and only when some did
: > "$log"; gone="2 old image(s) removed: 1.4 GB more room for images"
/usr/local/bin/kiwi-stack() { [[ $1 != cache-watch ]] || return 0; echo "kiwi-stack $*" >> "$log"; echo "$gone"; }
sleep() { echo "sleep" >> "$log"; }; ks_stack_make_room() { :; }; ks_went_back_stays() { :; }
was=$(declare -f podman)
podman() { case "$1 $2" in "pull -q") echo pull >> "$log"; [[ $(grep -c pull "$log") -gt 1 ]] || { echo "Error: no space left on device" >&2; return 125; } ;; *) return 1 ;; esac; }
( KS_STACK_IMAGES=(registry.example/app:2); ks_stack_pull > "$log.said" 2>&1; echo "missing: ${KS_PULL_MISSING[*]:-none}" >> "$log" )
[[ $(paste -sd" " "$log") == "pull kiwi-stack old-images room pull missing: none" ]] || { cat "$log" "$log.said" >&2; exit 1; }
: > "$log"; gone=""
( KS_STACK_IMAGES=(registry.example/app:2); ks_stack_pull > "$log.said" 2>&1 )
[[ $(paste -sd" " "$log") == "pull kiwi-stack old-images room sleep pull" ]] || { cat "$log" "$log.said" >&2; exit 1; }
unset -f sleep; eval "$was"
# an image that cannot be pulled and is not here: its container goes on with the one it has, if that is the same software
tag=1; : > "$log"
ks_earlier_image docker.io/library/photos:1-alpine > "$log.said" 2>&1
grep -qx "podman tag 333333333333 docker.io/library/photos:1-alpine" "$log"
grep -q "km-photos goes on with the image it has (docker.io/library/photos:1)" "$log.said"
: > "$log"
if ks_earlier_image docker.io/pihole/pihole:latest >/dev/null 2>&1; then exit 1; fi
[[ ! -s $log ]]
# two that ran different versions of it: neither gets the other one'"'"'s image
printf "[Container]\nImage=docker.io/library/redis:8.2\n" | tee "$Q/kn-a.container" > "$Q/kn-b.container"
KS_STACK_SERVICES=(kn-a kn-b)
podman() { case "$1 $2" in "ps -a") printf "%s\n" "kn-a 777 docker.io/library/redis:7" "kn-b ${B:-888} docker.io/library/redis:8" ;; *) echo "podman $*" >> "$log" ;; esac; }
if ks_earlier_image docker.io/library/redis:8.2 >/dev/null 2>&1; then exit 1; fi
[[ ! -s $log ]]
B=777; ks_earlier_image docker.io/library/redis:8.2 >/dev/null 2>&1
[[ $(cat "$log") == "podman tag 777 docker.io/library/redis:8.2" ]]
ks_same_repo localhost:5000/a/b:1 localhost:5000/a/b@sha256:12
if ks_same_repo docker.io/library/nginx:1 docker.io/library/caddy:1; then exit 1; fi
if ks_same_repo localhost:5000/nginx localhost:5001/nginx; then exit 1; fi
'
# the status leaves out conmon's cgroups notes, nothing else
out=$(printf '%s\n' "Nov 19 04:16:22 papaya.home conmon[2479452]: conmon c8b6188d0921 <nwarn>: Failed to open cgroups file: /sys/fs/cgroup/x/memory.events" \
                     "Nov 19 04:16:23 papaya.home systemd[1]: Started kn-x.service." | bash -c "$(sed -n '/^quiet_conmon()/p' kiwi-stack); quiet_conmon")
[[ $out == "Nov 19 04:16:23 papaya.home systemd[1]: Started kn-x.service." ]]
# a unit's status without its log; a failed one with its last lines
out=$(bash -c "$(sed -n '/^unit_status() {/,/^}/p' kiwi-stack)"'
STACK_UNITS="km-acme.timer km-broken.service"
systemctl() { case $1 in is-failed) [[ ${3:-} == km-broken.service ]] ;; status) echo "status ${*:2}" ;; esac; }
unit_status')
[[ $out == $'status --no-pager -n 0 km-acme.timer\nstatus --no-pager -n 10 km-broken.service' ]]
# the stack's stop waits for its own units, but not for one that systemd stops after the stack (kn-mesh): that one waits
# for this very stop, and a restart took 90 seconds longer
out=$(bash -c "$(sed -n '/^before_stack() {/p; /^units_before() {/,/^}/p; /^host_units_stop() {/,/^}/p' kiwi-stack)"'
STACK_UNITS="kn-backup.timer kn-mesh.service"
systemctl() { if [[ $1 == show ]]; then if [[ $5 == kn-mesh.service ]]; then echo "shutdown.target kiwi-stack.service"; else echo shutdown.target; fi; else echo "$*"; fi; }
host_units_stop; units_before')
[[ $out == $'stop kn-backup.timer\nstop --no-block kn-mesh.service\nstart kn-mesh.service' ]]
# the machine goes down: it waits for none of them (one that systemd stops after the network waits for this very stop)
for state in stopping running degraded; do
    out=$(bash -c "$(sed -n '/^before_stack() {/p; /^host_units_stop() {/,/^}/p' kiwi-stack)"'
STACK_UNITS="kn-gateway.service kn-gateway-guard.service"
systemctl() { case $1 in is-system-running) echo '$state'; [[ '$state' == running ]] ;; show) echo "network-pre.target kn-gateway.service" ;; *) echo "$*" ;; esac; }
set -euo pipefail; host_units_stop')
    [[ $state == stopping ]] && no=' --no-block' || no=''
    [[ $out == "stop$no kn-gateway.service"$'\n'"stop$no kn-gateway-guard.service" ]] || { echo "the host units stop while the machine is $state: $out"; exit 1; }
done
[[ $(grep -c "units_before; \(systemctl start kiwi-stack.target\|up_all\)" kiwi-stack) == 4 ]]
[[ $(grep -c "own_dns off; host_units_stop;" kiwi-stack) == 2 ]]
[[ $(grep -c "wait_for_stack_disks; units_before; systemctl start kiwi-stack.target" kiwi-stack) == 2 && $(grep -c "leave || true; wait_for_disks; own_dns off; host_units_stop;" kiwi-stack) == 2 ]]
# the backup before an update asks the backup module for a backup (its script wants the verb:
# without it, it prints its usage and every update stopped, 0.9.31)
backup_first=$(sed -n '/^backup_first() {/,/^}/p' kiwi-stack)
mkdir -p "$tmp/bf/kiwi"
printf '#!/bin/sh\n[ "$1" = backup ] || { echo "usage: ..." >&2; exit 1; }\necho made\n' > "$tmp/bf/kiwi/backup.sh"
chmod +x "$tmp/bf/kiwi/backup.sh"
[[ $(STACK_DIR=$tmp/bf bash -c "$backup_first"$'\nbackup_first') == $'a backup first\nmade' ]]
# its script gone from a machine that has the app (its timer is the stack's): no update without a backup, and it says so
mkdir -p "$tmp/bf2"
if out=$(STACK_DIR=$tmp/bf2 STACK_UNITS="kn-acme.timer kn-backup.timer" bash -c "$backup_first"$'\nbackup_first' 2>&1); then exit 1; fi
[[ $out == *"Nothing was updated"* ]]
[[ -z $(STACK_DIR=$tmp/bf2 STACK_UNITS="km-acme.timer kn-backup-offsite.timer" bash -c "$backup_first"$'\nbackup_first' 2>&1) ]]      # a machine without it
[[ -z $(STACK_DIR=$tmp/bf2 STACK_UNITS="kn-backup.timer" KIWI_UPDATE_NO_BACKUP=1 bash -c "$backup_first"$'\nbackup_first' 2>&1) ]]
# an apply between that backup and the update's lock: a backup once more, under the lock; none: one is enough
uv=$(sed -n '/^update_verb() {/,/^}/p' kiwi-stack)
for when in none apply; do
    out=$(when=$when e=$tmp/bf/env bash -c 'touch -d "1 hour ago" "$e" "$e.mark"; KS_STACK_ENV=$e KS_APPLIED=$e.mark STACK_RUNTIME=podman
backup_first() { echo backup; }; update_podman() { echo update; }; old_images() { :; }; update_due() { return 0; }
apply_lock() { [[ $when == none ]] || touch -d "1 minute" "$e.mark"; echo lock; }
'"$uv"$'\nupdate_verb')
    case $when in none) [[ $out == $'backup\nlock\nupdate' ]] ;; apply) [[ $out == $'backup\nlock\nan apply ran during the backup\nbackup\nupdate' ]] ;; esac
done
# A backup before an update only when the update has something to take (kiwi-server's backlog 269: a weekly update with
# nothing newer still made its backup, which stops the apps that must stand still for it). podman's plan says whether an
# image is newer: it asks the registry and pulls nothing. Nothing newer: no backup, and nothing is updated either, so
# that nothing is ever taken without its backup. Whatever the plan cannot say (no answer, a failed line, a container
# whose unit names its image otherwise) counts as newer.
out=$(P=$tmp/due bash -c '
set -euo pipefail
mkdir -p "$P"
declare -A PULL_RESULT=()
eval "$(sed -n "/^starts_as() {/,/^}/p; /^update_done() {/p; /^update_due() {/,/^}/p; /^update_verb() {/,/^}/p" kiwi-stack)"
podman() { cat "$P/plan"; return "$(cat "$P/rc")"; }
plan() { printf "%s\n" "$@" > "$P/plan"; echo "${rc:-0}" > "$P/rc"; }
due() { if update_due; then echo "$1: a backup, and the update"; else echo "$1: neither"; fi; }
STACK_RUNTIME=podman STACK_AUTO_UPDATE=registry KS_QUADLET_DIR=$P WENT_BACK=$P/went-back
plan "kn-web.service web:1 false" "kn-db.service db:1 false"; due "nothing newer"
plan "kn-web.service web:1 false" "kn-db.service db:1 pending"; due "one image is newer"
rc=125 plan "kn-web.service web:1 false"; due "the plan could not be made"
plan "kn-web.service web:1 false" "kn-db.service db:1 failed"; due "one could not be asked for"
printf "[Container]\nImage=web:1.2\n" > "$P/kn-web.container"
plan "kn-web.service web:1 false"; due "its unit names its image otherwise"; rm "$P/kn-web.container"
: > "$P/plan"; due "no container that updates by itself"
echo "kn-web web:1 w2 w1 2026-12-01T00:00:00Z back unhealthy" > "$WENT_BACK"; plan "kn-web.service web:1 false"; due "a note of an earlier update"; : > "$WENT_BACK"
STACK_AUTO_UPDATE=off; plan "kn-db.service db:1 pending"; due "auto_update off"; STACK_AUTO_UPDATE=registry
STACK_RUNTIME=docker; STACK_AUTO_UPDATE=off due "docker, auto_update off"; STACK_RUNTIME=podman
# and the update itself: nothing newer, so no backup, no lock and no update; the old images are still looked at
UPDATE_RC=0 UPDATE_USAGE=x POSTPONED=$P/postponed NOT_UPDATED=$P/not-updated; touch "$NOT_UPDATED" "$POSTPONED"; APPLY_LOCK=$P/lock
marks() { echo "exit $UPDATE_RC, the marks of an unfinished update: $(ls "$P" | grep -c "^postponed$\|^not-updated$" || true)"; }
backup_first() { echo "(a backup)"; }; apply_lock() { echo "(the lock)"; }; update_podman() { echo "(the update)"; }; old_images() { echo "(old images $*)"; }
plan "kn-web.service web:1 false"; (update_verb; marks)
touch "$POSTPONED"; STACK_AUTO_UPDATE=off; (update_verb; marks); STACK_AUTO_UPDATE=registry
# an apply runs and has pulled an image whose container is not made yet: the old images are left to the next time
(exec 7>"$APPLY_LOCK"; flock 7; update_verb)
plan "kn-web.service web:1 pending"; update_verb')
[[ $out == "nothing newer: neither
one image is newer: a backup, and the update
the plan could not be made: a backup, and the update
one could not be asked for: a backup, and the update
its unit names its image otherwise: a backup, and the update
no container that updates by itself: neither
a note of an earlier update: a backup, and the update
auto_update off: neither
docker, auto_update off: neither
no newer image: nothing to update, and no backup made for it
(old images quiet)
exit 0, the marks of an unfinished update: 0
no newer image: nothing to update, and no backup made for it
(old images quiet)
exit 0, the marks of an unfinished update: 0
no newer image: nothing to update, and no backup made for it
(a backup)
(the lock)
(the update)
(old images quiet)" ]] || { echo "a backup before an update only when something is newer:"; echo "$out"; exit 1; }
# firewalld: a port goes into the permanent and the running configuration, one already there is
# left alone, and nothing reloads (a reload dropped the stack network from the trusted sources and
# the containers lost their DNS, 0.9.34); the stack's subnets, read from its quadlets, are kept
# as trusted sources in both
mkdir -p "$tmp/fw/q"
printf '[Network]\nNetworkName=knet-node\nSubnet=172.128.0.0/24\nGateway=172.128.0.1\n' > "$tmp/fw/q/knet-node.network"
out=$(KS_QUADLET_DIR=$tmp/fw/q bash -c '
set -euo pipefail
. ./lib.sh
ks_say() { :; }
systemctl() { [[ $1 == is-active ]]; }
busctl() { return 1; }          # (never the firewalld of this computer) not on D-Bus: firewall-cmd is asked
firewall-cmd() {
    local a=" $* "
    case $a in
        *" --list-ports "*) echo "443/tcp 80/tcp"; return 0 ;;       # 443 is there already, in both
        *" --list-sources "*) return 0 ;;                            # nothing trusted yet
        *" --get-default-zone "*) echo public; return 0 ;;
    esac
    echo "$*"
}
KS_STACK_RUNTIME=podman
ks_firewall_open 443/tcp 51820/udp 2456-2458/udp
ks_firewall_trust_stack
KS_STACK_RUNTIME=docker
ks_firewall_trust_stack')
[[ $out == "-q --permanent --add-port=51820/udp
-q --add-port=51820/udp
-q --permanent --add-port=2456-2458/udp
-q --add-port=2456-2458/udp
-q --permanent --zone=trusted --add-source=172.128.0.0/24
-q --zone=trusted --add-source=172.128.0.0/24" ]]
# docker as it is (tried on 22 Dec 2026, 26.1.5): inspect prints an empty line for a container that is not there; it knows .ID and
# not .Id; and one that was paused is unhealthy until its next check, with no check failed
looks=$(sed -n '/^LOOK=/,/^}$/p; /^docker_state() /p; /^ctr() /p' kiwi-stack)
[[ $(bash -c "set -euo pipefail; $looks"'
docker() { echo; return 1; }; STACK_RUNTIME=docker; docker_state kn-x') == missing ]]
# ... and in an apply: a container that is not there is said as one, in one line (the empty one was read, and what came after it
# met a closed pipe: an apply that went well left role.failed on the machine, 23 Dec 2026)
[[ $(bash -c 'set -euo pipefail; . ./lib.sh; docker() { echo; return 1; }; ks_docker_look kn-x') == "- - false" ]]
[[ $(bash -c 'set -euo pipefail; . ./lib.sh; docker() { echo "abc bridge true"; }; ks_docker_look kn-x') == "abc bridge true" ]]
[[ $(bash -c "$looks"'
docker() { echo "$4"; }; podman() { echo "$4"; }; for STACK_RUNTIME in docker podman; do look kn-x; done' | grep -c '{{\.ID}}') == 2 ]]
[[ $(bash -c "$looks"'
docker() { echo "$4"; }; STACK_RUNTIME=docker; look kn-x') == *'(eq .State.Health.FailingStreak 0)}}starting{{else}}{{.State.Health.Status}}{{end}}{{end}}|'* ]]
# An apply that brings another image to an app with a backup makes that app's backup first, each app for itself; one whose backup
# fails stays as it is on the machine, and the rest of the apply goes on (a review, 22 Dec 2026).
cat > "$tmp/ab.sh" <<'EOF'
set -euo pipefail
umask 022       # the files of the earlier version kept after a failed backup have mode 0644
. ./lib.sh
/usr/local/bin/kiwi-stack() { :; }
W=$1 KS_STACK_RUNTIME=$2; shift 2
rm -rf "$W"; mkdir -p "$W"/{here/kiwi/backup,here/kn-immich,units,quadlets,bundle/kiwi,bundle/kn-immich,bundle/quadlets,bundle/host-units,img,state,etc}
KS_STACK_DIR=$W/here KS_BUNDLE_DIR=$W/bundle KS_QUADLET_DIR=$W/quadlets KS_SYSTEMD_DIR=$W/units KS_STATE_DIR=$W/state
KS_STACK_ENV=$W/etc/stack.env KS_PENDING=$W/etc/restart-pending KS_WAITING=$W/etc/backup-waits KS_WENT_BACK=$W/none
ks_say() { echo "say: $*"; }; ks_warn() { echo "warn: $*"; }; ks_die() { echo "die: $*"; exit 1; }; ks_not_up() { echo "not up: $*"; exit 76; }
sleep() { :; }
# the images here: a name's file holds the id it points at; registry/NAME: what a pull brings; ctr/NAME: "id name" of a container
name() { echo "$W/img/$(tr '/:@' '___' <<<"$1")"; }
engine() {
    case "$1 ${2:-}" in
        "container inspect") cat "$W/ctr.${*: -1}" 2>/dev/null || { [[ $KS_STACK_RUNTIME == podman ]] || echo; return 1; } ;;
        "image inspect"|"image exists") cat "$(name "${*: -1}")" 2>/dev/null ;;
        "pull -q") echo "(pull $3)" >&2; cat "$(name "$3").new" > "$(name "$3")" 2>/dev/null ;;
        "tag "*) echo "$2" > "$(name "$3")"; echo "(tag $2 $3)" ;;
        "compose "*) return "${CONFIG_RC:-0}" ;;
        *) echo "?? $*" ;;
    esac
}
podman() { if [[ $2 == exists ]]; then engine "$@" >/dev/null; else engine "$@"; fi; }; docker() { engine "$@"; }
# app CONTAINER IMAGE [MORE...] into here|bundle: its quadlet and its part of the compose file
ctr() { # WHERE CONTAINER IMAGE [LINE]
    local q=$W/quadlets c=$W/here/docker-compose.yml; [[ $1 == here ]] || q=$W/bundle/quadlets c=$W/bundle/docker-compose.yml
    printf '[Container]\nImage=%s\n%s\n' "$3" "${4:-}" > "$q/$2.container"
    printf '  %s:\n    image: %s\n    container_name: %s\n%s' "$2" "$3" "$2" "${4:+    labels:
      kiwi.update.go-back: 'true'
}" >> "$c"
}
have() { echo "$2" > "$(name "$1")"; }                       # IMAGE ID: here
runs() { echo "$2 $3" > "$W/ctr.$1"; }                        # CONTAINER ID NAME
net() { printf 'networks:\n  knet:\n    subnet: %s\n' "$2" >> "$W/$1/docker-compose.yml"; printf 'Subnet=%s\n' "$2" > "$W/$([[ $1 == here ]] || echo bundle/)quadlets/knet.network"; }
script() { # WHERE DB: the backup script, as kiwi-modules writes it
    cat > "$W/$1/kiwi/backup.sh" <<S
#!/bin/bash
SERVICES[immich]="kn-immich kn-immich-db"
FROZEN[immich]="/data/$2"
SERVICES[paperless]="kn-paperless kn-paperless-db"
FROZEN[paperless]="/data/paperless"
SERVICES[sync]="kn-sync-db"
SERVICES[reverse-proxy]="kn-nginx"
before() { # MODULE
    case \$1 in
        immich)
            dump $2 || return 1
            ;;
        *) ;;
    esac
}
echo "backup.sh \$*"; [[ " \${BACKUP_FAILS:-} " != *" \$2 "* ]] || { echo "\${BACKUP_SAYS:-no server answers}"; exit 1; }
S
    chmod +x "$W/$1/kiwi/backup.sh"
}
echo services: > "$W/here/docker-compose.yml"; cp "$W/here/docker-compose.yml" "$W/bundle/"
ctr here kn-immich immich:3; ctr here kn-immich-db immich-pg:14; ctr here kn-paperless paperless:2; ctr here kn-paperless-db postgres:18
ctr here kn-sync-db postgres:18; ctr here kn-nginx nginx:1.27 'Label=kiwi.update.go-back=true'; net here 172.1.0.0
have immich:3 i3; have immich-pg:14 p14; have paperless:2 l2; have postgres:18 g18; have nginx:1.27 n27
runs kn-immich i3 immich:3; runs kn-immich-db sha256:p14 immich-pg:14; runs kn-paperless l2 paperless:2; runs kn-paperless-db g18 postgres:18
runs kn-sync-db g18 postgres:18; runs kn-nginx n27 nginx:1.27
script here pg14; script bundle pg19; touch "$W/here/kiwi/backup/last-success"
echo "set up v3" > "$W/here/kiwi/immich.sh"; echo "set up v4" > "$W/bundle/kiwi/immich.sh"; echo "only in v4" > "$W/bundle/kn-immich/new.conf"
echo "unit v3" > "$W/units/kn-immich-admin.service"; echo "unit v4" > "$W/bundle/host-units/kn-immich-admin.service"
KS_STACK_MODULES=(immich paperless sync reverse-proxy); KS_STACK_SERVICES=(kn-nginx kn-immich kn-immich-db kn-paperless kn-paperless-db kn-sync-db)
KS_STACK_QUADLETS=(kn-immich.container kn-immich-db.container kn-nginx.container kn-paperless.container kn-paperless-db.container kn-sync-db.container knet.network)
KS_STACK_FILES=(docker-compose.yml:0600 kiwi/backup.sh:0700 kiwi/immich.sh:0755 kn-immich/new.conf:0644); KS_STACK_UNITS=(kn-immich-admin.service)
KS_STACK_IMAGES=(immich:4 immich-pg:19 paperless:2 postgres:18 nginx:1.29)
KS_STACK_APPS=('immich|kn-immich kn-immich-db|kiwi/immich.sh kn-immich/new.conf|kn-immich-admin.service' 'paperless|kn-paperless kn-paperless-db||')
ctr bundle kn-nginx nginx:1.29 'Label=kiwi.update.go-back=true'
bundle() { # [IMMICH IMMICH-DB PAPERLESS-DB]: what the apply brings, else what runs
    ctr bundle kn-immich "${1:-immich:3}"; ctr bundle kn-immich-db "${2:-immich-pg:14}"; ctr bundle kn-paperless paperless:2
    ctr bundle kn-paperless-db "${3:-postgres:18}"; ctr bundle kn-sync-db postgres:18; net bundle "${NET:-172.1.0.0}"
}
go() { ks_stack_backup_first "$@"; echo "goes on"; }
eval "$*"
EOF
ab() { bash "$tmp/ab.sh" "$tmp/ab" "$@" 2>&1 || true; }
abi="say: kn-immich gets another image: immich:3 (i3) goes, immich:4 comes"
abd="say: kn-immich-db gets another image: immich-pg:14 (p14) goes, immich-pg:19 comes"
for rt in podman docker; do
    # The second container also needs its running tag back if the app backup fails.
    [[ $(ab "$rt" 'export BACKUP_FAILS=immich; bundle immich:4; have immich-pg:14 p15; go; cat "$(name immich-pg:14)"') == *"goes on
p14" ]]
    # nothing new; and the same image under another name, however often it is applied
    [[ $(ab $rt 'bundle; go') == "goes on" ]]
    [[ $(ab $rt 'have immich:3.4.3 i3; have docker.io/immich-pg:14 p14; bundle immich:3.4.3 docker.io/immich-pg:14; go') == "goes on" ]]
    # a new version of one: a backup of it, and of no other
    [[ $(ab $rt 'bundle immich:4 immich-pg:19; go; [[ ! -e $KS_WAITING ]]') == "$abi
say: a backup of immich first
backup.sh backup immich
goes on" ]]
    [[ $(ab $rt 'bundle immich:3 immich-pg:19; go' | head -n 1) == "$abd" ]]
    # another app still runs on the image it leaves (paperless and firefox-sync, both on postgres:18)
    [[ $(ab $rt 'bundle "" "" postgres:19; go') == "say: kn-paperless-db gets another image: postgres:18 (g18) goes, postgres:19 comes
say: a backup of paperless first
backup.sh backup paperless
goes on" ]]
    # no container of it right now (stopped): its unit says what it would start from
    [[ $(ab $rt 'rm "$W"/ctr.*; bundle immich:4; go' | sed -n 3p) == "backup.sh backup immich" ]]
    # a person's word, for one or for all; no backup ever; an app that leaves the machine
    [[ $(ab $rt 'KIWI_NO_BACKUP_FOR=immich; bundle immich:4; go') == "$abi
warn: immich gets its new version without a backup, as asked
goes on" ]]
    [[ $(ab $rt 'KIWI_UPDATE_NO_BACKUP=1; bundle immich:4; go') == "goes on" ]]
    [[ $(ab $rt 'rm "$W/here/kiwi/backup/last-success"; bundle immich:4; go' | tail -n 2) == "warn: no backup has worked on this machine yet: no backup before the new version of immich
goes on" ]]
    [[ $(ab $rt 'KS_STACK_MODULES=(paperless sync); KS_STACK_SERVICES=(kn-paperless); bundle immich:4; go') == "goes on" ]]
    # a container that a new version has no more
    [[ $(ab $rt 'KS_STACK_SERVICES=(kn-immich); bundle; rm "$W/bundle/quadlets/kn-immich-db.container"; sed -i "/^  kn-immich-db:/,/container_name/d" "$W/bundle/docker-compose.yml"; go' | sed -n 1,3p) == "say: kn-immich-db goes with the new version of its app
say: a backup of immich first
backup.sh backup immich" ]]
    # auto_update off: a newer image under the same name comes with the apply. It is asked for first, and once
    off='KS_STACK_AUTO_UPDATE=off; for i in immich_3=i3b immich-pg_14=p14 paperless_2=l2 postgres_18=g18; do echo "${i#*=}" > "$W/img/${i%=*}.new"; done; bundle'
    [[ $(ab $rt "$off"'; go; KS_STACK_IMAGES=(immich:3); ks_stack_pull') == "(pull immich:3)
say: kn-immich gets another image: immich:3 (i3) goes, immich:3 (i3b) comes
(pull paperless:2)
(pull postgres:18)
say: a backup of immich first
backup.sh backup immich
goes on
say: all 1 images are here (newer ones come with the update: kiwi-stack update)" ]]
    # A tag left on an earlier image must get its backup on the retry, even with automatic updates on.
    [[ $(ab $rt "$off"'; KS_STACK_AUTO_UPDATE=registry; echo immich:3 > "$W/etc/pull-pending"; go') == "(pull immich:3)
say: kn-immich gets another image: immich:3 (i3) goes, immich:3 (i3b) comes
say: a backup of immich first
backup.sh backup immich
goes on" ]]
    [[ $(ab $rt "$off"'; KS_STACK_ONLY=1; go') == "goes on" ]]                 # (only the stack changed: nothing is pulled)
    [[ $(ab $rt "$off"'; export BACKUP_FAILS=immich; go; cat "$W/img/immich_3"') == *"(tag i3 immich:3)
warn: immich stays on the version it runs: the backup before its new one failed. The rest goes on
goes on
i3" ]]
    # an app that is down for its disk gets no new version, and that fails no apply (a review, 24 Dec 2026)
    out=$(ab $rt "$off"'; export BACKUP_FAILS=immich BACKUP_SAYS="backup: immich: the disk of /mnt/x (LABEL=x) is not mounted. Nothing of it is stored until it is"
go >/dev/null 2>&1; cut -d" " -f1,3- "$KS_WAITING"; ks_stack_waits; ks_stack_verified; echo "the apply ends well"')
    [[ $out == "immich the disk of /mnt/x (LABEL=x) is not mounted
the apply ends well" ]] || { echo "an app that is down for its disk fails the apply ($rt): $out"; exit 1; }
    # the look stops at an app's first newer image: its others are not fetched either while it waits (its database took one at
    # its next restart, with no backup before it)
    [[ $(ab $rt "$off"'; echo p14b > "$W/img/immich-pg_14.new"; export BACKUP_FAILS=immich; go >/dev/null; KS_STACK_IMAGES=(immich:3 immich-pg:14 nginx:1.27)
echo n27b > "$W/img/nginx_1.27.new"; ks_stack_make_room() { :; }; ks_stack_pull >/dev/null; cat "$W/img/immich_3" "$W/img/immich-pg_14" "$W/img/nginx_1.27"' 2>&1 | grep -v "^(") == "i3
p14
n27b" ]] || { echo "an app that waits for its backup got another of its images ($rt)"; exit 1; }
    # its backup fails, however fresh the last good one is: it stays as it is on the machine, and the others get their new version
    out=$(ab $rt 'export BACKUP_FAILS=immich; bundle immich:4 immich-pg:19 postgres:19; echo kn-immich > "$KS_PENDING"; go
echo "services ${KS_STACK_SERVICES[*]}"; echo "files ${KS_STACK_FILES[*]}"; echo "images ${KS_STACK_IMAGES[*]}"; echo "units ${KS_STACK_UNITS[*]}"
ks_content stack/kiwi/immich.sh; ks_content unit/kn-immich-admin.service; ks_content stack/kiwi/backup.sh | grep -n "immich\]\|dump\|paperless\]"
for s in kn-immich kn-immich-db kn-paperless-db kn-sync-db; do ks_app_unit bundle "$KS_STACK_RUNTIME" "$W/here" $s | ks_unit_image; done
ks_content stack/docker-compose.yml | tail -n 3; echo "due: $(ks_stack_restart_due)"; ks_stack_restarted; cat "$KS_PENDING" "$W/etc/backup-pending"; cut -d" " -f1,3- "$KS_WAITING"; (KS_VERIFY_FAILED=1; ks_stack_verified) || true; ks_stack_waits')
    [[ $out == "$abi
say: kn-paperless-db gets another image: postgres:18 (g18) goes, postgres:19 comes
say: a backup of immich first
backup.sh backup immich
no server answers
warn: immich stays on the version it runs: the backup before its new one failed. The rest goes on
say: a backup of paperless first
backup.sh backup paperless
goes on
services kn-nginx kn-immich kn-immich-db kn-paperless kn-paperless-db kn-sync-db
files docker-compose.yml:0600 kiwi/backup.sh:0700 kiwi/immich.sh:0644
images immich:3 immich-pg:14 paperless:2 postgres:18 nginx:1.29
units kn-immich-admin.service
set up v3
unit v3
2:SERVICES[immich]=\"kn-immich kn-immich-db\"
3:FROZEN[immich]=\"/data/pg14\"
4:SERVICES[paperless]=\"kn-paperless kn-paperless-db\"
5:FROZEN[paperless]=\"/data/paperless\"
11:            dump pg14 || return 1
immich:3
immich-pg:14
postgres:19
postgres:18
networks:
  knet:
    subnet: 172.1.0.0
due: 
kn-immich
immich kn-immich kn-immich-db
immich no server answers
not up: the stack is not up: the containers named above are not running, or not healthy after what this apply did (kiwi-stack logs <name>). And immich waits for its backup and stays on the version it runs (no server answers). Without a backup, this once: KIWI_NO_BACKUP_FOR=APP
not up: immich waits for its backup and stays on the version it runs (no server answers). Without a backup, this once: KIWI_NO_BACKUP_FOR=APP" ]] || { echo "an app whose backup failed ($rt):"; echo "$out"; exit 1; }
    # the next apply: its backup works again, and nothing waits any more
    [[ $(ab $rt 'echo "immich 2026-12-01T00:00:00Z no server" > "$KS_WAITING"; bundle immich:4; go; ls "$W/etc"' | tail -n 1) == "goes on" ]]
    [[ $(ab $rt 'echo "immich 2026-12-01T00:00:00Z no server" > "$KS_WAITING"; export BACKUP_FAILS=immich; bundle immich:4; go; cat "$KS_WAITING"' | tail -n 1) == "immich 2026-12-01T00:00:00Z no server answers" ]]
    # what the last apply put there of it, where its new version has other containers and files
    [[ $(ab $rt 'export BACKUP_FAILS=immich; echo old > "$W/here/kiwi/old.sh"; echo "STACK_APPS=\"immich|kn-immich kn-immich-db|kiwi/old.sh|;paperless|x||\"" > "$KS_STACK_ENV"
KS_STACK_SERVICES=(kn-immich kn-immich-ml kn-nginx); KS_STACK_APPS=("immich|kn-immich kn-immich-ml|kiwi/immich.sh|kn-immich-admin.service"); KS_STACK_QUADLETS=(kn-immich.container kn-immich-ml.container)
ctr bundle kn-immich-ml ml:4; bundle immich:4; go >/dev/null; echo "${KS_STACK_SERVICES[*]}; ${KS_STACK_QUADLETS[*]}; ${KS_STACK_FILES[*]}; ${KS_STACK_UNITS[*]:-}"; ks_stack_app_lists') == "kn-immich kn-immich-db kn-nginx; "*"; docker-compose.yml:0600 kiwi/backup.sh:0700 kiwi/old.sh:0644 kn-immich/new.conf:0644; 
immich|kn-immich kn-immich-db|kiwi/old.sh|" ]]
    # it cannot stay as it is: its network changes with this apply, or the stack moves to another runtime. Then nothing is touched
    # (the question for a program comes right before the sentence, and only where it ends the apply)
    [[ $(ab $rt 'export BACKUP_FAILS=immich NET=172.9.0.0; bundle immich:4; go' | tail -n 2) == "kiwi-asks: without-backup immich
die: the backup before the new version of immich failed"*"The stack was not touched"*"KIWI_NO_BACKUP_FOR=immich" ]]
    [[ $(ab $rt 'export BACKUP_FAILS=immich; bundle immich:4; go "$KS_STACK_RUNTIME" "$W/here"' | tail -n 1) == "die: "* ]]
    [[ $(ab $rt 'export BACKUP_FAILS=immich; bundle immich:4; go') != *kiwi-asks* ]]
done
# (docker starts the whole stack anew: a compose file that would not do, or one that names the new image already, stops it)
[[ $(ab docker 'export BACKUP_FAILS=immich CONFIG_RC=1; bundle immich:4; go' | tail -n 1) == "die: "* ]]
[[ $(ab docker 'export BACKUP_FAILS=immich; runs kn-immich i2 immich:2; bundle immich:4; go' | tail -n 1) == "die: "* ]]
[[ $(ab podman 'bundle; KS_STACK_RUNTIME=docker; go podman "$W/here"' | head -n 1) == "say: kn-immich moves to docker, which takes its image anew" ]]
# with auto_update off a container whose name stands for a newer image restarts with the apply (podman); one that waits does not
[[ $(ab podman 'KS_STACK_AUTO_UPDATE=off; bundle; have immich:3 i3b; have immich-pg:14 p14b; KS_KEPT=(kn-immich-db); systemctl() { :; }; podman() { if [[ $1 == container ]]; then cut -d" " -f1 "$W/ctr.${*: -1}"; else engine "$@"; fi; }
ks_stack_images_now; echo "${KS_IMAGES_MOVED[*]}"; KS_STACK_AUTO_UPDATE=registry; ks_stack_images_now; echo "on: ${KS_IMAGES_MOVED[*]}"') == "say: a newer image under the name they had (auto_update is off, so this apply brings it): kn-immich
kn-immich
on: " ]]
# held restarts: a backup now, for a machine that restarts by itself, and another one with `kiwi-stack held`, each app for itself
[[ $(ab podman 'KS_HOLD_RESTARTS=1; bundle immich:4 "" postgres:19; go >/dev/null; cat "$W/etc/backup-pending"; bundle; go; ls "$W/etc"') == "immich kn-immich kn-immich-db
paperless kn-paperless kn-paperless-db
goes on" ]]
held=$(sed -n '/^[rs][ey][a-z]*_file() {/,/^}/p; /^starts_as() {/,/^}$/p; /^backup_held() {/,/^}$/p; /^held() {$/,/^}$/p' kiwi-stack | sed "s#/etc/kiwi-server#$tmp/ab/etc#g")
bh() { # RUNTIME [NAME=VALUE...]
    printf 'kn-immich\nkn-nginx\nkn-paperless-db\n' > "$tmp/ab/etc/restart-pending"; [[ -s $tmp/ab/etc/backup-pending ]] || printf 'immich kn-immich kn-immich-db\npaperless kn-paperless kn-paperless-db\n' > "$tmp/ab/etc/backup-pending"
    env "${@:2}" bash -c "set -euo pipefail; $held"'
STACK_RUNTIME=$1 STACK_DIR=$2 STACK_SERVICES="kn-immich kn-immich-db kn-nginx kn-paperless kn-paperless-db"
KS_QUADLET_DIR=${2%/*}/quadlets; podman() { [[ $1 == image && $2 == exists ]]; }
systemctl() { echo "systemctl $*"; }; host_units() { echo "units"; }; mesh_route() { :; }; leans() { return 1; }
rc=0; held || rc=$?; echo "rc $rc"' /usr/bin/true "$1" "$tmp/ab/here" 2>&1; }
ab podman true
[[ $(bh podman) == *"systemctl restart kn-immich.service"*"systemctl restart kn-paperless-db.service"*"units"*"rc 0" && ! -e $tmp/ab/etc/restart-pending && ! -e $tmp/ab/etc/backup-pending ]]
out=$(bh podman BACKUP_FAILS=immich)
[[ $out == *"the backup before the new version of immich failed"*"systemctl restart kn-nginx.service
systemctl restart kn-paperless-db.service"*"Still held: immich,"*"rc 1" && $out != *"restart kn-immich"* ]]
[[ $(cat "$tmp/ab/etc/restart-pending" "$tmp/ab/etc/backup-pending") == "kn-immich
immich kn-immich kn-immich-db" ]]
[[ $(bh docker BACKUP_FAILS=immich) != *systemctl* && -s $tmp/ab/etc/restart-pending ]]
[[ $(bh podman BACKUP_FAILS=immich KIWI_NO_BACKUP_FOR=immich) == *"immich: without a backup, as asked"*"restart kn-immich.service"*"rc 0" ]]
# A new site gives every container of the machine another name (an AddHost line in its quadlet).
# That alone restarts nothing: the names are written into the running container's hosts file, in
# place. A quadlet that changed in anything else restarts as before; names an apply could not hand
# over (it ended before) become a restart at the next one.
mkdir -p "$tmp/nm/q" "$tmp/nm/etc"
printf '[Container]\nImage=a\nAddHost=cloud.m.home:172.128.0.5\nAddHost=gone.m.home:172.128.0.5\nIP=172.128.0.9\n' > "$tmp/nm/q/kn-app.container"
printf '[Container]\nImage=b\nAddHost=cloud.m.home:172.128.0.5\n' > "$tmp/nm/q/kn-other.container"
printf '127.0.0.1\tlocalhost\n172.128.0.5\tcloud.m.home\n172.128.0.5\tgone.m.home\n172.128.0.9\tkn-app\n' > "$tmp/nm/hosts"
inode=$(stat -c %i "$tmp/nm/hosts")
out=$(KS_QUADLET_DIR=$tmp/nm/q KS_PENDING=$tmp/nm/etc/restart-pending KS_PENDING_NAMES=$tmp/nm/etc/names-pending KS_PENDING_UNITS=$tmp/nm/etc/units-pending KS_SYSTEMD_DIR=$tmp/nm/units HOSTS=$tmp/nm/hosts bash -c '
set -euo pipefail
. ./lib.sh
ks_say() { echo "say: $*"; }
ks_replace() { mv "$1" "$2"; }
systemctl() { [[ $1 == is-active ]]; }
podman() { [[ $4 == kn-app ]] && echo "$HOSTS"; }
KS_STACK_DIR=/nonexistent; KS_STACK_FILES=(); KS_STACK_UNITS=(); KS_STACK_QUADLETS=(kn-app.container kn-other.container); KS_STACK_SERVICES=(kn-app kn-other)
ks_stack_remember
sed -i "s/^AddHost=gone.m.home.*/AddHost=vault.m.home:172.128.0.5/" "$KS_QUADLET_DIR/kn-app.container"
printf "%s\n" "Environment=TZ=UTC" "AddHost=vault.m.home:172.128.0.5" >> "$KS_QUADLET_DIR/kn-other.container"
ks_stack_compare
ks_stack_note_pending
echo "changed: ${KS_CHANGED[*]##*/}; names only: ${KS_NAMES_ONLY[*]##*/}; noted: $(cat "$KS_PENDING_NAMES")"
echo "due: $(ks_stack_restart_due | tr "\n" " ")"
ks_stack_names_now
echo "failed: ${KS_NAMES_FAILED[*]:-none}; noted still: $([[ -e $KS_PENDING_NAMES ]] && echo yes || echo no)"
# an apply that ended before it handed the names over: the next one restarts that container
echo kn-app > "$KS_PENDING_NAMES"; rm -f "$KS_PENDING"; KS_NAMES_ONLY=(); KS_CHANGED=()
ks_stack_note_pending
echo "after a cut-off run, due: $(ks_stack_restart_due | tr "\n" " ")"')
[[ $out == "changed: kn-other.container; names only: kn-app.container; noted: kn-app
due: kn-other 
say: 1 container(s) took the machine's new names without a restart
failed: none; noted still: no
after a cut-off run, due: kn-app " ]]
[[ $(cat "$tmp/nm/hosts") == $'127.0.0.1\tlocalhost\n172.128.0.9\tkn-app\n172.128.0.5\tcloud.m.home\n172.128.0.5\tvault.m.home' ]]
[[ $(stat -c %i "$tmp/nm/hosts") == "$inode" ]]                   # written in place: the container sees it
# A quadlet that names its image by another name, and is the same in everything else, restarts nothing when that name points
# at the image its container runs: the unit is written and read, the container goes on (a control node's unit named its
# image …:2 at one apply and …:2.415.0 at the next, the same image: its page was away for a second each time, and the log of
# the job that ran was gone, 22 Dec 2026). Another image, a name that is not on the machine, a container that does not run
# and any other difference restart as before. One an apply did not get to judge (it ended before) is judged by the next.
mkdir -p "$tmp/im/q" "$tmp/im/etc"
for s in kn-control=registry.example/control:2 kn-app=app:1 kn-new=new:1 kn-both=both:1 kn-named=named:1 kn-down=down:1; do
    printf '[Container]\nImage=%s\nAddHost=cloud.m.home:172.128.0.5\nVolume=/data:/data\n\n[Install]\nWantedBy=kiwi-stack.target\n' "${s#*=}" > "$tmp/im/q/${s%%=*}.container"
done
printf '127.0.0.1\tlocalhost\n172.128.0.5\tcloud.m.home\n' > "$tmp/im/hosts"
out=$(KS_QUADLET_DIR=$tmp/im/q KS_PENDING=$tmp/im/etc/restart-pending KS_PENDING_NAMES=$tmp/im/etc/names-pending KS_PENDING_UNITS=$tmp/im/etc/units-pending KS_PENDING_IMAGES=$tmp/im/etc/images-pending KS_SYSTEMD_DIR=$tmp/im/units HOSTS=$tmp/im/hosts bash -c '
set -euo pipefail
. ./lib.sh
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
ks_say() { echo "say: $*"; }
ks_replace() { mv "$1" "$2"; }; ks_reload() { :; }
systemctl() { [[ $1 == is-active && $3 != kn-down.service ]]; }
podman() {      # the image each name points at on the machine, and the one each container was made from
    case "$1 $2" in
        "image inspect") case $5 in
            registry.example/control:2|registry.example/control:2.4.0) echo c1 ;; app:1) echo a1 ;; app:2) echo a2 ;;
            new:3) echo x2 ;; both:1|both:2) echo b1 ;; named:1|named:latest) echo n1 ;; down:1|down:2) echo d1 ;; *) return 125 ;; esac ;;
        "container inspect") case $5 in
            kn-control) echo c1 ;; kn-app) echo a1 ;; kn-new) echo x1 ;; kn-both) echo b1 ;; kn-named) echo n1 ;; *) return 125 ;; esac ;;
        "image exists") podman image inspect -f x "$3" >/dev/null ;;
        "inspect -f") echo "$HOSTS" ;;
    esac
}
q=$KS_QUADLET_DIR; name() { sed -i "s|^Image=.*|Image=$2|" "$q/$1.container"; }
KS_STACK_RUNTIME=podman KS_STACK_DIR=/nonexistent; KS_STACK_FILES=(); KS_STACK_UNITS=()
KS_STACK_SERVICES=(kn-control kn-app kn-new kn-both kn-named kn-down); KS_STACK_QUADLETS=("${KS_STACK_SERVICES[@]/%/.container}")
ks_stack_remember
name kn-control registry.example/control:2.4.0; name kn-app app:2; name kn-new new:2; name kn-down down:2
name kn-both both:2; sed -i "s|^Volume=.*|Volume=/other:/data|" "$q/kn-both.container"
name kn-named named:latest; sed -i "s|^AddHost=.*|AddHost=vault.m.home:172.128.0.5|" "$q/kn-named.container"
ks_stack_compare
ks_stack_note_pending
echo "changed: ${KS_CHANGED[*]##*/}; image name only: ${KS_IMAGE_ONLY[*]##*/}; names only: ${KS_NAMES_ONLY[*]##*/}"
echo "noted: $(tr "\n" " " < "$KS_PENDING_IMAGES")"
mapfile -t due < <(ks_stack_restart_due); echo "due: ${due[*]}"
ks_stack_names_now
( KS_PULL_RESULT[new:2]=no-space; KS_PULL_MISSING=(new:2)
  ks_pull_waits >/dev/null 2>&1
  ks_stack_images_now "${due[@]}"
  echo "another image: ${KS_IMAGES_MOVED[*]}; noted still: $(cat "$KS_PENDING_IMAGES"); to restart: $(paste -sd" " "$KS_PENDING")" )
# an apply that ended before it judged them: the next one does (one that left the stack since is nobody to judge)
printf "%s\n" kn-control kn-app kn-gone > "$KS_PENDING_IMAGES"; rm -f "$KS_PENDING"
ks_stack_remember; ks_stack_compare; ks_stack_note_pending; ks_stack_images_now
echo "after a cut-off run, another image: ${KS_IMAGES_MOVED[*]}"
# one that restarts anyway (a file it mounts changed) is not judged, and is not restarted twice
ks_stack_remember; name kn-control registry.example/control:2; ks_stack_compare; ks_stack_note_pending
ks_stack_images_now kn-control; echo "due already, another image: ${KS_IMAGES_MOVED[*]:-none}"
# auto_update off: the apply is how images change, and it pulled the newer ones under the names they had. A container that
# runs an earlier one restarts, whether its unit changed or not; one that does not run is not started for it, and one that
# is due anyway is not named twice. With auto_update on that is for kiwi-stack update, which makes its backup first
name kn-app app:1; name kn-new new:3; ks_stack_remember; ks_stack_compare; ks_stack_note_pending; rm -f "$KS_PENDING"
ks_stack_images_now; echo "on, newer under the same name: ${KS_IMAGES_MOVED[*]:-none}"
KS_STACK_AUTO_UPDATE=off
ks_stack_images_now; echo "off, newer under the same name: ${KS_IMAGES_MOVED[*]:-none}; to restart: $(tr "\n" " " < "$KS_PENDING")"
rm -f "$KS_PENDING"; ks_stack_images_now kn-new; echo "off, due already: ${KS_IMAGES_MOVED[*]:-none}"
KS_KEPT=(kn-new); ks_stack_images_now; echo "off, its app waits for its backup: ${KS_IMAGES_MOVED[*]:-none}"; KS_KEPT=()
name kn-new new:2; ks_stack_images_now 2>"$q/why"; grep -q "kn-new waits for new:2" "$q/why"; echo "off, no image under its name here (the pull failed): ${KS_IMAGES_MOVED[*]:-none}"; name kn-new new:3
# docker: nothing to judge here (ks_docker_up compares the images there)
KS_STACK_RUNTIME=docker; ks_stack_images_now; echo "docker: ${KS_IMAGES_MOVED[*]:-none}"
if ks_stack_runs_image kn-control registry.example/control:2; then echo "judged on docker"; fi')
[[ $out == "changed: kn-both.container; image name only: kn-control.container kn-app.container kn-new.container kn-named.container kn-down.container; names only: kn-named.container
noted: kn-app kn-control kn-down kn-named kn-new 
due: kn-both
say: 1 container(s) took the machine's new names without a restart
say: left as they run, their image has another name and is the same: kn-control kn-named
another image: kn-app kn-down; noted still: kn-new; to restart: kn-app kn-both kn-down
say: left as they run, their image has another name and is the same: kn-control
after a cut-off run, another image: kn-app
due already, another image: none
on, newer under the same name: none
say: a newer image under the name they had (auto_update is off, so this apply brings it): kn-new
off, newer under the same name: kn-new; to restart: kn-new 
off, due already: none
off, its app waits for its backup: none
not updated yet: new:2
off, no image under its name here (the pull failed): none
docker: none" ]] || { echo "an image under another name:"; echo "$out"; exit 1; }
[[ $(cat "$tmp/im/hosts") == $'127.0.0.1\tlocalhost\n172.128.0.5\tvault.m.home' ]]      # (and its new names reached it)
# A file that is there already as it should be is left alone (the same inode: a container has it
# mounted), one whose content or mode differs is replaced; a unit that did not change costs no
# reload of systemd
out=$(bash -c '
set -euo pipefail
. ./lib.sh
d=$1; reloads=0
systemctl() { [[ $1 == daemon-reload ]] && reloads=$((reloads + 1)); return 0; }
ks_parent_dir() { mkdir -p "$(dirname "$1")"; }
me=$(id -un):$(id -gn)
ks_write "$d/f" 0644 "$me" <<<one; a=$(stat -c %i "$d/f"); echo "wrote $KS_WROTE"
ks_write "$d/f" 0644 "$me" <<<one; echo "wrote $KS_WROTE same inode $([[ $(stat -c %i "$d/f") == "$a" ]] && echo yes || echo no)"
ks_write "$d/f" 0644 "$me" <<<two; echo "wrote $KS_WROTE"
ks_write "$d/f" 0600 "$me" <<<two; echo "wrote $KS_WROTE mode $(stat -c %a "$d/f")"
KS_SYSTEMD_DIR=$d/units
# units are root'"'"'s; here they are written as this user, the rest of ks_unit is the real one
ks_write() { mkdir -p "$(dirname "$1")"; cat > "$1.tmp"; ks_put "$1.tmp" "$1" "${2:-0644}" "$me"; }
ks_unit a.service <<<"[Unit]"; ks_unit a.service <<<"[Unit]"; ks_unit a.service <<<"[Unit] "
echo "reloads $reloads"' _ "$tmp/put")
[[ $out == $'wrote 1\nwrote 0 same inode yes\nwrote 1\nwrote 1 mode 600\nreloads 2' ]]
# The stack's units start again when a file of theirs changed (the unit, a script it runs, a file
# beside it of the same name), when the stack started from nothing, when an earlier apply ended
# before they ran, and one by one when a unit is not fine. A change elsewhere in the stack, a
# restarted container, leaves them as they run. A changed host-side file no unit claims starts all.
mkdir -p "$tmp/un/units" "$tmp/un/stack/kiwi/env" "$tmp/un/stack/kiwi/backup"
printf '[Service]\nExecStart=/bin/sh %s/un/stack/kiwi/gw.sh start\n' "$tmp" > "$tmp/un/units/kn-gateway.service"
printf '[Service]\nExecStart=/usr/bin/bash %s/un/stack/kiwi/cloud-accounts.sh\n' "$tmp" > "$tmp/un/units/kn-cloud-accounts.service"
printf '[Service]\nExecStart=%s/un/stack/kiwi/backup.sh backup\n' "$tmp" > "$tmp/un/units/kn-backup.service"
printf '[Timer]\nOnCalendar=daily\n' > "$tmp/un/units/kn-backup.timer"
printf '[Service]\nExecStart=/bin/true\n' > "$tmp/un/units/kn-broken.service"
out=$(KS_PENDING=$tmp/un/restart-pending bash -c '
set -euo pipefail
. ./lib.sh
KS_SYSTEMD_DIR=$1/units; KS_STACK_DIR=$1/stack
# as in the role: its error trap, inherited by subshells. A unit that names no script must not trip it
# (it fires in the subshell that feeds a loop, so its word goes to a file, not to the loop)
trap '"'"'echo "$BASH_COMMAND" >> "$KS_SYSTEMD_DIR/../trapped"; exit 1'"'"' ERR
set -E
ks_say() { echo "say: $*"; }
ks_warn() { echo "warn: $*"; }
systemctl() {
    case $1 in
        enable) return 0 ;;
        is-active) [[ $3 != kn-broken.service && $3 != kn-backup.service ]] ;;
        show) echo "Result=exit-code"; echo "ExecMainStatus=1"; echo "ExecMainExitTimestampMonotonic=5" ;;
        restart) echo "restart ${*: -1}" ;;
    esac
}
KS_STACK_UNITS=(kn-gateway.service kn-cloud-accounts.service kn-backup.service kn-backup.timer kn-broken.service)
run() { echo "-- $1"; shift; KS_CHANGED=("$@"); ks_stack_units_start 0 | grep -v "^say:" || true; }
run "nothing changed"
run "a container'"'"'s files changed" "$KS_STACK_DIR/kiwi/env/kn-vault.env" /etc/containers/systemd/kn-vault.container
run "the sign-in set-up'"'"'s settings changed" "$KS_STACK_DIR/kiwi/cloud-accounts.env"
run "the gateway'"'"'s unit changed" "$KS_SYSTEMD_DIR/kn-gateway.service"
echo "-- and the same through the apply'"'"'s own note of it"; KS_STACK_FILES=(); KS_STACK_QUADLETS=(); KS_STACK_SERVICES=()
KS_CHANGED=("$KS_STACK_DIR/kiwi/gw.sh"); ks_stack_note_pending; ks_stack_units_start 0 | grep -v "^say:" || true
run "the backup'"'"'s settings changed" "$KS_STACK_DIR/kiwi/backup/restic.env"
run "a host-side file no unit names" "$KS_STACK_DIR/kiwi/something-new.conf"
echo "-- from nothing"; KS_CHANGED=(); ks_stack_units_start 1 | grep -c "^restart"
echo "-- an earlier apply ended before its units ran"; : > "$(ks_pending_units)"; KS_STACK_FILES=(); KS_STACK_QUADLETS=(); KS_STACK_SERVICES=()
ks_stack_note_pending; ks_stack_units_start 0 | grep -c "^restart"
echo "marker left: $([[ -e $(ks_pending_units) ]] && echo yes || echo no)"
# the ones that say Before=kiwi-stack.service start before the containers, and not a second time after them
printf "[Unit]\nBefore=docker.service kiwi-stack.service\n[Service]\nExecStart=/usr/bin/bash $KS_STACK_DIR/kiwi/way.sh watch\n" > "$KS_SYSTEMD_DIR/kn-way.service"
KS_STACK_UNITS=(kn-gateway.service kn-way.service); KS_UNITS_WERE_PENDING=0
both() { echo "-- $1"; shift; KS_CHANGED=("$@"); ks_stack_units_before; echo "containers"; ks_stack_units_start "${WHOLE:-0}" | grep -v "^say:" || true; }
both "before: nothing changed"
both "before: its script changed, and the gateway'"'"'s" "$KS_STACK_DIR/kiwi/way.sh" "$KS_STACK_DIR/kiwi/gw.sh"
WHOLE=1; both "before: and the stack from nothing" "$KS_STACK_DIR/kiwi/way.sh"
WHOLE=0; KS_UNITS_WERE_PENDING=0; rm -f "$(ks_pending_units)"
# while something waits for the update window, the units wait too, but not these: they ran, and a later apply leaves them alone
held() { echo "-- held: $1"; shift; KS_CHANGED=("$@"); KS_HELD=1; ks_stack_note_pending; ks_stack_units_before; ks_stack_units_after 0; }
held "the gateway'"'"'s script changed" "$KS_STACK_DIR/kiwi/gw.sh"
held "nothing changed"
held "its own script changed" "$KS_STACK_DIR/kiwi/way.sh"
held "nothing changed"
echo "-- held: an apply that was cut off before its units ran"; KS_CHANGED=("$KS_STACK_DIR/kiwi/gw.sh"); ks_stack_note_pending
held "the one after it"
echo "-- and one that holds nothing"; KS_HELD=0; ks_stack_note_pending; ks_stack_units_before; ks_stack_units_after 0 | grep -v "^say:"
echo "marker left: $([[ -e $(ks_pending_units) ]] && echo yes || echo no)"
' _ "$tmp/un")
# a unit a part cannot do without, and that did not start: the apply says so at its end, with an exit of its own
needed=$(bash -c '
set -eEuo pipefail
. ./lib.sh; KS_SYSTEMD_DIR=$1
systemctl() { case $1 in is-active) [[ $3 != kn-broken.service && $3 != kn-ports.service ]] || (( ${UP:-0} )) ;; show) echo "Result=exit-code"; echo "ExecMainStatus=1"; echo "ExecMainExitTimestampMonotonic=5" ;; esac; }
printf "[Service]\nExecStart=true\n[X-Kiwi]\nNeeded=yes\n" > "$1/kn-ports.service"; printf "[Service]\nExecStart=true\n" > "$1/kn-broken.service"
trap "echo trapped" ERR
KS_STACK_UNITS=(kn-broken.service kn-ports.service kn-gone.service); KS_VERIFY_FAILED=0
( ks_stack_verified ) 2>&1 && rc=0 || rc=$?; echo "exit $rc"
UP=1; ks_stack_verified; echo "up: fine"
UP=0; KS_STACK_UNITS=(kn-broken.service); ks_stack_verified; echo "one it can do without: fine"
# while restarts are held, a new one that starts after the containers waits with them; one that comes before them was started
printf "[Service]\nExecStart=true\n[X-Kiwi]\nNeeded=yes\n" > "$1/kn-new.service"; printf "[Unit]\nBefore=kiwi-stack.service\n[X-Kiwi]\nNeeded=yes\n" > "$1/kn-first.service"
systemctl() { [[ $1 == show ]] && { echo "Result=success"; echo "ExecMainStatus=0"; echo "ExecMainExitTimestampMonotonic=0"; }; }
KS_HELD=1; KS_STACK_UNITS=(kn-new.service); ks_stack_verified; echo "held, not started yet: fine"
KS_STACK_UNITS=(kn-new.service kn-first.service); ( ks_stack_verified ) 2>&1 && rc=0 || rc=$?; echo "exit $rc"
KS_HELD=0; ( ks_stack_verified ) 2>&1 && rc=0 || rc=$?; echo "exit $rc"
# one that only waited for another: the journal to look at is the one of the unit that failed
systemctl() { case $1 in show) echo "Result=success"; echo "ExecMainStatus=0"; echo "ExecMainExitTimestampMonotonic=0" ;; is-failed) [[ $3 == kn-first.service ]] ;; *) return 1 ;; esac; }
( ks_stack_verified ) 2>&1 || true
' _ "$tmp/un")
[[ $needed == "error: did not start: kn-ports.service. The rest of this apply is done. Why: journalctl -u kn-ports.service
exit 76
up: fine
one it can do without: fine
held, not started yet: fine
error: did not start: kn-first.service. The rest of this apply is done. Why: journalctl -u kn-first.service
exit 76
error: did not start: kn-new.service kn-first.service. The rest of this apply is done. Why: journalctl -u kn-new.service
exit 76
error: did not start: kn-new.service kn-first.service. The rest of this apply is done. Why: journalctl -u kn-first.service" ]] || { echo "a needed unit that did not start: $needed"; exit 1; }
if [[ -s $tmp/un/trapped ]]; then echo "the role's error trap fired while the units were judged: $(sort -u "$tmp/un/trapped" | tr '\n' ' ')"; exit 1; fi
[[ $out == "-- nothing changed
restart kn-broken.service
-- a container's files changed
restart kn-broken.service
-- the sign-in set-up's settings changed
restart kn-cloud-accounts.service
restart kn-broken.service
-- the gateway's unit changed
restart kn-gateway.service
restart kn-broken.service
-- and the same through the apply's own note of it
restart kn-gateway.service
restart kn-broken.service
-- the backup's settings changed
restart kn-backup.service
restart kn-broken.service
-- a host-side file no unit names
restart kn-gateway.service
restart kn-cloud-accounts.service
restart kn-backup.service
restart kn-backup.timer
restart kn-broken.service
-- from nothing
5
-- an earlier apply ended before its units ran
5
marker left: no
-- before: nothing changed
containers
-- before: its script changed, and the gateway's
restart kn-way.service
containers
restart kn-gateway.service
-- before: and the stack from nothing
restart kn-way.service
containers
restart kn-gateway.service
restart kn-way.service
-- held: the gateway's script changed
-- held: nothing changed
-- held: its own script changed
restart kn-way.service
-- held: nothing changed
-- held: an apply that was cut off before its units ran
-- held: the one after it
restart kn-way.service
-- and one that holds nothing
restart kn-gateway.service
marker left: no" ]] || { echo "the stack's units:"; echo "$out"; exit 1; }
for f in ks_stack_apply ks_stack_parts; do      # after systemd read them, and before anything of the stack is pulled or starts
    [[ $(sed -n "/^$f() {/,/^}/p" lib.sh | grep -o "ks_reload all\|ks_stack_units_before\|ks_stack_pull\|kiwi-stack up\|ks_docker_up\|restart kiwi-stack.service" | uniq | head -n 2 | tr '\n' ,) \
        == "ks_reload all,ks_stack_units_before," ]] || { echo "$f must start the units that come before the containers first"; exit 1; }
done
# An apply that changes nothing restarts, reloads and rewrites nothing (kiwi-server's backlog 269). systemd-resolved
# restarts only for a setting it has not read; the kernel's settings and modules files are written whole and only when
# they differ; the home network's rules are loaded only when they differ or are not loaded; the network's CA goes into
# the trust store once. Each said only when it was done.
out=$(KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
R=$KS_TMP/unchanged; mkdir -p "$R/state" "$R/etc"; me=$(id -un):$(id -gn); log=$R/log; : > "$log"
ks_say() { echo "say: ${*%% (*}"; }
ks_write() { mkdir -p "$R$(dirname "$1")"; cat > "$R$1.tmp"; ks_put "$R$1.tmp" "$R$1" "${2:-0644}" "$me"; echo "write $1 $KS_WROTE" >> "$log"; }
install() { :; }; modprobe() { :; }; sysctl() { echo "sysctl $*" >> "$log"; }
systemctl() { case $1 in is-active) return 0 ;; *) echo "systemctl $*" >> "$log" ;; esac; }
did() { grep -v "^write .* 0$" "$log" | tr "\n" ";" || true; : > "$log"; }
echo "-- systemd-resolved"
KS_RESOLVED_OWN=/etc/systemd/resolved.conf.d/90-kiwi-stack.conf KS_RESOLV_CONF=$R/etc/resolv.conf
ss() { cat "$R/listening" 2>/dev/null || true; }
KS_STACK_NO_RESOLVED_STUB=1 KS_STACK_DNS_IP=172.128.0.2
ks_resolved_setup; did; echo
ks_resolved_setup; echo "again: $(did)"
echo "UNCONN 0 0 127.0.0.53%lo:53 0.0.0.0:*" > "$R/listening"; ks_resolved_setup >/dev/null; echo "its listener is still there: $(did)"; rm "$R/listening"
rm "$KS_RESOLV_CONF"; ks_resolved_setup >/dev/null; echo "its resolv.conf is another: $(did)"
KS_STACK_NO_RESOLVED_STUB=0; ks_resolved_setup >/dev/null; echo "another setting: $(did)"; ks_resolved_setup; echo "again: $(did)"
echo "-- the kernel"
KS_STACK_RUNTIME=docker KS_STACK_NO_RESOLVED_STUB=0 KS_STACK_DNS_IP= KS_STACK_KMODS=(wireguard) KS_STACK_SYSCTL=(net.ipv4.ip_forward=1)
ks_resolved_setup() { :; }; systemctl() { case $1 in is-active) return 1 ;; *) echo "systemctl $*" >> "$log" ;; esac; }
ks_stack_host_prep; did; echo; ks_stack_host_prep; echo "again: $(did)"
KS_STACK_RUNTIME=podman KS_STACK_MESH_SUBNET=10.8.0.0/16 KS_STACK_MESH_VIA=172.128.0.3
ks_firewall_trust_mesh; did; echo; ks_firewall_trust_mesh; echo "again: $(did)"
echo "-- the rules of the home network"
KS_LAN_FILE=$R/etc/lan.nft KS_STACK_LAN_RULES=("192.168.1.0/24 all" "192.168.20.0/24 tcp:443")
# (the table as the kernel has it: what was loaded last, until someone changes it there)
nft() { case "$1 ${2:-}" in "-s list") cat "$R/loaded" 2>/dev/null ;; "-c -f") return 0 ;; "-f "*) echo "nft $*" >> "$log"; grep -v "^delete\|^table inet kiwi_lan$" "$2" > "$R/loaded" ;; esac; }
ks_unit() { cat > /dev/null; }; ks_enable() { :; }
ks_firewall_lan; did | sed "s|$R||g"; echo; ks_firewall_lan; echo "again: $(did)"
rm "$R/loaded"; ks_firewall_lan >/dev/null; echo "not loaded any more: $(did | sed "s|$R||g")"
printf "%s\n" "table inet kiwi_lan {" "}" > "$R/loaded"; ks_firewall_lan >/dev/null; echo "emptied by someone, the table still there: $(did | sed "s|$R||g")"
sed -i "/192.168.20.0/d" "$R/loaded"; ks_firewall_lan >/dev/null; echo "a rule taken out by hand: $(did | sed "s|$R||g")"
rm "$KS_LAN_FILE.loaded"; ks_firewall_lan >/dev/null; echo "an apply cut off before it loaded them: $(did | sed "s|$R||g")"
ks_firewall_lan; echo "again: $(did)"
KS_STACK_LAN_RULES=("192.168.1.0/24 all"); ks_firewall_lan >/dev/null; echo "other rules: $(did | sed "s|$R||g")"
echo "-- the CA"
KS_STATE_DIR=$R/state; declare -A KS_FILES=([ca_cert]="$(printf one | base64)")
ks_file() { KS_WROTE=$KS_WROTE_NEXT; }; ks_is_debian() { return 0; }; ks_apt() { :; }
KS_CA_TRUST=$R/ca-trust KS_CA_BUNDLE=$R/certs/ca.crt; mkdir -p "$R/certs"
update-ca-trust() { echo "trust store" >> "$log"; (( ! ${rc:-0} )) || return "$rc"; echo cert > "$KS_CA_BUNDLE"; [[ ! -d $KS_CA_TRUST ]] || fill; }; update-ca-certificates() { update-ca-trust; }
fill() { mkdir -p "$KS_CA_TRUST"/extracted/{openssl,pem/directory-hash}; for f in $certs; do echo cert > "$KS_CA_TRUST/extracted/$f"; done; }
certs="openssl/ca-bundle.trust.crt pem/tls-ca-bundle.pem pem/directory-hash/One_Root.pem pem/directory-hash/Two_Root.pem"
sync() { [[ $* != *-f* ]] || echo "sync $* before the mark $(cat "$KS_STATE_DIR/ca.trusted" 2>/dev/null | cut -c1-4)" | sed "s|$R||g" >> "$log"; (( ! ${lost:-0} )) || { echo "sync: Input/output error"; return 1; }; }
KS_WROTE_NEXT=1; ks_trust_ca; did; echo; KS_WROTE_NEXT=0; ks_trust_ca; echo "again: $(did)"
rm "$KS_STATE_DIR/ca.trusted"; ks_trust_ca >/dev/null; echo "cut off before the trust store had it: $(did)"
KS_FILES[ca_cert]=$(printf two | base64); rc=1; ks_trust_ca >/dev/null 2>&1; echo "another CA, and the trust store fails: $(did) $(ls "$KS_STATE_DIR")"
rc=0; ks_trust_ca >/dev/null; echo "the next apply: $(did)"; ks_trust_ca; echo "again: $(did)"
: > "$KS_CA_BUNDLE"; ks_trust_ca; echo "its bundle empty after a power cut: $(did)"; ks_trust_ca; echo "again: $(did)"
rm "$KS_CA_BUNDLE"; ks_trust_ca >/dev/null; echo "its bundle gone: $(did)"
echo "-- the CA on Fedora"
rm "$KS_STATE_DIR/ca.trusted"; mkdir -p "$KS_CA_TRUST/source/anchors"
KS_WROTE_NEXT=1; ks_trust_ca; did; echo; KS_WROTE_NEXT=0; ks_trust_ca; echo "again: $(did)"
for c in $certs; do : > "$KS_CA_TRUST/extracted/$c"; ks_trust_ca; echo "$c empty: $(did)"; done; ks_trust_ca; echo "again: $(did)"
: > "$KS_CA_TRUST/extracted/pem/objsign-ca-bundle.pem"; ks_trust_ca; echo "one that may be empty: $(did)"
rm "$KS_CA_TRUST/extracted/pem/tls-ca-bundle.pem"; ks_trust_ca >/dev/null; echo "the bundle gone: $(did)"
rm "$KS_STATE_DIR/ca.trusted"; lost=1; ks_trust_ca 2>/dev/null; echo "not on the disk, no mark: $(did) $(ls "$KS_STATE_DIR")"
lost=0; ks_trust_ca >/dev/null; did >/dev/null; : > "$KS_CA_TRUST/extracted/pem/tls-ca-bundle.pem"; lost=1; ks_trust_ca 2>&1; echo "emptied, made again and not on the disk, no mark: $(did) $(ls "$KS_STATE_DIR")"
lost=0; fill() { :; }; : > "$KS_CA_TRUST/extracted/pem/tls-ca-bundle.pem"; ks_trust_ca 2>/dev/null; echo "made, and empty all the same, no mark: $(did) $(ls "$KS_STATE_DIR")"
KS_HOSTNAME=pear KS_TIMEZONE=UTC; hostname() { echo pear; }; timedatectl() { :; }; ks_apt_proxy() { :; }; ks_apt_fresh() { echo "apt" >> "$log"; }; ks_trust_ca() { echo "the store" >> "$log"; }
ks_base; echo "a new machine: $(did)"; : > "$KS_STATE_DIR/ca.trusted"; ks_base; echo "one that has the store, looked at before apt needs it: $(did)"' 2>&1) || { echo "an apply that changes nothing ended early:"; echo "$out"; exit 1; }
[[ $out == "-- systemd-resolved
say: systemd-resolved: the host resolves through this stack's Pi-hole at 172.128.0.2 while the stack runs
write /etc/systemd/resolved.conf.d/90-kiwi-stack.conf 1;systemctl restart systemd-resolved;
again: 
its listener is still there: systemctl restart systemd-resolved;
its resolv.conf is another: systemctl restart systemd-resolved;
another setting: write /etc/systemd/resolved.conf.d/90-kiwi-stack.conf 1;systemctl restart systemd-resolved;
again: 
-- the kernel
write /etc/modules-load.d/kiwi-wireguard.conf 1;write /etc/sysctl.d/90-kiwi-stack.conf 1;sysctl -q -w net.ipv4.ip_forward=1;
again: sysctl -q -w net.ipv4.ip_forward=1;
write /etc/modules-load.d/kiwi-br_netfilter.conf 1;write /etc/sysctl.d/91-kiwi-mesh.conf 1;sysctl -q -w net.bridge.bridge-nf-call-iptables=1;
again: sysctl -q -w net.bridge.bridge-nf-call-iptables=1;
-- the rules of the home network
say: the groups of the home network: 2 kept on this machine
nft -f /etc/lan.nft.new;
again: 
not loaded any more: nft -f /etc/lan.nft.new;
emptied by someone, the table still there: nft -f /etc/lan.nft.new;
a rule taken out by hand: nft -f /etc/lan.nft.new;
an apply cut off before it loaded them: nft -f /etc/lan.nft.new;
again: 
other rules: nft -f /etc/lan.nft.new;
-- the CA
say: fleet CA trusted
trust store;sync -f -- /certs before the mark ;
again: 
cut off before the trust store had it: trust store;sync -f -- /certs before the mark ;
another CA, and the trust store fails: trust store; 
the next apply: trust store;sync -f -- /certs before the mark ;
again: 
say: the system's CA certificates were missing or empty: made again
its bundle empty after a power cut: trust store;sync -f -- /certs before the mark ;
again: 
its bundle gone: trust store;sync -f -- /certs before the mark ;
-- the CA on Fedora
say: fleet CA trusted
trust store;sync -f -- /ca-trust/extracted before the mark ;
again: 
say: the system's CA certificates were missing or empty: made again
openssl/ca-bundle.trust.crt empty: trust store;sync -f -- /ca-trust/extracted before the mark ;
say: the system's CA certificates were missing or empty: made again
pem/tls-ca-bundle.pem empty: trust store;sync -f -- /ca-trust/extracted before the mark ;
say: the system's CA certificates were missing or empty: made again
pem/directory-hash/One_Root.pem empty: trust store;sync -f -- /ca-trust/extracted before the mark ;
say: the system's CA certificates were missing or empty: made again
pem/directory-hash/Two_Root.pem empty: trust store;sync -f -- /ca-trust/extracted before the mark ;
again: 
one that may be empty: 
the bundle gone: trust store;sync -f -- /ca-trust/extracted before the mark ;
not on the disk, no mark: trust store;sync -f -- /ca-trust/extracted before the mark ; 
sync: Input/output error
warning: the system's CA certificates could not be made: tried again at the next apply
emptied, made again and not on the disk, no mark: trust store;sync -f -- /ca-trust/extracted before the mark ; 
made, and empty all the same, no mark: trust store; 
a new machine: apt;the store;
one that has the store, looked at before apt needs it: the store;apt;the store;" ]] || { echo "an apply that changes nothing:"; echo "$out"; exit 1; }
# systemd-networkd leaves the stack's routes and rules alone: where it runs, and on a machine installed over the VPN
# before its first start too (kiwi-server's backlog 546: that start took the one-time tunnel's rule away, and the
# control node lost the machine in the middle of its first apply). A machine with neither is not changed.
out=$(KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
R=$KS_TMP/networkd; mkdir -p "$R"
ks_say() { echo "say: $*"; }; ks_warn() { echo "warning: $*"; }; ks_resolved_setup() { :; }; modprobe() { :; }; sysctl() { :; }
ks_write() { case $1 in "$R"/*) mkdir -p "${1%/*}"; cat > "$1" ;; *) cat > /dev/null ;; esac; }
KS_STACK_RUNTIME=docker KS_STACK_KMODS=() KS_STACK_SYSCTL=() KS_NETWORKD_CONF=$R/conf.d/50-kiwi-stack.conf KS_JOIN_CONF=$R/kiwi-join.conf
KS_NETWORKD_AGAIN=$R/run/again
systemctl() { case $1 in is-active) [ -e "$R/up" ] ;; restart) echo "systemctl $*"; [ ! -e "$R/fails" ] ;; *) echo "systemctl $*" ;; esac; }
look() { echo "-- $1"; ks_stack_host_prep; [ -f "$KS_NETWORKD_CONF" ] && sed -n "s/^\(Manage[A-Za-z]*=no\)$/\1/p" "$KS_NETWORKD_CONF" | tr "\n" " " || echo -n "no file"; [ -e "$R/run/again" ] && echo "(again)" || echo; }
look "neither"
: > "$R/kiwi-join.conf"; look "a one-time tunnel, networkd not started yet"
look "the next apply"
: > "$R/up"; look "both, the file there"
rm -rf "$R/conf.d"; look "both"
rm "$R/kiwi-join.conf"; rm -rf "$R/conf.d"; look "networkd runs"
printf "%s\n" "[Network]" "ManageForeignRoutes=no" > "$KS_NETWORKD_CONF"; look "one setting of the two"
printf "%s\n" "[Network]" "#ManageForeignRoutingPolicyRules=no" "ManageForeignRoutes=no" > "$KS_NETWORKD_CONF"; look "the other one only in a comment"
rm -rf "$R/conf.d"; : > "$R/fails"; look "its restart fails"
look "the next apply, it fails again"
rm "$R/fails"; look "the next apply"
look "and the one after"' 2>&1) || { echo "systemd-networkd and the stack's rules:"; echo "$out"; exit 1; }
[[ $out == "-- neither
no file
-- a one-time tunnel, networkd not started yet
say: systemd-networkd leaves the stack's routes and rules alone from its first start on
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no 
-- the next apply
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no 
-- both, the file there
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no 
-- both
systemctl restart systemd-networkd
say: systemd-networkd leaves the stack's routes and rules alone from now on
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no 
-- networkd runs
systemctl restart systemd-networkd
say: systemd-networkd leaves the stack's routes and rules alone from now on
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no 
-- one setting of the two
systemctl restart systemd-networkd
say: systemd-networkd leaves the stack's routes and rules alone from now on
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no 
-- the other one only in a comment
systemctl restart systemd-networkd
say: systemd-networkd leaves the stack's routes and rules alone from now on
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no 
-- its restart fails
systemctl restart systemd-networkd
warning: systemd-networkd did not restart, so it may still remove the stack's routes and rules: the next apply tries again
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no (again)
-- the next apply, it fails again
systemctl restart systemd-networkd
warning: systemd-networkd did not restart, so it may still remove the stack's routes and rules: the next apply tries again
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no (again)
-- the next apply
systemctl restart systemd-networkd
say: systemd-networkd leaves the stack's routes and rules alone from now on
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no 
-- and the one after
ManageForeignRoutingPolicyRules=no ManageForeignRoutes=no " ]] || { echo "systemd-networkd and the stack's rules:"; echo "$out"; exit 1; }
# The role's log is root's alone, and a trace (bash -x) is switched off before anything goes into
# it: the script carries the stack's files in its variables
touch "$tmp/role.log"; chmod 0644 "$tmp/role.log"
out=$(bash -x -c '
. ./lib.sh
KS_LOG=$1
ks_log_open 2>/dev/null
case $- in *x*) echo traced ;; *) echo quiet ;; esac
stat -c %a "$KS_LOG"' _ "$tmp/role.log" 2>/dev/null)
[[ $out == $'quiet\n600' ]]
# Two more steps of an apply that changes nothing do nothing (kiwi-server's backlog 269). The tagged interfaces: their
# two files are written, and their script run, only when a file differs or an interface is not as its line says. The
# parts that run by a permission: asked about again only when one of them changed, the list of them did, or the stack
# started from nothing. Each said only when it was done.
mkdir -p "$tmp/steps/bin" "$tmp/steps/sbin" "$tmp/steps/run"
cat > "$tmp/steps/bin/ip" <<EOF
#!/bin/bash
R=$tmp/steps
case "\$*" in
    "-o -4 route show default") echo "default via 192.168.1.1 dev eth0 proto dhcp" ;;
    "-o link show dev "*" up") grep -q "^\$5 " \$R/links 2>/dev/null && echo "7: \$5: <BROADCAST,UP>" ;;
    "-o -4 addr show dev "*) awk -v n="\$6" '\$1 == n {print "7: " n "    inet " \$2 " brd x scope global " n}' \$R/links 2>/dev/null ;;
    "link show dev "*) grep -q "^\$4 " \$R/links 2>/dev/null ;;
    "link add link "*) echo "\$6 -" >> \$R/links; echo "ip \$*" >> \$R/log ;;
    "addr replace "*) sed -i "s|^\$5 .*|\$5 \$3|" \$R/links; echo "ip \$*" >> \$R/log ;;
    "link del dev "*) sed -i "/^\$4 /d" \$R/links; echo "ip \$*" >> \$R/log ;;
    *) echo "ip \$*" >> \$R/log ;;
esac
EOF
printf '#!/bin/bash\necho "kiwi-lease $*" >> %s\n' "$tmp/steps/log" > "$tmp/steps/sbin/kiwi-lease"; chmod +x "$tmp/steps/bin/ip" "$tmp/steps/sbin/kiwi-lease"
out=$(KS_TMP=$tmp PATH=$tmp/steps/bin:$PATH bash -c '
set -euo pipefail
. ./lib.sh
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
R=$KS_TMP/steps; me=$(id -un):$(id -gn); log=$R/log; : > "$log"; : > "$R/links"
ks_say() { echo "say: $*"; }; ks_warn() { echo "warn: $*"; }
ks_write() { mkdir -p "$(dirname "$1")"; cat > "$1.tmp"; ks_put "$1.tmp" "$1" "${2:-0644}" "$me"; }
ks_unit() { cat > /dev/null; }; ks_enable() { :; }; ks_disable() { :; }
did() { { grep -o "link add link [^ ]* name [^ ]*\|link del dev [^ ]*\|addr replace [^ ]*\|kiwi-lease .*" "$log" || true; } | tr "\n" ";"; : > "$log"; }
echo "-- tagged interfaces"
KS_VLANS_FILE=$R/etc/vlans KS_VLANS_BIN=$R/sbin/kiwi-vlans KS_STACK_VLANS=("20 10.0.20.1/24" "30 10.0.30.1/24 eth1")
ks_vlans; did; echo
was=$(stat -c %i "$KS_VLANS_FILE" "$KS_VLANS_BIN" | tr "\n" " ")
ks_vlans; echo "again: $(did)$([[ $(stat -c %i "$KS_VLANS_FILE" "$KS_VLANS_BIN" | tr "\n" " ") == "$was" ]] || echo "a file was written anew")"
sed -i "/^eth0.20 /d" "$R/links"; ks_vlans >/dev/null; echo "one of them is gone: $(did)"
sed -i "s|^eth1.30 .*|eth1.30 10.9.9.9/24|" "$R/links"; ks_vlans >/dev/null; echo "one has another address: $(did)"
KS_STACK_VLANS=("20 10.0.20.1/24"); ks_vlans >/dev/null; echo "one fewer in the bundle: $(did)"
ks_vlans; echo "again: $(did)"
echo "-- the parts that run by a permission"
KS_LEASE_BIN=$R/sbin/kiwi-lease KS_LEASE_RUN=$R/run KS_STACK_RUNTIME=podman
KS_STACK_LEASED=(kn-cloud kn-cloud-db) KS_LEASED_BEFORE="kn-cloud kn-cloud-db"; touch "$R/run/state-kn-cloud"
ks_stack_leased 0 kn-nginx; echo "nothing of them changed: $(did)$(ls "$R/run")"
ks_stack_leased 0 kn-nginx kn-cloud-db; echo "one of them restarted: $(did)$(ls "$R/run")"
KS_LEASED_BEFORE="kn-cloud"; ks_stack_leased 0 >/dev/null; echo "another list of them: $(did)"
KS_LEASED_BEFORE="kn-cloud kn-cloud-db"; ks_stack_leased 1 >/dev/null; echo "the stack started from nothing: $(did)"
KS_STACK_LEASED=(); ks_stack_leased 1; echo "none: $(did)"' 2>&1) || { echo "the steps of an apply that changes nothing ended early:"; echo "$out"; exit 1; }
[[ $out == "-- tagged interfaces
say: tagged interfaces (VLANs): eth0.20 10.0.20.1/24, eth1.30 10.0.30.1/24
link add link eth0 name eth0.20;addr replace 10.0.20.1/24;link add link eth1 name eth1.30;addr replace 10.0.30.1/24;
again: 
one of them is gone: link add link eth0 name eth0.20;addr replace 10.0.20.1/24;addr replace 10.0.30.1/24;
one has another address: addr replace 10.0.20.1/24;addr replace 10.0.30.1/24;
one fewer in the bundle: link del dev eth1.30;addr replace 10.0.20.1/24;
again: 
-- the parts that run by a permission
nothing of them changed: state-kn-cloud
say: run by their permission (kiwi-lease show): kn-cloud kn-cloud-db
one of them restarted: kiwi-lease tick;
another list of them: kiwi-lease tick;
the stack started from nothing: kiwi-lease tick;
none: " ]] || { echo "the steps of an apply that changes nothing:"; echo "$out"; exit 1; }
# A part's word on its new settings (KS_STACK_CHECKS) before the stack is written: asked in a
# throwaway container with the new files from a copy; not asked without its image, or when nothing
# of it changes; its no stops the apply while every file on the machine is still the old one
mkdir -p "$tmp/pf/b/quadlets" "$tmp/pf/b/kn-nginx" "$tmp/pf/stack/kn-nginx/acme" "$tmp/pf/q" "$tmp/pf/run"
printf 'Image=nginx:1\nVolume=%s/kn-nginx/nginx.conf:/etc/nginx/nginx.conf:ro,z\nVolume=%s/kn-nginx/privkey.pem:/etc/nginx/privkey.pem:ro,z\nVolume=%s/kn-nginx/acme:/etc/nginx/acme:z\nVolume=%s/kn-nginx/log:/var/log/nginx:z\nVolume=kn-data:/data\nAddHost=cloud.home:10.1.0.5\n' \
    "$tmp/pf/stack" "$tmp/pf/stack" "$tmp/pf/stack" "$tmp/pf/stack" > "$tmp/pf/b/quadlets/kn-nginx.container"
echo "new config" > "$tmp/pf/b/kn-nginx/nginx.conf"; echo key > "$tmp/pf/b/kn-nginx/privkey.pem"
echo "old config" > "$tmp/pf/stack/kn-nginx/nginx.conf"; echo key > "$tmp/pf/stack/kn-nginx/privkey.pem"
cp "$tmp/pf/b/quadlets/kn-nginx.container" "$tmp/pf/q/kn-nginx.container"
out=$(bash -c '
set -euo pipefail
. ./lib.sh
t=$1; KS_BUNDLE_DIR=$t/b; KS_STACK_DIR=$t/stack; KS_QUADLET_DIR=$t/q; KS_PREFLIGHT_DIR=$t/run
KS_STACK_RUNTIME=podman; KS_STACK_DIRS=(kn-nginx kn-nginx/log); KS_STACK_CHECKS=("kn-nginx|nginx -t")
trap '"'"'echo "$BASH_COMMAND" >> "$t/trapped"; exit 1'"'"' ERR; set -E      # as the role runs it
have=1; says=0      # (not rc: the function asked has a local of that name)
timeout() { shift; "$@"; }      # the real one would run the real podman, not the stand-in
podman() {
    case $1 in
        image) (( have )) ;;
        run) shift; printf "%s\n" "$*" | sed "s#$t/run/kiwi-preflight\.[A-Za-z0-9]*#TMP#g; s#$t#T#g" > "$t/asked"
             for a in "$@"; do [[ $a == *"/new/kn-nginx/nginx.conf:"* ]] && cat "${a%%:*}" >> "$t/asked"; done
             echo "nginx: [emerg] unknown directive"; return $says ;;
    esac
}
asked() { if [[ -e $t/asked ]]; then cat "$t/asked"; rm -f "$t/asked"; else echo "not asked"; fi; }
echo "-- no image here"; have=0; ks_stack_preflight; asked; have=1
echo "-- switched off"; KS_NO_PREFLIGHT=1 ks_stack_preflight; asked
echo "-- it takes them"; ks_stack_preflight; asked
echo "-- the question failed"; says=125; ks_stack_preflight 2>&1; rm -f "$t/asked"
echo "-- it says no"; says=1; (ks_stack_preflight) 2>&1 || echo "stopped ($?)"; rm -f "$t/asked"
echo "left behind: $(ls "$t/run" | wc -l), on the machine still: $(cat "$t/stack/kn-nginx/nginx.conf")"
echo "-- nothing of it changes"; cp "$t/b/kn-nginx/nginx.conf" "$t/stack/kn-nginx/nginx.conf"; ks_stack_preflight; asked
echo "-- only its quadlet changes"; echo "# x" >> "$t/q/kn-nginx.container"; says=0; ks_stack_preflight; asked | head -n 1 | cut -c1-25
echo "-- an image without a shell"; KS_STACK_CHECKS=("kn-nginx|exec /sbin/prog configtest -c /f"); ks_stack_preflight; asked | head -n 1 | grep -o -- "--entrypoint.*"
' _ "$tmp/pf" 2>&1)
[[ ! -s $tmp/pf/trapped ]] || { echo "the role's error trap fired in the pre-flight: $(cat "$tmp/pf/trapped")"; exit 1; }
[[ $out == "-- no image here
not asked
-- switched off
not asked
-- it takes them
--rm --network none --sysctl net.ipv4.ip_nonlocal_bind=1 --security-opt label=disable -e KIWI_CHECK=1 -v TMP/new/kn-nginx/nginx.conf:/etc/nginx/nginx.conf:ro -v TMP/new/kn-nginx/privkey.pem:/etc/nginx/privkey.pem:ro -v T/stack/kn-nginx/acme:/etc/nginx/acme:O -v TMP/empty/kn-nginx/log:/var/log/nginx:O --add-host cloud.home:10.1.0.5 --entrypoint sh nginx:1 -c nginx -t
new config
-- the question failed
warning: kn-nginx could not be asked about its new settings (exit 125): nginx: [emerg] unknown directive
-- it says no
nginx: [emerg] unknown directive
error: kn-nginx would not start with its new settings (its own words above). The stack was not touched: every service runs as before. Correct the setting and apply again
stopped (1)
left behind: 0, on the machine still: old config
-- nothing of it changes
not asked
-- only its quadlet changes
--rm --network none --sys
-- an image without a shell
--entrypoint /sbin/prog nginx:1 configtest -c /f" ]] || { echo "pre-flight:"; echo "$out"; exit 1; }
# systemd reads its units again only when one was written or removed, and a unit is enabled only
# when it is not yet: `systemctl enable` makes systemd read everything again each time
mkdir -p "$tmp/rl/units" "$tmp/rl/run"
out=$(bash -c '
set -euo pipefail
. ./lib.sh
d=$1; me=$(id -un):$(id -gn); KS_SYSTEMD_DIR=$d/units; KS_RELOAD_MARK=$d/run/units-read
said=()
systemctl() {
    case "$*" in
        daemon-reload) said+=(reload) ;;
        "is-enabled -q on.service"|"is-active -q on.service") return 0 ;;
        "is-enabled -q "*|"is-active -q "*) return 1 ;;
        *) said+=("$*") ;;
    esac
}
ks_write() { mkdir -p "$(dirname "$1")"; cat > "$1.tmp"; ks_put "$1.tmp" "$1" "${2:-0644}" "$me"; }
show() { echo "$1: ${said[*]:-nothing}"; said=(); }
ks_reload; show "nothing written"
ks_unit a.service <<<"[Unit]"; show "a unit written"
ks_unit a.service <<<"[Unit]"; show "the same again"
ks_reload all; show "all, after its own reload"
sleep 1.1; echo x > "$d/units/foreign.service"; ks_reload all; show "all, after someone else wrote a unit"
ks_reload all; show "all again"
ks_enable on.service; show "enable one that is"
ks_enable --now on.service; show "enable --now one that is and runs"
ks_enable off.service; show "enable one that is not"
ks_enable --now off.timer; show "enable --now one that is not"
ks_disable off.service; show "disable one that is not there"
ks_disable --now on.service; show "disable --now one that runs"
' _ "$tmp/rl" 2>&1)
[[ $out == "nothing written: nothing
a unit written: reload
the same again: nothing
all, after its own reload: nothing
all, after someone else wrote a unit: reload
all again: nothing
enable one that is: nothing
enable --now one that is and runs: nothing
enable one that is not: enable -q off.service
enable --now one that is not: enable -q off.timer start off.timer
disable one that is not there: nothing
disable --now one that runs: disable -q --now on.service" ]] || { echo "reloads:"; echo "$out"; exit 1; }
# Debian's package lists are fetched once a day, not with every apply; an install still fetches them
mkdir -p "$tmp/apt"
out=$(bash -c '
set -euo pipefail
. ./lib.sh
KS_STATE_DIR=$1; KS_OS=debian
apt-get() { echo "apt-get ${*: -1}"; }
ks_apt_fresh; echo "-- again"; KS_APT_UPDATED=0; ks_apt_fresh
echo "-- a day later"; touch -d "25 hours ago" "$KS_STATE_DIR/apt-lists"; ks_apt_fresh
echo "-- an install of something missing"; KS_APT_UPDATED=0; dpkg-query() { return 1; }; ks_apt some-package | tr "\n" " "
' _ "$tmp/apt" 2>&1)
[[ $out == "apt-get update
-- again
-- a day later
apt-get update
-- an install of something missing
apt-get update apt-get some-package " ]] || { echo "apt lists:"; echo "$out"; exit 1; }
# firewalld is asked over D-Bus (busctl), and only what is missing is added with firewall-cmd; where
# busctl does not answer, firewall-cmd is asked as before. Under the role's error trap
mkdir -p "$tmp/fw"
out=$(bash -c '
set -euo pipefail
. ./lib.sh
t=$1; KS_STACK_RUNTIME=podman; KS_STACK_MESH_SUBNET=10.9.0.0/16; KS_STACK_MESH_VIA=kn-vpn-client
trap '"'"'echo "$BASH_COMMAND" >> "$t/trapped"; exit 1'"'"' ERR; set -E
bus=1
systemctl() { return 0; }; ks_say() { echo "say: $*"; }
ks_stack_subnets() { printf "172.128.0.0/24\n172.129.0.0/24\n"; }
busctl() {
    (( bus )) || return 1
    case "$*" in
        *getDefaultZone*) echo "s \"FedoraServer\"" ;;
        *getZoneByName\ s\ trusted*) echo "o \"/org/fedoraproject/FirewallD1/config/zone/10\"" ;;
        *getZoneByName\ s\ FedoraServer*) echo "o \"/org/fedoraproject/FirewallD1/config/zone/0\"" ;;
        *zone/10*getSources*) echo "as 2 \"10.9.0.0/16\" \"172.128.0.0/24\"" ;;
        *zone/0*getPorts*) echo "a(ss) 1 \"80\" \"tcp\"" ;;
        *FirewallD1.zone\ getSources\ s\ trusted*) echo "as 1 \"172.128.0.0/24\"" ;;
        *FirewallD1.zone\ getPorts\ s\ FedoraServer*) echo "aas 2 2 \"80\" \"tcp\" 2 \"443\" \"tcp\"" ;;
        *) echo "as 0" ;;
    esac
}
firewall-cmd() {
    case "$*" in
        *--list-sources*) [[ $* == *--permanent* ]] && echo "10.9.0.0/16 172.128.0.0/24 172.129.0.0/24" || echo "172.128.0.0/24 172.129.0.0/24 10.9.0.0/16" ;;
        *--list-ports*) echo "80/tcp 443/tcp" ;;
        *--get-default-zone*) echo public ;;
        *) echo "firewall-cmd $*" ;;
    esac
}
echo "-- over D-Bus"; ks_firewall_trust_stack; ks_fw_trust_mesh_source; ks_firewall_open 80/tcp 443/tcp
echo "-- without it"; bus=0; ks_firewall_trust_stack; ks_fw_trust_mesh_source; ks_firewall_open 80/tcp 443/tcp
' _ "$tmp/fw" 2>&1)
[[ ! -s $tmp/fw/trapped ]] || { echo "the error trap fired in the firewall steps: $(cat "$tmp/fw/trapped")"; exit 1; }
[[ $out == "-- over D-Bus
say: firewalld: the stack network 172.129.0.0/24 stays trusted across a reload
firewall-cmd -q --permanent --zone=trusted --add-source=172.129.0.0/24
firewall-cmd -q --zone=trusted --add-source=172.129.0.0/24
say: firewalld: the mesh 10.9.0.0/16 is trusted like the stack network
firewall-cmd -q --zone=trusted --add-source=10.9.0.0/16
firewall-cmd -q --permanent --add-port=443/tcp
-- without it" ]] || { echo "firewall:"; echo "$out"; exit 1; }
# (without busctl, firewall-cmd's own lists: everything is there, nothing is added)
# restarts that wait (KS_HOLD_RESTARTS, kiwi-server's engine): what would restart is noted, sorted, once,
# and the caller is told it is held; without the wish, or with nothing to restart, nothing is held
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
ks_say() { :; }
KS_PENDING=$KS_TMP/hold/restart-pending; mkdir -p "$KS_TMP/hold"
if ks_stack_hold kn-b kn-a; then echo "held without being asked to"; exit 1; fi
[[ ! -e $KS_PENDING ]]
KS_HOLD_RESTARTS=1
if ks_stack_hold; then echo "held nothing"; exit 1; fi
ks_stack_hold kn-b kn-a kn-b
[[ $(tr "\n" " " < "$KS_PENDING") == "kn-a kn-b " && ${KS_HELD:-0} == 1 ]]
# through_vpn switched on for kn-b, which has another address until its restart: said; kn-a has the rule already, kn-c is none of them
KS_QUADLET_DIR=$KS_TMP/hold; printf "#!/bin/bash\n[[ \$* == \"has 10.0.0.7\" ]]\n" > "$KS_TMP/hold/through-vpn.sh"
for s in kn-a kn-b; do echo "ExecStartPre=/usr/bin/bash $KS_TMP/hold/through-vpn.sh has 10.0.0.7" > "$KS_TMP/hold/$s.container"; done; echo "Image=x" > "$KS_TMP/hold/kn-c.container"
podman() { case ${*: -1} in kn-a) echo "10.0.0.7 " ;; *) echo "10.0.0.99 " ;; esac; }
ks_warn() { echo "$*"; }
said=$(ks_stack_hold kn-a kn-b kn-c)
[[ $said == "kn-b: not through the VPN before the restart in the update window (kiwi-stack held: now)" ]] || { echo "past the VPN: $said"; exit 1; }
'
# the reverse proxy's certificates and keys: written in place (the container mounts each file by itself), they
# restart nothing; the proxy that mounts them is due a reload, also at the next run when this one ends before
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
ks_say() { :; }
d=$KS_TMP/tls; q=$d/quadlets; mkdir -p "$d/stack/kn-nginx" "$q"
KS_STACK_DIR=$d/stack KS_QUADLET_DIR=$q KS_STACK_PREFIX=kn KS_PENDING=$d/restart-pending
KS_STACK_SERVICES=(kn-nginx kn-paste kn-accounts)
KS_STACK_FILES=("kn-nginx/nginx.conf:0644" "kn-nginx/fullchain.pem:0644" "kn-nginx/privkey.pem:0600" "kn-nginx/onion-fullchain.pem:0644")
KS_STACK_QUADLETS=(kn-nginx.container kn-paste.container kn-accounts.container)
for f in nginx.conf fullchain.pem privkey.pem; do echo old > "$d/stack/kn-nginx/$f"; done
chmod 0600 "$d/stack/kn-nginx/privkey.pem"
for f in nginx.conf fullchain.pem privkey.pem onion-fullchain.pem; do printf "Volume=%s:/etc/nginx/%s:ro,z\n" "$d/stack/kn-nginx/$f" "$f"; done > "$q/kn-nginx.container"
printf "Image=paste\n" > "$q/kn-paste.container"
printf "Volume=%s:/certs/fullchain.pem:ro,z\n" "$d/stack/kn-nginx/fullchain.pem" > "$q/kn-accounts.container"     # Kanidm: its own TLS
ks_tls_file "$d/stack/kn-nginx/fullchain.pem"
if ks_tls_file "$d/stack/kn-nginx/nginx.conf" || ks_tls_file "$d/stack/kn-other/fullchain.pem" \
   || ks_tls_file "$d/stack/kn-nginx/sub/x.pem"; then echo "not a certificate of the proxy"; exit 1; fi
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
ks_stack_remember
inode=$(stat -c %i "$d/stack/kn-nginx/fullchain.pem"); conf=$(stat -c %i "$d/stack/kn-nginx/nginx.conf")
me="$(id -u):$(id -g)"
echo new > "$d/t"; ks_put "$d/t" "$d/stack/kn-nginx/fullchain.pem" 0644 "$me"
echo key > "$d/t"; ks_put "$d/t" "$d/stack/kn-nginx/privkey.pem" 0600 "$me"
echo onion > "$d/t"; ks_put "$d/t" "$d/stack/kn-nginx/onion-fullchain.pem" 0644 "$me"     # new: a new mount
[[ $(stat -c %i "$d/stack/kn-nginx/fullchain.pem") == "$inode" && $(cat "$d/stack/kn-nginx/fullchain.pem") == new && ! -e $d/t ]]
[[ $(stat -c %a "$d/stack/kn-nginx/privkey.pem") == 600 && $(cat "$d/stack/kn-nginx/privkey.pem") == key ]]
ks_stack_compare
[[ ${KS_TLS_CHANGED[*]##*/} == "fullchain.pem privkey.pem" && ${KS_CHANGED[*]##*/} == onion-fullchain.pem ]]
KS_STACK_FILES=("${KS_STACK_FILES[@]:0:3}"); ks_stack_remember; echo new2 > "$d/t"
ks_put "$d/t" "$d/stack/kn-nginx/fullchain.pem" 0644 "$me"; ks_stack_compare
[[ $(ks_stack_changed_services) == kn-accounts && $(ks_stack_reload_due) == kn-nginx ]]     # the proxy reloads; Kanidm restarts
rm -f "$d/reload-pending"; ks_stack_remember
echo conf > "$d/t"; ks_put "$d/t" "$d/stack/kn-nginx/nginx.conf" 0644 "$me"     # its configuration: in place too, and a reload
[[ $(stat -c %i "$d/stack/kn-nginx/nginx.conf") == "$conf" && $(cat "$d/stack/kn-nginx/nginx.conf") == conf && $(cat "$d/nginx.conf-before") == old ]]
KS_TLS_CHANGED=(); [[ $(ks_stack_reload_due) == kn-nginx ]]      # (an apply that ended right here: the next one reloads)
echo conf2 > "$d/t"; ks_put "$d/t" "$d/stack/kn-nginx/nginx.conf" 0644 "$me"
[[ $(cat "$d/nginx.conf-before") == old ]]                       # what nginx runs, not what an earlier apply wrote
ks_stack_compare; [[ -z $(ks_stack_changed_services) && $(ks_stack_reload_due) == kn-nginx ]]
printf "PublishPort=8443:8443\n" >> "$q/kn-nginx.container"; ks_stack_compare     # its quadlet: a restart, as before
[[ $(ks_stack_changed_services) == kn-nginx ]]
ks_stack_note_pending
[[ $(cat "$d/reload-pending") == kn-nginx ]]
ks_stack_remember; ks_stack_compare                             # the next run, nothing new: the reload is still due
[[ $(ks_stack_reload_due) == kn-nginx ]]
'
# the reload: nginx checks and reloads; a proxy restarted just now is left alone (unless its restart is held);
# one that refuses restarts, or waits for the update window with the held restarts
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
ks_say() { echo "say: $*" >> "$KS_TMP/rl/log"; }; ks_warn() { echo "warn: $*" >> "$KS_TMP/rl/log"; }
d=$KS_TMP/rl; mkdir -p "$d"; log=$d/log
KS_PENDING=$d/restart-pending KS_STACK_SERVICES=(kn-nginx kn-paste) KS_STACK_PREFIX=kn KS_STACK_DIR=$d; mkdir -p "$d/kn-nginx"
REFUSE=0
# (its workers, by their PIDs: a reload it takes brings new ones)
DEAF=0; echo 7 > "$d/workers"; KS_PROXY_WAIT=1
podman() {
    case "$*" in
        *worker*) echo "/proc/$(cat "$d/workers")/cmdline"; return 0 ;;
        logs*) echo "x [notice] signal"; echo "x [emerg] ${EMERG:-limit_req uses another key}"; echo "x [emerg] still could not bind()"; return 0 ;;
    esac
    echo "podman $*" >> "$log"
    if [[ $* == *"-s reload" && $REFUSE != 1 && ( $DEAF == 0 || $(cat "$d/kn-nginx/nginx.conf") != new ) ]]; then echo $(( $(cat "$d/workers") + 1 )) > "$d/workers"; fi
    [[ $REFUSE != 1 && ( $REFUSE != conf || $(cat "$d/kn-nginx/nginx.conf") != new ) ]] || { echo "nginx: [warn] w"; echo "nginx: [emerg] unknown directive"; return 1; }
}
docker() { if [[ $1 == inspect ]]; then echo true; else podman "$@"; fi; }
systemctl() { echo "systemctl $*" >> "$log"; return 0; }
ks_stack_reload_due() { echo kn-nginx; }
again() { : > "$log"; echo kn-nginx > "$d/reload-pending"; }
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E
again; ks_stack_tls_reload kn-paste
grep -qx "podman exec kn-nginx nginx -t" "$log" && grep -qx "podman exec kn-nginx nginx -s reload" "$log"
! grep -q "systemctl restart" "$log" && [[ ! -e $d/reload-pending ]]
again; ks_stack_tls_reload kn-nginx kn-paste                    # restarted just now: it read them at its start
! grep -q podman "$log"
again; KS_HOLD_RESTARTS=1 ks_stack_tls_reload kn-nginx         # its restart waits: the reload is now
grep -qx "podman exec kn-nginx nginx -s reload" "$log"
again; REFUSE=1; ks_stack_tls_reload                             # refused: restarted
grep -qx "systemctl restart kn-nginx.service" "$log"
again; KS_IMAGES_WAITING=(kn-nginx); ks_stack_tls_reload        # refused and its image did not come: no restart
[[ -s $d/reload-pending ]] && ! grep -q "systemctl restart" "$log" || exit 1
KS_IMAGES_WAITING=()
again; rc=0; KS_HOLD_RESTARTS=1 ks_stack_tls_reload || rc=$?     # refused while restarts are held: it waits with them
[[ $rc == 1 && $(cat "$KS_PENDING") == kn-nginx && ${KS_HELD:-0} == 1 ]] && ! grep -q "systemctl restart" "$log"
# a new configuration, the same way: at once, also while restarts are held
conf() { again; rm -f "$KS_PENDING"; echo old > "$d/nginx.conf-before"; echo new > "$d/kn-nginx/nginx.conf"; KS_TLS_CHANGED=("$d/kn-nginx/nginx.conf" "$@"); }
for rt in podman docker; do
    KS_STACK_RUNTIME=$rt REFUSE=0; conf; KS_HOLD_RESTARTS=1 ks_stack_tls_reload kn-control
    grep -qx "say: kn-nginx took its new configuration with a reload, without a restart" "$log"; ! grep -q "restart kn" "$log"
    [[ $(cat "$d/kn-nginx/nginx.conf") == new && ! -e $d/nginx.conf-before && ! -e $d/reload-pending && ! -e $KS_PENDING ]]
    conf "$d/kn-nginx/fullchain.pem"; ks_stack_tls_reload
    grep -q "took its new configuration and its new TLS certificate with" "$log"
    REFUSE=conf; conf "$d/kn-nginx/fullchain.pem"; ks_stack_tls_reload      # refused: the one it had is back, and the certificate is taken
    grep -qx "warn: kn-nginx refused its new configuration and goes on with the one it had: nginx: \[emerg\] unknown directive" "$log"
    grep -q "took its new TLS certificate with" "$log"; ! grep -q "restart kn" "$log"
    [[ $(cat "$d/kn-nginx/nginx.conf") == old && ! -e $d/nginx.conf-before && $KS_PROXY_REFUSED == kn-nginx ]]
    if (KS_VERIFY_FAILED=0; ks_stack_verified) 2>/dev/null; then echo "a refused configuration must fail the apply at its end"; exit 1; fi
    conf; rc=0; KS_HOLD_RESTARTS=1 ks_stack_tls_reload kn-nginx || rc=$?      # it waits for a restart anyway: both wait
    [[ $rc == 1 && $(cat "$d/kn-nginx/nginx.conf") == new && $(cat "$KS_PENDING") == kn-nginx && -z $KS_PROXY_REFUSED ]]
    # nginx -t and the signal end well, and the running nginx goes on with what it has: seen by its workers, a restart takes it
    REFUSE=0 DEAF=1; conf; rc=0; KS_HOLD_RESTARTS=1 ks_stack_tls_reload || rc=$?
    if grep -q "say:.* took" "$log"; then echo "a reload that nginx did not take is said to be taken"; exit 1; fi
    grep -qx "warn: kn-nginx did not reload its new configuration (x \[emerg\] limit_req uses another key): it restarts in the update window" "$log"
    [[ $rc == 1 && $(cat "$KS_PENDING") == kn-nginx && $(cat "$d/kn-nginx/nginx.conf") == new && -z $KS_PROXY_REFUSED ]]
    conf; ks_stack_tls_reload; grep -q "restart kn-nginx" "$log"
    # a port something else has: a restart would leave no proxy, so the one it had is back, held or not. Its own port at another
    # address gives the same words, and only a restart frees it
    EMERG="bind() to 0.0.0.0:8099 failed (98: Address in use)"
    for hold in 0 1; do
        conf; echo "listen 443 ssl;" > "$d/nginx.conf-before"; KS_HOLD_RESTARTS=$hold ks_stack_tls_reload || true
        ! grep -q "restart kn" "$log" && grep -q "warn: kn-nginx refused its new configuration and goes on with the one it had: x \[emerg\] bind() to 0.0.0.0:8099" "$log"
        [[ $(cat "$d/kn-nginx/nginx.conf") == "listen 443 ssl;" && $KS_PROXY_REFUSED == kn-nginx && ! -e $KS_PENDING ]]
    done
    conf; echo "    listen 127.0.0.1:8099 ssl;" > "$d/nginx.conf-before"; ks_stack_tls_reload; grep -q "restart kn-nginx" "$log"
    [[ $(cat "$d/kn-nginx/nginx.conf") == new && -z $KS_PROXY_REFUSED ]]; unset EMERG; DEAF=0
done
'
# a power cut while one of the proxy's files is written in place: the start puts the whole one there, before any container
# runs. And what an apply kept as "nginx runs with this" goes at a start of the proxy
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
eval "$(sed -n "/^proxy_[a-z]*() {/,/^}/p" kiwi-stack)"
d=$KS_TMP/cut; mkdir -p "$d/kn-nginx" "$d/etc"; me="$(id -un):$(id -gn)"
KS_STACK_DIR=$d STACK_DIR=$d KS_STACK_PREFIX=kn STACK_PREFIX=kn STACK_RUNTIME=podman KS_PENDING=$d/etc/restart-pending KS_CONF_BEFORE=$d/etc/nginx.conf-before
RUNS=""; podman() { [[ -n $RUNS ]] && echo "$RUNS"; }
for f in nginx.conf privkey.pem; do
    for at in 0 3; do       # (bytes written when the power goes)
        printf "old file\n" > "$d/kn-nginx/$f"; printf "the new file\n" > "$d/t"; rm -f "$d/etc/"*
        { ( cat() { head -c "$at" -- "${@: -1}"; kill -9 $BASHPID; }; ks_put "$d/t" "$d/kn-nginx/$f" 0600 "$me" ) || true; } 2>/dev/null
        [[ $(wc -c < "$d/kn-nginx/$f") == "$at" ]]
        if [[ -e $d/kn-nginx/$f.whole ]]; then [[ $(stat -c %a "$d/kn-nginx/$f.whole") == 600 ]]; fi
        inode=$(stat -c %i "$d/kn-nginx/$f"); proxy_start
        [[ $(cat "$d/kn-nginx/$f") == "the new file" && $(stat -c %i "$d/kn-nginx/$f") == "$inode" && ! -e $d/kn-nginx/$f.whole ]] \
            || { echo "a cut after $at bytes of $f leaves: $(cat "$d/kn-nginx/$f")"; exit 1; }
    done
done
# kiwi-stack puts the file of the parts kept ready in place the same way
echo ready > "$d/ready"; inode=$(stat -c %i "$d/kn-nginx/nginx.conf")
{ ( cat() { if [[ ${@: -1} == *.whole ]]; then kill -9 $BASHPID; fi; command cat "$@"; }; proxy_write "$d/ready" ) || true; } 2>/dev/null
[[ ! -s $d/kn-nginx/nginx.conf ]]; proxy_start
[[ $(cat "$d/kn-nginx/nginx.conf") == ready && $(stat -c %i "$d/kn-nginx/nginx.conf") == "$inode" && $(ls "$d/kn-nginx" | tr "\n" " ") == "nginx.conf privkey.pem " ]]
# (the next apply brings what is there already: a whole one of the apply before is not put over it)
echo later > "$d/kn-nginx/nginx.conf.whole"; echo "the new file" > "$d/kn-nginx/nginx.conf"; echo "the new file" > "$d/t"; chmod 644 "$d/kn-nginx/nginx.conf"
ks_put "$d/t" "$d/kn-nginx/nginx.conf" 0644 "$me"; proxy_whole; [[ $(cat "$d/kn-nginx/nginx.conf") == "the new file" ]]
echo x > "$KS_CONF_BEFORE"; proxy_start; [[ ! -e $KS_CONF_BEFORE ]]                              # it does not run
echo x > "$KS_CONF_BEFORE"; RUNS=true; proxy_start; [[ -e $KS_CONF_BEFORE ]]     # it runs, with that one
'
[[ $(grep -c '^        start)   proxy_start; ' kiwi-stack) == 2 && $(grep -c '^        up)      proxy_whole || true; ' kiwi-stack) == 2 ]] || { echo "start and up must look for a cut-off file of the proxy first"; exit 1; }
# the master by name: its address resolved into the config the VPN client reads; 10 says "another address"
KS_TMP=$tmp bash -c '
set -euo pipefail
eval "$(sed -n "/^[rs][ey][a-z]*_file() {/,/^}/p; /^vpn_endpoint() {/,/^}/p" kiwi-stack)"
STACK_DIR=$KS_TMP/ep; STACK_PREFIX=kn; d=$STACK_DIR/kn-vpn-client; mkdir -p "$d"
printf "#!/bin/sh\n[ \"\$1\" = master.example ] && echo \"192.0.2.7 STREAM x\" || exit 2\n" > "$KS_TMP/resolver"; chmod 0755 "$KS_TMP/resolver"
KIWI_STACK_RESOLVER=$KS_TMP/resolver
printf "[Interface]\nPrivateKey = k\n[Peer]\nPublicKey = p\nEndpoint = master.example:51820\n" > "$d/wg0.conf"
rc=0; vpn_endpoint || rc=$?; [[ $rc == 10 ]]
grep -qx "Endpoint = 192.0.2.7:51820" "$d/wg0.resolved.conf" && grep -qx "PrivateKey = k" "$d/wg0.resolved.conf"
[[ $(stat -c %a "$d/wg0.resolved.conf") == 600 ]]
vpn_endpoint                                    # the same address: nothing written, 0
sed -i "s/master.example/gone.example/" "$d/wg0.conf"
vpn_endpoint                                    # no answer now: the address it had stays
sed -i "s/PrivateKey = k/PrivateKey = restored/" "$d/wg0.conf"
rc=0; vpn_endpoint || rc=$?; [[ $rc == 10 ]]
grep -qx "PrivateKey = restored" "$d/wg0.resolved.conf"
grep -qx "Endpoint = 192.0.2.7:51820" "$d/wg0.resolved.conf"
rm "$d/wg0.resolved.conf"
if vpn_endpoint 2>/dev/null; then echo "an unresolved name and no address before must fail"; exit 1; fi
sed -i "s/gone.example/203.0.113.9/" "$d/wg0.conf"
vpn_endpoint; [[ ! -e $d/wg0.resolved.conf ]]   # an address already: nothing to do
# a named master with a standby: the switch writes the standby address into wg0.conf, and the config the VPN
# client reads follows it (it kept the master address resolved before)
sed -i "s/203.0.113.9/master.example/" "$d/wg0.conf"; vpn_endpoint || true
grep -qx "Endpoint = 192.0.2.7:51820" "$d/wg0.resolved.conf"
sed -i "s/master.example/198.51.100.4/" "$d/wg0.conf"
rc=0; vpn_endpoint || rc=$?; [[ $rc == 10 ]]
grep -qx "Endpoint = 198.51.100.4:51820" "$d/wg0.resolved.conf"
vpn_endpoint                                    # the same: nothing written, 0
'
# the machine's own WireGuard keys (wg-key.sh): a key is made here, a config that names it gets it, one that names a key
# this machine does not hold is refused before anything is written
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/wgk; mkdir -p "$d/stack/kn-vpn-client" "$d/stack/kiwi/mesh" "$d/bundle/kn-vpn-client"
export KIWI_WG_DIR=$d/keys KS_STACK_ENV=$d/stack.env KS_APPLY_LOCK=$d/lock KIWI_WG_SILENT=2
KS_WG_SCRIPT=$d/wg-key.sh; ks_wg_script > "$KS_WG_SCRIPT"; chmod 0755 "$KS_WG_SCRIPT"
printf "STACK_DIR=%s\nSTACK_RUNTIME=podman\nSTACK_VPN_CONTAINER=kn-vpn-client\n" "$d/stack" > "$KS_STACK_ENV"
# the pair of RFC 7748 (6.1, Alice): the public half is the one WireGuard has
mkdir -p "$d/keys"; pub=hSDwCYkwp1R0i33ctD73Wg2/Og0mOBr066SpjqqbTmo=
echo "dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=" > "$d/keys/hSDwCYkwp1R0i33ctD73Wg2_Og0mOBr066SpjqqbTmo.key"; chmod 0600 "$d"/keys/*.key
"$KS_WG_SCRIPT" has "$pub"
new=$("$KS_WG_SCRIPT" make); "$KS_WG_SCRIPT" has "$new"; [[ $new != "$pub" ]]
[[ $(stat -c %a "$d/keys") == 700 && -z $(find "$d/keys" -type f ! -perm 600) && $(ls -A "$d/keys" | wc -l) == 2 ]]
if "$KS_WG_SCRIPT" has AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=; then echo "a key nobody made"; exit 1; fi
conf() { echo "[Interface]"; [[ -z $1 ]] || echo "# PublicKey = $1"; printf "PrivateKey = %s\nAddress = 10.8.0.5/24\nDNS = 10.8.0.1\n\n[Peer]\nPublicKey = srv\nPresharedKey = %s\nEndpoint = 192.0.2.1:51820\n" "$2" "$3"; }
conf "$pub" "" p1 > "$d/c"; chmod 0600 "$d/c"; "$KS_WG_SCRIPT" fill "$d/c"
grep -qx "PrivateKey = dwdtCnMYpX08FsFyUbJmRd9ML4frwJkqsXf7pR25LCo=" "$d/c" && grep -qx "PresharedKey = p1" "$d/c" && [[ $(stat -c %a "$d/c") == 600 ]]
conf AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA= "" p1 > "$d/c"; cp "$d/c" "$d/c2"
rc=0; "$KS_WG_SCRIPT" fill "$d/c" 2>/dev/null || rc=$?; [[ $rc == 3 ]] && cmp -s "$d/c" "$d/c2"
# an apply: refused as a whole when the key is not here
KS_BUNDLE_DIR=$d/bundle; KS_STACK_DIR=$d/stack; KS_STACK_PREFIX=kn; KS_STACK_FILES=(docker-compose.yml:0644 kn-vpn-client/wg0.conf:0600)
cp "$d/c" "$d/bundle/kn-vpn-client/wg0.conf"
if ( ks_wg_preflight ) 2>"$d/err"; then echo "a key this machine does not hold must stop the apply"; exit 1; fi
grep -q "Nothing was changed" "$d/err"
ks_put() { [[ -f $2 ]] && cmp -s "$1" "$2" && { rm -f "$1"; return 0; }; mv -f "$1" "$2"; chmod "$3" "$2"; }       # (no root here)
dest=$d/stack/kn-vpn-client/wg0.conf; trial=$d/keys/trial/vpn-client
ks_enable() { echo "$*" >> "$d/enabled"; }
conf "" old0000 p0 > "$dest"; conf "$new" "" p1 > "$d/bundle/kn-vpn-client/wg0.conf"
ks_wg_preflight; ks_wg_put kn-vpn-client/wg0.conf 0600
priv=$(cat "$d/keys/$(tr "/+" "_-" <<< "${new%=}").key")
grep -qx "PrivateKey = $priv" "$dest"; [[ ! -e $d/stack/kn-vpn-client/.kiwi-wg-new && $(cat "$trial/dest") == "$dest" ]]
grep -qx "PrivateKey = old0000" "$trial/one"; grep -qx "PrivateKey = $priv" "$trial/two"
ks_wg_put kn-vpn-client/wg0.conf 0600; [[ -s $trial/dest ]]              # the same again: the trial goes on
# the trial: the container still runs with the config from before (its restart is held), then with this one
mkdir -p "$d/bin"; export PATH=$d/bin:$PATH KIWI_STACK_BIN=$d/bin/kiwi-stack
cat > "$d/bin/podman" <<P
#!/bin/bash
case \$* in *inspect*) cat "$d/started" ;; *ping*) grep -q "\$(sed -n "s/^PrivateKey = //p" "$dest")" "$d/known" ;; esac
P
printf "#!/bin/bash\necho \"\$*\" >> \"%s\"\n" "$d/restarts" > "$d/bin/kiwi-stack"
printf "#!/bin/bash\nexit 0\n" > "$d/bin/logger"; cp "$d/bin/logger" "$d/bin/systemctl"; chmod 0755 "$d"/bin/*
echo "old0000" > "$d/known"; : > "$d/restarts"
echo "2020-01-01 00:00:00.5 +0000 UTC" > "$d/started"
"$KS_WG_SCRIPT" watch; [[ -s $trial/dest && ! -s $d/restarts ]]          # not in use yet: nothing is asked, nothing changes
[[ $("$KS_WG_SCRIPT" state) == "vpn-client $new trial" ]]
rm "$d/started"
printf "#!/bin/bash\n[[ \$1 != show ]] || date -d \"+1 min\" \"+%%a %%F %%T UTC\"\n" > "$d/bin/systemctl"
"$KS_WG_SCRIPT" watch; [[ -e $trial/used ]]      # the unit ran but Podman already removed the container
date -d "+1 min" "+%F %T.1 %z CET" > "$d/started"
"$KS_WG_SCRIPT" watch; "$KS_WG_SCRIPT" watch; [[ ! -s $d/restarts ]]     # silent, not for long enough
sleep 2.1; "$KS_WG_SCRIPT" watch > "$d/said"                             # the master does not know the new key: the one from before
grep -q "takes its other WireGuard key" "$d/said"; grep -qx "PrivateKey = old0000" "$dest"; [[ $(cat "$d/restarts") == vpn-restart ]]
"$KS_WG_SCRIPT" watch > "$d/said"; grep -q "stays with that" "$d/said"; [[ ! -e $trial && $(cat "$d/keys/back-vpn-client") == "$new" ]]
ks_wg_put kn-vpn-client/wg0.conf 0600; [[ -s $trial/dest && ! -e $d/keys/back-vpn-client ]]     # the next apply tries it again
echo "$priv" > "$d/known"; date -d "+2 min" "+%F %T.1 %z CET" > "$d/started"
"$KS_WG_SCRIPT" watch > "$d/said"; grep -q "answers with the new WireGuard key" "$d/said"; [[ ! -e $trial ]]
[[ $("$KS_WG_SCRIPT" state) == "vpn-client $new works" ]]
# a trial cut off while it was written down (no dest): there is none, and the next one starts anew
rm "$dest"; conf "" old0000 p0 > "$dest"; mkdir -p "$trial"; echo x > "$trial/one"; "$KS_WG_SCRIPT" watch; ks_wg_put kn-vpn-client/wg0.conf 0600
grep -qx "PrivateKey = old0000" "$trial/one"
# the switch to the standby wrote another address into the config meanwhile: the other key goes there too
sed -i "s/192.0.2.1:/192.0.2.9:/" "$dest"; echo old0000 > "$d/known"; "$KS_WG_SCRIPT" watch; sleep 2.1; "$KS_WG_SCRIPT" watch >/dev/null
grep -qx "PrivateKey = old0000" "$dest"; grep -qx "Endpoint = 192.0.2.9:51820" "$dest"
# keys no config names any more go; the ones of a trial, of a config and the ones given stay
"$KS_WG_SCRIPT" tidy "$pub"; [[ $(ls "$d/keys"/*.key | wc -l) == 2 ]]
"$KS_WG_SCRIPT" watch >/dev/null; "$KS_WG_SCRIPT" tidy; [[ -z $(ls "$d/keys"/*.key 2>/dev/null) ]]
# a trial whose files are not all there (a power cut while it was taken away): the config in place stays as it is
cp "$dest" "$d/c"; echo nobody > "$d/known"
for gone in "one two" one; do
    mkdir -p "$trial"; cp "$dest" "$trial/two"; echo x > "$trial/one"; for f in $gone; do rm "$trial/$f"; done
    echo 0 > "$trial/wait"; : > "$trial/used"; echo "$dest" > "$trial/dest"
    "$KS_WG_SCRIPT" watch; "$KS_WG_SCRIPT" watch; cmp "$dest" "$d/c"; [[ ! -e $trial ]]
done
# neither key was made here (another server, a new peer): no trial
conf "" aaaa p0 > "$dest"; conf "" bbbb p1 > "$d/bundle/kn-vpn-client/wg0.conf"; ks_wg_preflight; ks_wg_put kn-vpn-client/wg0.conf 0600; [[ ! -e $trial ]]
KS_FILES[stack/kn-vpn-client/wg0.conf]=$(conf "$pub" "" p1 | base64 -w0)       # (embedded in a role script; its key went above)
if ( ks_wg_preflight ) 2>/dev/null; then echo "an embedded config: a key that is not here must stop it too"; exit 1; fi
unset "KS_FILES[stack/kn-vpn-client/wg0.conf]"
# a key made elsewhere (installed anew) that the config names: tried like one of its own, on a machine that has no script yet
rm "$KS_WG_SCRIPT"; ks_wg_install() { ks_wg_script > "$KS_WG_SCRIPT"; chmod 0755 "$KS_WG_SCRIPT"; }; rm -f "$d/enabled"
conf "" bbbb p1 > "$d/bundle/kn-vpn-client/wg0.conf"; ks_wg_put kn-vpn-client/wg0.conf 0600; [[ ! -e $KS_WG_SCRIPT && ! -e $d/enabled ]]
conf "$pub" cccc p2 > "$d/bundle/kn-vpn-client/wg0.conf"; ks_wg_preflight; ks_wg_put kn-vpn-client/wg0.conf 0600
[[ -x $KS_WG_SCRIPT && $(cat "$d/enabled") == "--now kiwi-wg-key.timer" ]]
grep -qx "PrivateKey = bbbb" "$trial/one"; grep -qx "PrivateKey = cccc" "$dest"
'
# no VPN client any more (the machine's own WireGuard): a route of the mesh into a stack network goes, another stays
KS_TMP=$tmp bash -c '
set -euo pipefail
eval "$(sed -n "/^mesh_route() {/,/^}/p" kiwi-stack)"
mkdir -p "$KS_TMP/mr"; log=$KS_TMP/mr/log
ip() { if [[ $1 == route && $2 == show ]]; then printf "10.8.0.0/16 via 172.128.0.2 dev podman1\n10.8.0.0/16 dev kiwi-mesh-a proto static scope link src 10.8.0.3\n"; else echo "ip $*" >> "$log"; fi; }
STACK_MESH_SUBNET=10.8.0.0/16; STACK_MESH_VIA=
mesh_route
[[ $(cat "$log") == "ip route del 10.8.0.0/16 via 172.128.0.2 dev podman1" ]]
'
# `kiwi-stack mesh-route`: the unit of the container the mesh goes through runs it after each start
# (kiwi-modules 0.159.0), in both runtimes a verb
[[ $(grep -c '^        mesh-route) mesh_route ;;$' kiwi-stack) == 2 ]] || { echo "mesh-route is not a verb of both runtimes"; exit 1; }
# Docker has its own bridge rules. A mesh route alone is no reason to trust
# another source or change how the host filters bridged traffic.
bash -euo pipefail -c '
. ./lib.sh
KS_STACK_RUNTIME=docker KS_STACK_MESH_SUBNET=10.8.0.0/16 KS_STACK_MESH_VIA=172.18.0.4
systemctl() { return 0; }
ks_stack_subnets() { echo 172.18.0.0/16; }
ks_fw_list() { :; }
firewall-cmd() { echo "$*"; }
modprobe() { echo "$*"; }
sysctl() { echo "$*"; }
ks_write() { cat; }
[[ -z $(ks_firewall_trust_stack; ks_firewall_trust_mesh) ]]
'
# the verbs that run without lib.sh (address, standalone) call no function only lib.sh has (address called
# ks_replace and failed from 0.9.9 on: the research of 13 Dec 2026)
block=$(sed -n '/^if \[\[ ${1:-} == address \]\]; then/,/^fi$/p' kiwi-stack)
[[ -n $block ]] || { echo "the address verb was not found"; exit 1; }
for f in $(grep -o 'ks_[a-z_]*' <<<"$block" | sort -u); do
    grep -q "^$f()" kiwi-stack || { echo "the address verb calls $f, which only lib.sh has"; exit 1; }
done
# the address where NetworkManager runs the network (Fedora CoreOS, uCore): the profile is changed and brought up; when the
# router does not show at the new address, the profile and the connection from before are back (0.9.70)
mkdir -p "$tmp/nm/bin" "$tmp/nm/etc"
cat > "$tmp/nm/bin/stub" <<'E'
#!/bin/bash
d=${NM:?}; n=${0##*/}
case "$n $*" in
    "ip -o -4 route show default") echo "default via 10.79.0.1 dev enp1s0" ;;
    "ip -o -4 addr show dev enp1s0"*) echo "2: enp1s0    inet $(cat "$d/has") brd x" ;;
    "ip neigh show"*) [[ -e $d/router ]] && echo "10.79.0.1 lladdr 52:54:00:00:00:01 REACHABLE" ;;
    "systemctl is-active"*) exit 3 ;;
    "ping "*) exit 1 ;;
    "nmcli -g GENERAL.CONNECTION device show enp1s0") cat "$d/up" ;;
    "nmcli -t -f NAME connection show") cat "$d/profiles" ;;
    "nmcli connection add"*) echo "$n $*" >> "$d/log"; echo kiwi-static >> "$d/profiles" ;;
    "nmcli connection delete"*) echo "$n $*" >> "$d/log"; sed -i /kiwi-static/d "$d/profiles" ;;
    "nmcli connection up kiwi-static"*) echo "$n $*" >> "$d/log"; echo kiwi-static > "$d/up"; echo 10.79.0.119/24 > "$d/has" ;;
    "nmcli connection up Wired connection 1"*) echo "$n $*" >> "$d/log"; echo "Wired connection 1" > "$d/up"; echo 10.79.0.121/24 > "$d/has" ;;
    "nmcli "*) echo "$n $*" >> "$d/log" ;;
esac
exit 0
E
chmod +x "$tmp/nm/bin/stub"
for n in ip systemctl networkctl ping nmcli sleep; do ln -sf stub "$tmp/nm/bin/$n"; done
nm_try() { # [ARGS]: the verb with the stand-ins, from a machine on DHCP
    : > "$tmp/nm/log"; echo "Wired connection 1" > "$tmp/nm/up"; echo "Wired connection 1" > "$tmp/nm/profiles"; echo 10.79.0.121/24 > "$tmp/nm/has"
    NM=$tmp/nm PATH=$tmp/nm/bin:$PATH bash -euo pipefail -c "${block//\/etc\/NetworkManager/$tmp/nm/etc}" x address "$@"
}
[[ $(nm_try) == "enp1s0 10.79.0.121/24 dhcp" ]] || { echo "the address under NetworkManager is not said: $(nm_try)"; exit 1; }
touch "$tmp/nm/router"
nm_try 10.79.0.119/24 10.79.0.1 10.79.0.1 | grep -q "enp1s0 has 10.79.0.119/24 now" || { echo "the new address was not taken"; exit 1; }
grep -q "connection modify kiwi-static ipv4.method manual ipv4.addresses 10.79.0.119/24 ipv4.gateway 10.79.0.1 ipv4.dns 10.79.0.1" "$tmp/nm/log"
rm "$tmp/nm/router"
if nm_try 10.79.0.119/24 10.79.0.9 2>/dev/null; then echo "an address without its router must fail"; exit 1; fi
[[ $(cat "$tmp/nm/up") == "Wired connection 1" && $(cat "$tmp/nm/has") == 10.79.0.121/24 ]] || { echo "the connection from before is not back"; exit 1; }
if grep -q kiwi-static "$tmp/nm/profiles"; then echo "the profile that did not work is still there"; exit 1; fi
# With systemd-networkd the card takes its address from the file on reconfigure.
# Without that file the original DHCP profile takes over.
nd=$tmp/networkd
mkdir -p "$nd/bin" "$nd/etc"
cat > "$nd/bin/stub" <<'E'
#!/bin/bash
cd "$ND" || exit 1
case "${0##*/} $*" in
    "systemctl is-active --quiet systemd-networkd") ;;
    "networkctl status enp1s0") echo "State: routable (configured)" ;;
    "networkctl reload") echo reload >> log ;;
    "networkctl reconfigure enp1s0")
        file=etc/05-kiwi-lan.network
        if [[ -f $file ]]; then addr=$(sed -n 's/^Address=//p' "$file"); else addr=10.79.0.121/24; fi
        echo "reconfigure $addr" >> log
        [[ ! -e refuse ]] || { rm refuse; exit 1; }
        echo "$addr" > has ;;
    "ip -o -4 route show default") echo "default via 10.79.0.1 dev enp1s0" ;;
    "ip -o -4 addr show dev enp1s0"*) echo "2: enp1s0 inet $(cat has) brd x" ;;
    "ip neigh show 10.79.0.1 dev enp1s0") echo "10.79.0.1 lladdr 52:54:00:00:00:01 REACHABLE" ;;
    "sleep "*) ;;
    *) exit 1 ;;
esac
E
chmod +x "$nd/bin/stub"
for n in ip systemctl networkctl ping nmcli sleep; do ln -s stub "$nd/bin/$n"; done
nd_try() {
    ND=$nd KS_SYS_NET=$nd/sys PATH=$nd/bin:$PATH bash -euo pipefail -c "${block//\/etc\/systemd\/network/$nd/etc}" x address "$@"
}
nd_fail() {
    local rc=0
    : > "$nd/log"
    nd_try "$1" "$2" 2>"$nd/err" || rc=$?
    [[ $rc == 4 ]] || { echo "The failed address change returned $rc instead of 4."; cat "$nd/err"; exit 1; }
    diff -u <(printf 'reload\nreconfigure %s\n' "$1" "$3") "$nd/log"
}
lan=$nd/etc/05-kiwi-lan.network
echo 10.79.0.121/24 > "$nd/has"
nd_fail 10.79.0.119/24 10.79.0.9 10.79.0.121/24
[[ ! -e $lan && $(nd_try) == "enp1s0 10.79.0.121/24 dhcp" ]]
nd_try 10.79.0.119/24 10.79.0.1 10.79.0.2 10.79.0.3 | grep -q "enp1s0 has 10.79.0.119/24 now"
[[ $(nd_try) == "enp1s0 10.79.0.119/24 fixed" ]]
diff -u <(printf '%s\n' '[Match]' Name=enp1s0 '[Network]' DHCP=no IPv6AcceptRA=yes Address=10.79.0.119/24 Gateway=10.79.0.1 DNS=10.79.0.2 DNS=10.79.0.3) <(grep -vE '^#|^$' "$lan")
nd_try 10.79.0.120/24 10.79.0.1 10.79.0.4 | grep -q "enp1s0 has 10.79.0.120/24 now"
[[ $(grep '^DNS=' "$lan") == DNS=10.79.0.4 && $(nd_try) == "enp1s0 10.79.0.120/24 fixed" ]]
cp "$lan" "$nd/before"
nd_fail 10.79.0.122/24 10.79.0.9 10.79.0.120/24
cmp "$lan" "$nd/before"
[[ $(nd_try) == "enp1s0 10.79.0.120/24 fixed" ]]
# A failed reconfigure must also put the working file back for the next boot.
touch "$nd/refuse"
nd_fail 10.79.0.122/24 10.79.0.1 10.79.0.120/24
cmp "$lan" "$nd/before"
# A calendar timer that runs and gets another time is stopped before systemd reads it, and counts from now when it starts
# again: else it fires at once when the new time lies between its last run and now (tests/timer-systemd.sh shows that with
# systemd itself). A persistent one: its stamp set to now, also when it does not run or its unit is new (turned off and on
# again: the stamp stays on the disk). Any other: disabled and enabled anew. One that is as it was is left alone.
out=$(KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
T=$KS_TMP/timer; mkdir -p "$T/units" "$T/stamps"; me=$(id -un):$(id -gn); : > "$T/log"; : > "$T/active"
KS_SYSTEMD_DIR=$T/units KS_TIMER_STAMPS=$T/stamps KS_RELOAD_MARK=$T/read
ks_write() { mkdir -p "$(dirname "$1")"; cat > "$1.tmp"; ks_put "$1.tmp" "$1" "${2:-0644}" "$me"; }
systemctl() { case $1 in is-active) grep -qx "$3" "$T/active" ;; *) echo "$*" >> "$T/log" ;; esac; }
did() { tr "\n" ";" < "$T/log"; : > "$T/log"; }
old() { echo "$(( ($(date +%s) - $(stat -c %Y "$T/stamps/stamp-kiwi-stack-update.timer")) / 3600 )) h old"; }
weekly() { printf "%s\n" "[Timer]" "OnCalendar=$1" "Persistent=true" | ks_timer kiwi-stack-update.timer; }
daily() { printf "%s\n" "[Timer]" "OnCalendar=$1" "Persistent=false" | ks_timer kiwi-stack-vpn-restart.timer; }
weekly "Sun 00:00"; daily "04:00"; echo "new: $(did)"
printf "%s\n" kiwi-stack-update.timer kiwi-stack-vpn-restart.timer > "$T/active"; touch -d "3 days ago" "$T/stamps/stamp-kiwi-stack-update.timer"
weekly "Sun 00:00"; daily "04:00"; echo "as they were: $(did)"
weekly "Mon 03:30"; echo "the weekly one, another day: $(did) its stamp is $(old)"
daily "05:00"; echo "the daily one, another hour: $(did)"
: > "$T/active"; weekly "Tue 03:30"; daily "06:00"; echo "neither runs: $(did)"
three() { touch -d "3 days ago" "$T/stamps/stamp-kiwi-stack-update.timer"; }
three; weekly "Tue 03:30"; echo "as it was, does not run: $(did) $(old)"
three; weekly "Wed 03:30"; echo "another day, does not run: $(did) $(old)"
three; rm "$T/units/kiwi-stack-update.timer"; weekly "Thu 03:30"; echo "turned off and on again: $(did) $(old)"
rm "$T/stamps/stamp-kiwi-stack-update.timer" "$T/units/kiwi-stack-update.timer"; weekly "Thu 03:30"; echo "never ran: $(did) $(ls "$T/stamps")"') || { echo "a timer with another time ended early: $out"; exit 1; }
[[ $out == "new: daemon-reload;daemon-reload;
as they were: 
the weekly one, another day: stop kiwi-stack-update.timer;daemon-reload;start kiwi-stack-update.timer; its stamp is 0 h old
the daily one, another hour: disable -q --now kiwi-stack-vpn-restart.timer;daemon-reload;enable -q --now kiwi-stack-vpn-restart.timer;
neither runs: daemon-reload;daemon-reload;
as it was, does not run:  72 h old
another day, does not run: daemon-reload; 0 h old
turned off and on again: daemon-reload; 0 h old
never ran: daemon-reload; " ]] || { echo "a timer with another time:"; echo "$out"; exit 1; }
[[ $(grep -c "^        ks_timer kiwi-stack-\(update\|vpn-restart\).timer <<UNIT$" lib.sh) == 2 ]] || { echo "the two calendar timers must go through ks_timer"; exit 1; }
# a part's own calendar timer goes the same way (ks_stack_unpack), any other unit of a part is only written
[[ $(sed -n '/^ks_stack_unpack() {/,/^}/p' lib.sh | grep -c 'ks_timer "$unit"') == 1 ]] || { echo "the parts' calendar timers must go through ks_timer"; exit 1; }
# and one that was stopped with the stack while its time passed counts from now when the stack starts (timers_from_now): not
# one that asks for its missed run, one that runs, one that never ran since the machine started, or one without a calendar
out=$(KS_TMP=$tmp bash -c '
set -euo pipefail
eval "$(sed -n "/^timers_from_now() {/,/^}/p" kiwi-stack)"
KS_SYSTEMD_DIR=$KS_TMP/tfn; mkdir -p "$KS_SYSTEMD_DIR"; cd "$KS_SYSTEMD_DIR"
STACK_UNITS="past.timer kept.timer runs.timer boot.timer every.timer part.service"
printf "[Timer]\nOnCalendar=daily\n" | tee past.timer runs.timer > boot.timer; printf "[Timer]\nOnCalendar=daily\nPersistent=true\n" > kept.timer
printf "[Timer]\nOnUnitActiveSec=1h\n" > every.timer; : > part.service
systemctl() { case "$1 ${*: -1}" in "is-active runs.timer") return 0 ;; "is-active "*) return 3 ;; "show boot.timer") echo 0 ;; "show "*) echo 512 ;; *) echo "$*" ;; esac; }
timers_from_now; rm past.timer; echo "--"; timers_from_now')
[[ $out == "disable -q past.timer
daemon-reload
enable -q past.timer
--" ]] || { echo "timers at a start of the stack:"; echo "$out"; exit 1; }
# the daily VPN restart emptied (a node on the network's own master): its timer and service go (0.9.60)
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/vr; mkdir -p "$d/units"; log=$d/log
touch "$d/units/kiwi-stack-vpn-restart.timer" "$d/units/kiwi-stack-vpn-restart.service"
ks_unit() { cat >/dev/null; }; ks_enable() { echo "enable $*" >> "$log"; }; ks_disable() { echo "disable $*" >> "$log"; }
systemctl() { echo "systemctl $*" >> "$log"; }
KS_SYSTEMD_DIR=$d/units KS_ROLE_DAILY_VPN_RESTART="" KS_ROLE_WEEKLY_UPDATE="" KS_STACK_RUNTIME=podman KS_ROLE=node
KS_STACK_MODULES=(vpn-client) KS_STACK_VPN_CONTAINER=km-vpn-client KS_STACK_DIR=$d KS_STACK_PREFIX=km
ks_stack_units
grep -qx "disable --now kiwi-stack-vpn-restart.timer" "$log"
[[ ! -e $d/units/kiwi-stack-vpn-restart.timer && ! -e $d/units/kiwi-stack-vpn-restart.service ]]
'
# the weekly update emptied: never. Its timer and service go, and a retry that waits (0.9.84; the machine went on updating)
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
d=$KS_TMP/wu; mkdir -p "$d/units"; log=$d/log; : > "$log"
touch "$d/units/kiwi-stack-update.timer" "$d/units/kiwi-stack-update.service"
ks_unit() { cat >/dev/null; echo "unit $1" >> "$log"; }; ks_enable() { echo "enable $*" >> "$log"; }; ks_disable() { echo "disable $*" >> "$log"; }
systemctl() { echo "systemctl $*" >> "$log"; }
KS_SYSTEMD_DIR=$d/units KS_ROLE_DAILY_VPN_RESTART="" KS_STACK_RUNTIME=podman KS_ROLE=node
KS_STACK_MODULES=(dns) KS_STACK_VPN_CONTAINER="" KS_STACK_DIR=$d KS_STACK_PREFIX=km
KS_ROLE_WEEKLY_UPDATE="Sun *-*-* 00:00" ks_stack_units
grep -qx "enable --now kiwi-stack-update.timer" "$log"
if grep -q "disable" "$log"; then echo "a weekly update that is set must stay"; exit 1; fi
: > "$log"
KS_ROLE_WEEKLY_UPDATE="" ks_stack_units
grep -qx "disable --now kiwi-stack-update.timer" "$log" || { echo "the weekly update emptied keeps its timer"; exit 1; }
[[ ! -e $d/units/kiwi-stack-update.timer && ! -e $d/units/kiwi-stack-update.service ]]
grep -q "systemctl stop kiwi-stack-update-again" "$log"
grep -qx "systemctl daemon-reload" "$log"
'
# one image that cannot be pulled (and no copy here): the rest goes on, the apply fails at its end (C1)
bash -c '
set -euo pipefail
. ./lib.sh
podman() { if [[ $1 == pull ]]; then [[ $3 != bad:* ]]; else return 1; fi; }
/usr/local/bin/kiwi-stack() { :; }
ks_image_here() { return 1; }; ks_stack_make_room() { :; }; sleep() { :; }
KS_STACK_RUNTIME=podman KS_STACK_AUTO_UPDATE=registry KS_STACK_IMAGES=(good:1 bad:1 also:2)
ks_stack_pull 2>/dev/null
[[ ${KS_PULL_MISSING[*]} == "bad:1" ]]
ks_or_missing "a step failed" 2>/dev/null           # with a missing image: noted, and on
KS_PULL_MISSING=()
if (ks_or_missing "a step failed" 2>/dev/null); then echo "ks_or_missing must end the apply without a missing image"; exit 1; fi
'
# the check after an apply's start judges what that apply did: the stack as it was at its start (a snapshot: a
# container that restarts itself every few minutes is not well at it) and what it restarted. When the check fails, the
# apply says so, runs its later steps (the parts kept ready, the units) and fails at its end (the review of #84)
out=$(KS_VERIFY_SNAP=$tmp/apply-snapshot bash -c '
set -euo pipefail
. ./lib.sh
trap '\''echo "ERR trap: $BASH_COMMAND" >&2; exit 9'\'' ERR; set -E      # as the role script runs it
KS_STACK_RUNTIME=podman KS_STACK_SERVICES=(kn-a kn-b kn-c kn-d kn-e)
podman() { case ${5:-} in kn-a) echo "aaa running healthy" ;; kn-e) echo "eee running" ;; *) return 125 ;; esac; }
systemctl() { case $2 in kn-b.service) echo activating ;; kn-d.service) echo failed; return 3 ;; *) echo inactive; return 3 ;; esac; }
ks_stack_snapshot; cat "$KS_VERIFY_SNAP"
/usr/local/bin/kiwi-stack() { echo "kiwi-stack $* (snapshot ${KS_VERIFY_SNAPSHOT##*/}, restarted: ${KS_VERIFY_RESTARTED:-none})"; return 1; }
ks_warn() { echo "warning: ${1%%;*}"; }
ks_stack_verify kn-a kn-e; echo "goes on"
(ks_stack_verified) 2>&1 || echo "failed at its end ($?)"
KS_VERIFY_FAILED=0; ks_stack_verified; echo "passes when it passed"' 2>&1)
[[ $out == "kn-a aaa running healthy
kn-b - restarting -
kn-c - absent -
kn-d - failed -
kn-e eee running -
kiwi-stack verify (snapshot apply-snapshot, restarted: kn-a kn-e)
warning: the stack is not up — the containers above are not running, or not healthy (kiwi-stack logs <name>)
goes on
error: the stack is not up: the containers named above are not running, or not healthy after what this apply did (kiwi-stack logs <name>)
failed at its end (76)
passes when it passed" ]] || { echo "verify in an apply:"; echo "$out"; exit 1; }
for f in ks_stack_apply ks_stack_parts; do
    body=$(sed -n "/^$f() {/,/^}/p" lib.sh)
    grep -q '^    ks_stack_snapshot' <<<"$body" && grep -qxF '    if (( restarted )); then ks_stack_verify all; else ks_stack_verify "${touched[@]}"; fi' <<<"$body" \
        && grep -qxF '    ks_stack_verified' <<<"$body" || { echo "$f must take the snapshot first, check what it touched, and fail at its end"; exit 1; }
done
# an update that waited for an apply in vain (exit 75) is no failed unit: it runs again in 6 hours
grep -A4 '^ExecStart=/usr/local/bin/kiwi-stack update$' lib.sh | grep -qx 'SuccessExitStatus=75' || { echo "kiwi-stack-update.service must take 75"; exit 1; }
# The network's names from its zone (lib.sh: ks_names_view, ks_names_write, ks_stack_names; kiwi-server's zone.py has
# the zone's format, its docs/design/one-address.md says why a name has one address)
KS_TMP=$tmp bash -c '
set -euo pipefail
. ./lib.sh
view() { ks_names_view "$@" | LC_ALL=C sort; }       # (unsorted from awk: ks_names_write sorts what it writes)
d=$KS_TMP/names; mkdir -p "$d/stack/km-pihole/names"; z=$d/zone.tsv
tr "|" "\t" > "$z" <<ZONE
kiwi-zone|1|kiwi|gate|gate-b
A|chat.quince.kiwi|-|-|mesh-only,moving|10.8.0.40|10.9.0.40
A|gate-b.kiwi|-|-|-|10.8.0.2|10.9.0.2
A|gate.kiwi|-|-|-|10.8.0.1|10.9.0.1
A|lime-boot.kiwi|-|-|-|10.8.240.6|10.9.240.6
A|m1.kiwi|-|-|-|10.8.0.6|10.9.0.6
A|nas.kiwi|-|-|extra|192.168.1.50|192.168.1.50
A|pihole.m1.kiwi|-|-|-|10.8.0.6|10.9.0.6
A|quince.kiwi|-|-|-|10.8.0.40|10.9.0.40
A|v6.kiwi|-|-|extra|fd00::5|fd00::5
TXT|10-10-0-0-16._kiwi-share.kiwi|-|-|-|"cloud.sh3"|-
TXT|_kiwi-master.kiwi|-|-|-|"gate.kiwi"|"gate-b.kiwi"
ZONE
# every name at its one address: the first master'"'"'s column, whoever answers
one=$(cat <<ZONE
10.8.0.1 gate.kiwi
10.8.0.2 gate-b.kiwi
10.8.0.40 chat.quince.kiwi
10.8.0.40 quince.kiwi
10.8.0.6 m1.kiwi
10.8.0.6 pihole.m1.kiwi
10.8.240.6 lime-boot.kiwi
192.168.1.50 nas.kiwi
fd00::5 v6.kiwi
ZONE
)
[[ $(view "$z") == "$one" && $(view "$z" gate) == "$one" && $(view "$z" nobody) == "$one" ]] || { echo "the view of the one addresses is wrong"; exit 1; }
# the second master'"'"'s own column: each name at its place in its range for phones
phones=$(cat <<ZONE
10.9.0.1 gate.kiwi
10.9.0.2 gate-b.kiwi
10.9.0.40 chat.quince.kiwi
10.9.0.40 quince.kiwi
10.9.0.6 m1.kiwi
10.9.0.6 pihole.m1.kiwi
10.9.240.6 lime-boot.kiwi
192.168.1.50 nas.kiwi
fd00::5 v6.kiwi
ZONE
)
[[ $(view "$z" gate-b) == "$phones" ]] || { echo "the view of the second master'"'"'s range is wrong"; exit 1; }
# a second address, in IPv6: beside the first one, never in its place; a machine without one ("-") has only the first
{ cat "$z"; printf "AAAA\tquince.kiwi\t-\t-\t-\tfd00:1::40\tfd00:1::40\nAAAA\tm1.kiwi\t-\t-\t-\t-\t-\n"; } > "$d/both.tsv"
[[ $(view "$d/both.tsv" gate) == "$(printf "%s\n" "$one" "fd00:1::40 quince.kiwi" | LC_ALL=C sort)" ]] || { echo "a name with both families must have both"; exit 1; }
[[ $(view "$d/both.tsv" gate-b) == "$(printf "%s\n" "$phones" "fd00:1::40 quince.kiwi" | LC_ALL=C sort)" ]] || { echo "both families in the second range"; exit 1; }
# a name twice (a machine'"'"'s and a dns.extra_records line): one address, the last line'"'"'s
printf "kiwi-zone\t1\tkiwi\tgate\nA\tnas.kiwi\t-\t-\textra\t192.168.1.50\nA\tnas.kiwi\t-\t-\t-\t10.8.0.9\n" > "$d/twice.tsv"
[[ $(view "$d/twice.tsv" gate) == "10.8.0.9 nas.kiwi" ]] || { echo "a name twice must answer once, the last line"; exit 1; }
# a zone of another format, or no zone: no view
sed "1s/^kiwi-zone\t1/kiwi-zone\t2/" "$z" > "$d/other.tsv"; : > "$d/empty.tsv"
if ks_names_view "$d/other.tsv" gate >/dev/null; then echo "a zone of another format must fail"; exit 1; fi
if ks_names_view "$d/empty.tsv" gate >/dev/null; then echo "an empty zone must fail"; exit 1; fi

# the view written into the names folder dnsmasq reads (ks_names_write VIEW DIR [ZONE]), only when the bundle says
# how this machine answers
dir=$d/stack/km-pihole/names; out=$dir/zone.hosts
[[ -z $(ks_names_write "" "$dir" "$z") && ! -e $out ]]                               # no view: nothing
# a site'"'"'s gateway, and the first master: the one addresses
[[ $(ks_names_write "one" "$dir" "$z") == "the network'"'"'s names: 9 answered here from the zone" ]]
[[ $(head -n 1 "$out") == "# kiwi-stack names: this machine'"'"'s view of the network'"'"'s zone" && $(tail -n +2 "$out") == "$one" && $(stat -c %a "$out") == 644 ]]
[[ $(ls -A "$dir") == zone.hosts ]]                                                 # (no file of its own left beside it)
inode=$(stat -c %i "$out")
[[ -z $(ks_names_write "one" "$dir" "$z") && $(stat -c %i "$out") == "$inode" ]]     # the same: left alone
[[ -z $(KS_NAMES_ZONE=$z ks_names_write "master gate" "$dir") && $(stat -c %i "$out") == "$inode" ]]     # (the agent'"'"'s copy, by default)
# the second master: both addresses of a name; its dnsmasq answers the one of the range a question came in on
[[ $(ks_names_write "master gate-b" "$dir" "$z") == *"9 answered here from the zone, and at their places in gate-b'"'"'s range for phones" ]]
[[ $(tail -n +2 "$out") == "$(printf "%s\n%s\n" "$one" "$phones" | LC_ALL=C sort -u)" && $(grep -c " m1.kiwi$" "$out") == 2 && $(grep -c " nas.kiwi$" "$out") == 1 ]]
ks_names_write "master gate" "$dir" "$z" >/dev/null; [[ $(tail -n +2 "$out") == "$one" ]]
# not one it knows, another format, no zone, no names folder: it fails, and the view there stays
for bad in "one more" "gateway home 192.168.1.0/24" "gateway home 192.168.1.0/24 gate 10.8.0.1" "master" "master ../x" \
        "master gate gate-b" "standby gate" 1; do
    if ks_names_write "$bad" "$dir" "$z" 2>"$d/said"; then echo "the view $bad must fail"; exit 1; fi
    grep -q "is not one this kiwi-stack knows" "$d/said" || { echo "the view $bad: not said"; exit 1; }
done
if ks_names_write "master gate" "$dir" "$d/other.tsv" 2>/dev/null; then echo "a zone of another format must fail"; exit 1; fi
if ks_names_write "master gate" "$dir" "$d/none.tsv" 2>"$d/said"; then echo "no zone must fail"; exit 1; fi
grep -q "no zone on this machine yet" "$d/said"
if ks_names_write "master gate" "$d/stack/kn-pihole/names" "$z" 2>"$d/said"; then echo "no names folder must fail"; exit 1; fi
grep -q "no names folder of a dns part" "$d/said"
[[ $(tail -n +2 "$out") == "$one" && $(ls -A "$dir") == zone.hosts ]]
# switched off again: the view goes (dnsmasq never has both an address from the zone and another)
[[ $(ks_names_write "" "$dir" "$z") == *"no longer answers from the zone" && ! -e $out ]]
[[ -z $(ks_names_write "" "$dir" "$z") ]]
# a names file beside it (the records an apply writes): put in its place again whenever the view is written or goes, and the
# view whenever an apply writes that file, so that dnsmasq reads it anew. It keeps a name two of its files give once, as the
# file read first, and a change of that file dropped it: the simulated network, 25 Dec 2026 (ks_names_reread)
printf "%s\n" "10.8.0.1 gate.kiwi" > "$dir/kiwi.hosts"; inode=$(stat -c %i "$dir/kiwi.hosts")
ks_names_write "one" "$dir" "$z" >/dev/null
[[ $(stat -c %i "$dir/kiwi.hosts") != "$inode" && $(cat "$dir/kiwi.hosts") == "10.8.0.1 gate.kiwi" ]] || { echo "the view must have dnsmasq read the names file again"; exit 1; }
inode=$(stat -c %i "$out"); printf "%s\n" "# none" > "$d/kiwi.new"; ks_put "$d/kiwi.new" "$dir/kiwi.hosts" 0644 "$(id -un):$(id -gn)"
[[ $(stat -c %i "$out") != "$inode" && $(tail -n +2 "$out") == "$one" ]] || { echo "the names file must have dnsmasq read the view again"; exit 1; }
inode=$(stat -c %i "$dir/kiwi.hosts"); ks_names_write "" "$dir" "$z" >/dev/null
[[ $(stat -c %i "$dir/kiwi.hosts") != "$inode" && ! -e $out && $(ls -A "$dir") == kiwi.hosts ]] || { echo "the view gone must have dnsmasq read the names file again"; exit 1; }
rm -f "$dir/kiwi.hosts"
# the role script removes itself at its end, and only itself: another apply that waits for the lock put its own there
# meanwhile, which then ended with 127 (ks_drop_script; three applies at once, the simulated network, 25 Dec 2026)
mkdir -p "$d/state"; lib=$PWD/lib.sh
printf ". %s; KS_STATE_DIR=%s; %s\nks_drop_script\n" "$lib" "$d/state" "printf true > $d/state/.next; mv $d/state/.next $d/state/role.sh" > "$d/state/role.sh"
bash "$d/state/role.sh"; [[ $(cat "$d/state/role.sh") == true ]] || { echo "the role script must leave the next one in its place"; exit 1; }
printf ". %s; KS_STATE_DIR=%s\nks_drop_script\n" "$lib" "$d/state" > "$d/state/role.sh"; bash "$d/state/role.sh"
[[ ! -e $d/state/role.sh ]] || { echo "the role script must remove itself"; exit 1; }
if declare -F ks_names_now >/dev/null; then echo "a name has one address: no master is picked for an answer any more"; exit 1; fi

# an apply (ks_stack_unpack): the view before its files where it answers from the zone, a view it no longer answers
# from goes after them, never none; and it never stops the apply
KS_STACK_DIR=$d/stack KS_STACK_PREFIX=km KS_NAMES_ZONE=$z
ks_say() { echo ":: $*"; }
KS_STACK_NAMES_VIEW="master gate"; [[ $(ks_stack_names before) == ":: the network'"'"'s names: 9 answered here from the zone" ]]
[[ $(tail -n +2 "$out") == "$one" && -z $(ks_stack_names after) ]]
KS_STACK_NAMES_VIEW=; [[ -z $(ks_stack_names before) && -e $out ]]                   # back to the records: kept until
[[ $(ks_stack_names after) == *"no longer answers from the zone" && ! -e $out ]]    # the files have them again
[[ -z $(ks_stack_names after) ]]
KS_STACK_NAMES_VIEW="master gate" KS_NAMES_ZONE=$d/none.tsv
[[ -z $(ks_stack_names before 2>&1) && ! -e $out ]]                                  # no zone here yet: nothing before,
ks_stack_names after 2>"$d/said"; grep -q "^warning: kiwi-stack: no zone on this machine yet" "$d/said"   # a warning after
KS_NAMES_ZONE=$z KS_STACK_PREFIX=kn
[[ -z $(KS_STACK_NAMES_VIEW= ks_stack_names after 2>&1) ]]                           # a machine without a dns part
'
# `kiwi-stack names [ZONE]`: a verb, a thin wrapper around the library (STACK_NAMES_VIEW of the stack.env its apply wrote)
grep -q '^if \[\[ ${1:-} == names \]\]; then$' kiwi-stack || { echo "names is not a verb"; exit 1; }
block=$(sed -n '/^if \[\[ ${1:-} == names \]\]; then$/,/^fi$/p' kiwi-stack)
grep -q 'KIWI_STACK_LIB' <<<"$block" || { echo "the names verb must read the library"; exit 1; }
for f in $(grep -o 'ks_[a-z_]*' <<<"$block" | sort -u); do
    grep -q "^$f()" lib.sh || { echo "the names verb calls $f, which lib.sh does not have"; exit 1; }
done
KS_TMP=$tmp bash -c '
set -euo pipefail
d=$KS_TMP/verb; mkdir -p "$d/stack/km-pihole/names"
printf "kiwi-zone\t1\tkiwi\tgate\nA\tgate.kiwi\t-\t-\t-\t10.8.0.1\nA\tm1.kiwi\t-\t-\t-\t10.8.0.6\n" > "$d/zone.tsv"
sed "s|/etc/kiwi-server/stack.env|$d/stack.env|g" kiwi-stack > "$d/kiwi-stack"
on() { printf "STACK_DIR=%s\nSTACK_PREFIX=km\nSTACK_RUNTIME=podman\nSTACK_NAMES_VIEW=\"%s\"\n" "$d/stack" "$1" > "$d/stack.env"; }
on "one"
KIWI_STACK_LIB=$PWD/lib.sh bash "$d/kiwi-stack" names "$d/zone.tsv" >/dev/null
[[ $(tail -n +2 "$d/stack/km-pihole/names/zone.hosts") == "10.8.0.1 gate.kiwi"$'"'"'\n'"'"'"10.8.0.6 m1.kiwi" ]]
on ""
[[ $(KIWI_STACK_LIB=$PWD/lib.sh bash "$d/kiwi-stack" names "$d/zone.tsv") == *"no longer answers from the zone" ]]
[[ ! -e $d/stack/km-pihole/names/zone.hosts ]]
on "master"
if KIWI_STACK_LIB=$PWD/lib.sh bash "$d/kiwi-stack" names "$d/zone.tsv" 2>/dev/null; then echo "kiwi-stack names: a bad view must fail"; exit 1; fi
if KIWI_STACK_LIB=$d/nothing bash "$d/kiwi-stack" names "$d/zone.tsv" 2>/dev/null; then echo "kiwi-stack names without its library must fail"; exit 1; fi
'
# a master with a second one in use says so before it stops (lib.sh: ks_leave, ks_stay): its names lead to the other one, a
# mark answers, it waits; back up, its own again. podman and docker, their wg and sleep are stand-ins
KS_TMP=$tmp bash -c '
set -euo pipefail
d=$KS_TMP/leave; mkdir -p "$d/bin" "$d/stack/km-pihole/names"; z=$d/zone.tsv; out=$d/stack/km-pihole/names/zone.hosts
printf "kiwi-zone\t1\tkiwi\tgate\tgate-b\nA\tm1.kiwi\t-\t-\t-\t10.8.0.6\t10.9.0.6\n" > "$z"
sed "s|/etc/kiwi-server/|$d/|g;s|/run/kiwi-stack|$d/run|g" kiwi-stack > "$d/kiwi-stack"; chmod +x "$d/kiwi-stack"
on() { printf "STACK_DIR=%s\nSTACK_PREFIX=km\nSTACK_RUNTIME=podman\nSTACK_SERVICES=\"km-vpn-server km-pihole km-tor\"\nSTACK_UNITS=\nSTACK_DNS_IP=\nSTACK_NAMES_VIEW=\"%s\"\n" "$d/stack" "$1" > "$d/stack.env"; }
cat > "$d/bin/podman" <<EOF
#!/bin/bash
case "\$*" in
    "exec km-vpn-server wg show all latest-handshakes") echo "wg0 KEY= \$(( \$(date +%s) - \$(cat $d/ago) ))" ;;
    "auto-update --dry-run "*) cat $d/plan ;;
    "inspect -f {{.State.Pid}} km-vpn-server") echo 4711 ;;
    *) echo "podman \$*" >> $d/log ;;
esac
EOF
for c in systemctl ip docker; do printf "#!/bin/bash\necho \"$c \$*\" >> %s\n" "$d/log" > "$d/bin/$c"; done
printf "#!/bin/bash\necho \"\$2 \${@: -1}\" > %s\n" "$d/ping" > "$d/bin/nsenter"
off() { [[ $(cat "$d/ping") == "4711 echo $1 > /proc/sys/net/ipv4/icmp_echo_ignore_all" ]] || { echo "its answer to a ping: $(cat "$d/ping")"; exit 1; }; }
printf "#!/bin/bash\necho \"sleep \$* names \$(sed 1d %s | tr \"\\\\n\" \" \")\" >> %s\n" "$out" "$d/log" > "$d/bin/sleep"
chmod +x "$d"/bin/*
export PATH=$d/bin:$PATH KIWI_STACK_LIB=$PWD/lib.sh KS_NAMES_ZONE=$z KS_LEAVING=$d/run/leaving KS_QUADLET_DIR=$d KS_APPLY_LOCK=$d/lock KS_PENDING=$d/restart-pending
ks() { : > "$d/log"; bash "$d/kiwi-stack" "$@"; }
usual="10.8.0.6 m1.kiwi"; other="10.9.0.6 m1.kiwi 192.0.2.1 _kiwi-leaving.kiwi"       # (gate-b'"'"'s range for phones, which it translates)
is() { [[ $(sed 1d "$out" | tr "\n" " ") == "$1 " ]] || { echo "the names: $(cat "$out")"; exit 1; }; }
echo 20 > "$d/ago"; on "master gate"; ks names >/dev/null; is "$usual"
[[ $(ks leave) == *"its names lead to gate-b until it is back" ]]; is "$other"; off 1       # (no answer to a ping: who sends one asks)
grep -qx "sleep 35 names $other " "$d/log"                             # it waits with the names of the other one in place
ks names >/dev/null; is "$other"                                        # (the agent, meanwhile)
[[ -z $(ks leave) && ! -s $d/log ]]                                     # said already: no second wait
ks stay; is "$usual"; [[ ! -e $d/run/leaving ]]; off 0
ks leave >/dev/null; rm "$d/run/leaving"; ks stay; is "$usual"         # the machine started again: only its disk still says it
ks leave >/dev/null; touch -d "40 minutes ago" "$d/run/leaving"; off 1; ks names >/dev/null; is "$usual"; [[ ! -e $d/run/leaving ]]; off 0      # cut off
echo 200 > "$d/ago"; [[ -z $(ks leave) && ! -e $d/run/leaving ]]; is "$usual"; echo 20 > "$d/ago"       # nobody is connected
sed -i "1s/\tgate-b//" "$z"; [[ -z $(ks leave) && ! -e $d/run/leaving ]]; sed -i "1s/$/\tgate-b/" "$z"  # one master
on "one"; [[ -z $(ks leave) && ! -e $d/run/leaving ]]; on "master gate"                 # (a site'"'"'s gateway is no master)
# stop: said and waited for before anything stops
ks stop >/dev/null 2>&1 || true
[[ $(grep -n "^sleep 35" "$d/log" | cut -d: -f1) -lt $(grep -n "^systemctl stop" "$d/log" | head -n 1 | cut -d: -f1) ]]; is "$other"; ks stay
# what waited for the update window: only when the VPN server or the DNS is among it
echo km-tor > "$d/restart-pending"; ks held >/dev/null 2>&1 || true; ! grep -q "^sleep 35" "$d/log"
printf "km-tor\nkm-vpn-server\n" > "$d/restart-pending"; ks held >/dev/null 2>&1 || true
[[ $(grep -n "^sleep 35" "$d/log" | cut -d: -f1) -lt $(grep -n "^systemctl restart" "$d/log" | head -n 1 | cut -d: -f1) ]]; is "$usual"
grep -q "^systemctl restart km-tor.service" "$d/log"; grep -q "^systemctl restart km-vpn-server.service" "$d/log"
# an apply: the same two (ks_stack_leave), and its end (ks_stack_stay)
. ./lib.sh
KS_STACK_RUNTIME=podman KS_STACK_PREFIX=km KS_STACK_DIR=$d/stack KS_STACK_NAMES_VIEW="master gate"; : > "$d/log"
ks_stack_leave km-tor km-nginx >/dev/null; [[ ! -s $d/log ]]; ks_stack_leave >/dev/null; [[ ! -s $d/log ]]
ks_stack_leave km-tor km-pihole >/dev/null; grep -q "^sleep 35" "$d/log"; is "$other"; ks_stack_stay; is "$usual"
# an update: when one of the two gets another image
block=$(sed -n "/^leans() {/p; /^leave_first() {/,/^}/p" kiwi-stack)
printf "km-tor.service pending\nkm-pihole.service false\n" > "$d/plan"; : > "$d/log"
upd() { ( set -euo pipefail; . "$d/stack.env"; declare -A RENAMED=(); for n in "$@"; do RENAMED[$n]=old:1; done
          eval "${block//\"\$0\"/\"$d/kiwi-stack\"}"; leave_first ) >/dev/null; }
upd; [[ ! -s $d/log ]]; echo "km-vpn-server.service pending" >> "$d/plan"; upd; grep -q "^sleep 35" "$d/log"
# (one whose unit names its image otherwise than its container: podman asks by the container'"'"'s name. Said when it restarts)
: > "$d/log"; rm -f "$d/run/leaving"; upd km-vpn-server; [[ ! -s $d/log ]]
'
grep -q '^        start)   proxy_start; "$0" stay' kiwi-stack && [[ $(grep -c '^    leave_first$' kiwi-stack) == 2 ]] || { echo "start and update of a master must know of the other one"; exit 1; }
[[ $(grep -c 'if any_restarted; then host_units restart --no-block; fi; images_said; exit "$UPDATE_RC"; } 8>\&- ;;$' kiwi-stack) == 2 ]] || { echo "an update must leave the stack's own units as they run when it restarted no container"; exit 1; }
# a new seed is taken from any seed the fleet says it had before: a machine that was off through two rotations has an older one
bash -c '
set -euo pipefail
. <(sed "s/\[\[ \$EUID -eq 0 \]\]/true/" lib.sh)   # (the checks run without root, too)
known() { ( set +u; KS_SEED_FROM=$1; ks_seed_before "$2" ); }
known "aaaa11112222" aaaa11112222; known "aaaa11112222 bbbb11112222" aaaa11112222; known "aaaa11112222 bbbb11112222" bbbb11112222
for none in "|aaaa11112222" "aaaa11112222|" "aaaa11112222|aaaa1111" "aaaa11112222 bbbb11112222|cccc11112222" "aaaa bbbb|aaaa bbbb x"; do
    if known "${none%|*}" "${none#*|}"; then echo "a seed the fleet never named was taken: $none"; exit 1; fi
done
# one it never named ends the apply before its first step (a role, its --stack-only, a bundle without a role): the data disks
# keys are written long before the stack. The message names both ways out, the lost file first
t=$(mktemp -d); trap "rm -rf \"$t\"" EXIT
printf "%s\n" KS_SEED_ID=bbbb11112222 KS_SEED_FROM=aaaa11112222 KS_VERSION=1 KS_ROLE=node KS_HOSTNAME=x KS_TARGET=debian KS_STACK=1 "KS_STACK_MODULES=(web)" > "$t/stack.sh"
role() ( # SEED ks_main|ks_stack_standalone ARGUMENT...: what it does, in its order
    set +eu
    . "$t/stack.sh"
    KS_STACK_ENV=$t/stack.env KS_APPLY_LOCK=$t/lock KS_STATE_DIR=$t/state KS_LOG=$t/log KS_FAILED=$t/failed KS_MARKER=$t/marker KS_STACK_DIR=$t/stack KS_STACK_USER=root KS_STACK_RUNTIME=podman
    echo "STACK_SEED_ID=$1" > "$KS_STACK_ENV"; shift
    for f in ks_silence ks_wait_dns ks_base ks_apt_proxy ks_trust_ca ks_stack_apply ks_stack_parts ks_post_script ks_stack_waits; do eval "$f() { echo \"did $f\"; }"; done
    ks_role_apply() { echo "did the data disks"; ks_stack_apply; }
    ks_detect_os() { echo debian; }; ks_log_open() { :; }; ks_bundle_known() { :; }
    "$@" )
for how in "ks_main --force" "ks_main --force --stack-only" "ks_stack_standalone $t"; do
    # shellcheck disable=SC2086
    said=$(role cccc11112222 $how 2>&1) && { echo "$how: a seed the fleet never named was taken"; exit 1; }
    [[ $said != *"did "* && $said == *"Nothing changed here"*"restore that file from the network backup"*"rotate NETWORK seed"* ]] \
        || { echo "$how: another seed must end it before its first step, and name the ways out: $said"; exit 1; }
    for seed in aaaa11112222 bbbb11112222 ""; do
        # shellcheck disable=SC2086
        said=$(role "$seed" $how 2>&1) || { echo "$how: the seed ${seed:-of nobody} was refused: $said"; exit 1; }
        [[ $said == *"did ks_silence"* && $said != *"another seed"* ]] || { echo "$how with the seed ${seed:-of nobody}: $said"; exit 1; }
    done
done
# the files of the stack ask again: what changed until then is not said there
said=$( ( set +eu; echo STACK_SEED_ID=cccc11112222 > "$t/stack.env"
    KS_STACK_ENV=$t/stack.env KS_SEED_ID=bbbb11112222 KS_SEED_FROM=aaaa11112222 KS_STACK_DIR=$t/stack KS_STACK_USER=root KS_STACK_RUNTIME=podman
    ks_stack_preflight() { exit 0; }; ks_retire_docker() { :; }; ks_stack_unpack ) 2>&1 ) && { echo "a seed the fleet never named was taken"; exit 1; }
[[ $said == *"rotate NETWORK seed"* && $said != *"Nothing changed"* && ! -e $t/stack ]] || { echo "the refusal before the files: $said"; exit 1; }
'
# its setting reaches the command's stack.env, as it was; one that is more than words is left out
bash -c '
set -euo pipefail
. ./lib.sh
[[ -z $(ks_stack_names_view) ]]
eval "STACK_NAMES_VIEW=\"$(KS_STACK_NAMES_VIEW="one" ks_stack_names_view)\""
[[ $STACK_NAMES_VIEW == "one" ]]
eval "STACK_NAMES_VIEW=\"$(KS_STACK_NAMES_VIEW="master gate-b" ks_stack_names_view)\""
[[ $STACK_NAMES_VIEW == "master gate-b" ]]
for bad in "master \$(reboot)" "master \`x\`" "master a\"b" "master a;b"; do
    [[ -z $(KS_STACK_NAMES_VIEW=$bad ks_stack_names_view 2>/dev/null) ]] || { echo "KS_STACK_NAMES_VIEW=$bad must be left out"; exit 1; }
done
'
grep -qxF '        echo "STACK_NAMES_VIEW=\"$(ks_stack_names_view)\""' lib.sh || { echo "stack.env does not say STACK_NAMES_VIEW"; exit 1; }
# what the stand-in runs below says, line by line (times as (WHEN))
expect_podman() { cat <<'EOF'
-- verify: one starts slowly, one has no check
all kn-web, kn-db running
waited 10s
-- verify: one without a check only
all kn-db running
waited 0s
-- an update to an image its container is unhealthy on (it may go back)
kn-db.service|db:1|false
kn-web.service|web:1|true
update: new images for kn-web: waiting until they are well
went back: kn-web w2 unhealthy, w1 restored
waited 15s, runs w1 (web:1 is w1), exit 0
kn-web web:1 w2 w1 back unhealthy
-- status
went back: kn-web w2 unhealthy, w1 restored (WHEN)
-- the next update: the registry still has it
update: kn-web stays on w1: the registry still has w2, which went back (WHEN)
restarted: no, runs w1, notes: 1
-- an apply that pulls it (auto_update off)
::   web:1 stays at w1: w2 went back when kn-web was updated (kiwi-stack status)
web:1 is w1
-- a newer image comes
update: kn-web: a newer image than w2 came; it is tried
update: new images for kn-web: waiting until they are well
waited 5s, runs w4, (no notes)
-- the stack's own units start again after an update only when a container of the stack restarted in it
after that one: yes
after one that found nothing newer: no
after one that did not look at the images (auto_update off): no
-- one without a check that restarts on its new image, one that stays up
kn-db.service|db:1|true
kn-web.service|web:1|false
update: new images for kn-db: waiting until they are well
went back: kn-db d2 restarting, d1 restored
waited 5s, runs d1
update: kn-db: a newer image than d2 came; it is tried
update: new images for kn-db: waiting until they are well
waited 30s, runs d3, (no notes)
-- verify: unhealthy
unhealthy: kn-web (its check: curl: (7) Failed to connect to localhost port 8080) — kiwi-stack logs kn-web
failed (1)
-- verify: never healthy
not healthy after 35s: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1), waited 35s
-- status: one look
still starting: kn-web (its health check has not said healthy yet)
all kn-web, kn-db running
waited 0s
-- verify for an apply: what the apply did not touch, or what was not well at its start, is named and it goes on
at its start: kn-web-4 running healthy; it restarted: 
not healthy after Ns, from before this apply: kn-web (its check never said healthy) — kiwi-stack logs kn-web
at its start: kn-web-4 running healthy; it restarted: kn-web
not healthy after Ns: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1)
at its start: kn-web-0 running healthy; it restarted: 
not healthy after Ns: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1)
at its start: kn-web-0 running unhealthy; it restarted: kn-web
not healthy after Ns, from before this apply: kn-web (its check never said healthy) — kiwi-stack logs kn-web
at its start: - restarting -; it restarted: 
not healthy after Ns, from before this apply: kn-web (its check never said healthy) — kiwi-stack logs kn-web
at its start: - absent -; it restarted: 
not healthy after Ns: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1)
at its start: kn-web-4 running healthy; it restarted: all
not healthy after Ns: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1)
-- one that may not go back by itself (data): it stays on its new image, the old one is kept
kn-db.service|db:1|true
kn-web.service|web:1|false
update: new images for kn-db: waiting until they are well
update: kn-db is restarting on its new image d4; old image d3 kept for a manual go-back (kiwi-stack update --go-back kn-db)
exit 1, runs d4, kept: d3
kn-db db:1 d4 d3 kept restarting
not well after its update: kn-db d4 restarting (WHEN); old image d3 kept for kiwi-stack update --go-back kn-db
-- the same image the next week: nothing to do
kn-db.service|db:1|false
kn-web.service|web:1|false
restarted: no, exit 0, kn-db db:1 d4 d3 kept restarting
-- back by hand, then forgotten
went back: kn-db d4 restarting, d3 restored
exit 0, runs d3, kept tag: 
kn-db db:1 d4 d3 back restarting
the note for kn-db is gone: the next update takes the newest image for it
(no notes)
kiwi-stack: there is no note of an update for kn-db
exit 1
kiwi-stack: no update kept kn-web on a new image (kiwi-stack status names those)
exit 1
-- a check that never says healthy in its time does not go back by itself (and kn-db, forgotten, is tried again)
kn-db.service|db:1|true
kn-web.service|web:1|true
update: new images for kn-db kn-web: waiting until they are well
update: kn-db is restarting on its new image d4; old image d3 kept for a manual go-back (kiwi-stack update --go-back kn-db)
update: kn-web is still starting after 35s on its new image w5; old image w4 kept for a manual go-back (kiwi-stack update --go-back kn-web)
exit 1, runs w5
kn-db db:1 d4 d3 kept restarting
kn-web web:1 w5 w4 kept still starting after 35s
-- a kept one without a check, up longer than the settle time since: its note goes, and the image it kept
kn-web web:1 w5 w4 kept still starting after 35s
kept tag of kn-db: 
-- unhealthy before the update already (a check that fails in every image): it takes each new image
kn-db.service|db:1|false
kn-web.service|web:1|true
update: new images for kn-web: waiting until they are well
update: kn-web was unhealthy before its update and still is: it keeps the new image
exit 0, runs w7, (no notes)
-- a new image that does not start (it never ran: back whatever the label; podman does that itself)
kn-db.service|db:1|rolled back
kn-web.service|web:1|false
update: kn-db did not start on its new image: podman put the old one back
exit 1, runs d4
kn-db db:1 d9 d4 back never started
-- the same with a note there already (podman: image by image)
update: kn-web: the registry has the image it went back to again: its note goes
went back: kn-db d10 never started, d1 restored
exit 1, runs d1
-- a registry away while a container has gone back
update: a registry did not answer; again in 0s
update: a registry did not answer; again in 0s
(tried again later)
update postponed: a registry did not answer three times; the running containers stay; tried again in 6h
not updated yet: db:1
not updated yet: web:1
exit 75, runs d1, postponed: yes, kn-web web:1 w2 w8 back unhealthy
-- two containers of one image name; one went back from the image the registry still has
update: kn-a stays on p1: the registry still has p2, which went back (WHEN)
kn-a runs p1, kn-b runs p1, pg:16 is p1, exit 0
-- the registry has the image it went back to again: the note goes
update: kn-a: the registry has the image it went back to again: its note goes
(no notes)
-- two containers of one image name, one without the label: neither goes back (going back re-tags the name)
kn-a.service|pg:16|true
kn-b.service|pg:16|true
update: new images for kn-a kn-b: waiting until they are well
update: kn-a is unhealthy on its new image p3; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-a)
update: kn-b is unhealthy on its new image p3; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-b)
kn-a runs p3, kn-b runs p3, exit 1
kn-a pg:16 p3 p1 kept unhealthy
kn-b pg:16 p3 p1 kept unhealthy
-- both with it, and a stopped container of that name elsewhere on the machine without it: neither
kn-a.service|pg:16|true
kn-b.service|pg:16|true
update: new images for kn-a kn-b: waiting until they are well
update: kn-a is unhealthy on its new image p4; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-a)
update: kn-b is unhealthy on its new image p4; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-b)
kn-a runs p4, kn-b runs p4, exit 1
kn-a pg:16 p4 p1 kept unhealthy
kn-b pg:16 p4 p1 kept unhealthy
-- every container of that name with it: both go back, each from the image it was not well on
kn-a.service|pg:16|true
kn-b.service|pg:16|true
update: new images for kn-a kn-b: waiting until they are well
went back: kn-a p5 unhealthy, p1 restored
kn-b went back already: it runs p1
kn-a runs p1, kn-b runs p1, pg:16 is p1, exit 0
kn-a pg:16 p5 p1 back unhealthy
kn-b pg:16 p5 p1 back unhealthy
-- one that never starts, its image name shared with one that runs on the new image and may not move
kn-a.service|pg:16|true
kn-b.service|pg:16|rolled back
update: kn-b did not start on its new image: podman put the old one back
update: kn-a runs p6 and starts p1 at its next start: podman put the name back for kn-b
update: new images for kn-a: waiting until they are well
kn-a runs p6, kn-b runs p1, pg:16 is p1
kn-b pg:16 p6 p1 back never started
kn-a pg:16 p6 p1 moved podman put the name back for kn-b
(status, with a note before it in the file)
went back: kn-x x2 unhealthy, x1 restored (WHEN)
went back: kn-b p6 never started, p1 restored (WHEN)
starts the old image at its next start: kn-a runs p6, its image name points at p1 (podman put the name back for kn-b, WHEN)
-- the same with a newer image, the other one with the label now: the name goes back for both
update: kn-b: a newer image than p6 came; it is tried
went back: kn-b p7 never started, p1 restored
kn-a runs p1, kn-b runs p1, pg:16 is p1
kn-b pg:16 p7 p1 back never started
-- one that ran a moment and stopped (podman removes it): it ran, so the label decides, not 'never'
kn-db.service|db:1|true
kn-web.service|web:1|false
update: new images for kn-db: waiting until they are well
update: kn-db is not running on its new image d11; old image d1 kept for a manual go-back (kiwi-stack update --go-back kn-db)
exit 1
kn-db db:1 d11 d1 kept not running
-- one in another's network restarts with it: that one is judged, not this restart
kn-dl.service|dl:1|true
kn-vpn.service|vpn:1|true
update: new images for kn-dl kn-vpn: waiting until they are well
went back: kn-vpn v2 restarting, v1 restored
kn-vpn runs v1, kn-dl runs l2, exit 0
-- a check that runs every 5 minutes (Tang): asked once at once (podman), not waited for
all kn-tang running
waited 0s
-- an apply holds the lock: the update waits and is tried again later
(a backup)
kiwi-stack: something has applied on this machine for 15 minutes: the update is tried again later
(tried again later)
exit 75
kiwi-stack: something has applied on this machine for 15 minutes: try again when it is done
exit 75
kiwi-stack: something has applied on this machine for 15 minutes: try again when it is done
exit 75
-- an apply gave a unit another name of the image its container runs, and restarted nothing: the update asks by the unit's name
restarted: no, runs w11, web:1 is w11, exit 0
podman pull -q web:1.2
-- a newer image by the unit's name: taken, and the container is made with that name
update: new images for kn-web: waiting until they are well
runs w12, made as web:1.2
-- one it is not well on, after another such apply: the unit's name goes back
update: new images for kn-web: waiting until they are well
went back: kn-web w13 unhealthy, w12 restored
runs w12 (web:1.3 is w12), exit 0
kn-web web:1.3 w13 w12 back unhealthy
-- the registry no longer has the name a container was made with: that one is asked for by its unit's name, and the update goes on
update: kn-web: the registry no longer has web:1, the name its container was made with: asked by its unit's name
update: new images for kn-web: waiting until they are well
runs w14, exit 0
-- one whose container has the name its unit names, and the registry does not have it: the update ends there, as before
not updated yet: db:1
not updated yet: web:1.5
(tried again later)
exit 125
-- a full disk, one image at a time: each is checked before its old copy goes
update: web:1 (for kn-web.service), one at a time: the disk is nearly full
update: new images for kn-web: waiting until they are well
went back: kn-web w10 unhealthy, w9 restored
waited 5s, runs w9
(the old images are looked at)
podman tag w9 web:1
(the old images are looked at)
(the old images are looked at)
EOF
}
expect_docker() { cat <<'EOF'
-- verify: one starts slowly, one has no check
all kn-web, kn-db running
waited 10s
-- verify: one without a check only
all kn-db running
waited 0s
-- an update to an image its container is unhealthy on (it may go back)
(pulled)
update: new images for kn-web: waiting until they are well
went back: kn-web w2 unhealthy, w1 restored
waited 15s, runs w1 (web:1 is w1), exit 0
kn-web web:1 w2 w1 back unhealthy
-- status
went back: kn-web w2 unhealthy, w1 restored (WHEN)
-- the next update: the registry still has it
(pulled)
update: kn-web stays on w1: the registry still has w2, which went back (WHEN)
restarted: no, runs w1, notes: 1
-- an apply that pulls it (auto_update off)
::   web:1 stays at w1: w2 went back when kn-web was updated (kiwi-stack status)
web:1 is w1
-- a newer image comes
(pulled)
update: kn-web: a newer image than w2 came; it is tried
update: new images for kn-web: waiting until they are well
waited 5s, runs w4, (no notes)
-- the stack's own units start again after an update only when a container of the stack restarted in it
after that one: yes
after one that found nothing newer: no
after one that did not look at the images (auto_update off): no
-- one without a check that restarts on its new image, one that stays up
(pulled)
update: new images for kn-db: waiting until they are well
went back: kn-db d2 restarting, d1 restored
waited 5s, runs d1
(pulled)
update: kn-db: a newer image than d2 came; it is tried
update: new images for kn-db: waiting until they are well
waited 30s, runs d3, (no notes)
-- verify: unhealthy
unhealthy: kn-web (its check: curl: (7) Failed to connect to localhost port 8080) — kiwi-stack logs kn-web
failed (1)
-- verify: never healthy
not healthy after 35s: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1), waited 35s
-- status: one look
still starting: kn-web (its health check has not said healthy yet)
all kn-web, kn-db running
waited 0s
-- verify for an apply: what the apply did not touch, or what was not well at its start, is named and it goes on
at its start: kn-web-4 running healthy; it restarted: 
not healthy after Ns, from before this apply: kn-web (its check never said healthy) — kiwi-stack logs kn-web
at its start: kn-web-4 running healthy; it restarted: kn-web
not healthy after Ns: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1)
at its start: kn-web-0 running healthy; it restarted: 
not healthy after Ns: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1)
at its start: kn-web-0 running unhealthy; it restarted: kn-web
not healthy after Ns, from before this apply: kn-web (its check never said healthy) — kiwi-stack logs kn-web
at its start: - restarting -; it restarted: 
not healthy after Ns, from before this apply: kn-web (its check never said healthy) — kiwi-stack logs kn-web
at its start: - absent -; it restarted: 
not healthy after Ns: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1)
at its start: kn-web-4 running healthy; it restarted: all
not healthy after Ns: kn-web (its check never said healthy) — kiwi-stack logs kn-web
failed (1)
-- one that may not go back by itself (data): it stays on its new image, the old one is kept
(pulled)
update: new images for kn-db: waiting until they are well
update: kn-db is restarting on its new image d4; old image d3 kept for a manual go-back (kiwi-stack update --go-back kn-db)
exit 1, runs d4, kept: d3
kn-db db:1 d4 d3 kept restarting
not well after its update: kn-db d4 restarting (WHEN); old image d3 kept for kiwi-stack update --go-back kn-db
-- the same image the next week: nothing to do
(pulled)
restarted: no, exit 0, kn-db db:1 d4 d3 kept restarting
-- back by hand, then forgotten
went back: kn-db d4 restarting, d3 restored
exit 0, runs d3, kept tag: 
kn-db db:1 d4 d3 back restarting
the note for kn-db is gone: the next update takes the newest image for it
(no notes)
kiwi-stack: there is no note of an update for kn-db
exit 1
kiwi-stack: no update kept kn-web on a new image (kiwi-stack status names those)
exit 1
-- a check that never says healthy in its time does not go back by itself (and kn-db, forgotten, is tried again)
(pulled)
update: new images for kn-db kn-web: waiting until they are well
update: kn-db is restarting on its new image d4; old image d3 kept for a manual go-back (kiwi-stack update --go-back kn-db)
update: kn-web is still starting after 35s on its new image w5; old image w4 kept for a manual go-back (kiwi-stack update --go-back kn-web)
exit 1, runs w5
kn-db db:1 d4 d3 kept restarting
kn-web web:1 w5 w4 kept still starting after 35s
-- a kept one without a check, up longer than the settle time since: its note goes, and the image it kept
kn-web web:1 w5 w4 kept still starting after 35s
kept tag of kn-db: 
-- unhealthy before the update already (a check that fails in every image): it takes each new image
(pulled)
update: new images for kn-web: waiting until they are well
update: kn-web was unhealthy before its update and still is: it keeps the new image
exit 0, runs w7, (no notes)
-- a new image that does not start (it never ran: back whatever the label; podman does that itself)
(pulled)
update: not every container started: each is checked
update: new images for kn-db: waiting until they are well
went back: kn-db d9 never started, d4 restored
exit 1, runs d4
kn-db db:1 d9 d4 back never started
-- the same with a note there already (podman: image by image)
update: kn-web: the registry no longer has w2, which it went back from: its note goes
went back: kn-db d10 never started, d1 restored
exit 1, runs d1
-- a registry away while a container has gone back
update: a registry did not answer; again in 0s
update: a registry did not answer; again in 0s
(tried again later)
update postponed: a registry did not answer three times; the running containers stay; tried again in 6h
not updated yet: db:1
not updated yet: web:1
exit 75, runs d1, postponed: yes, kn-web web:1 w2 w8 back unhealthy
-- two containers of one image name; one went back from the image the registry still has
(pulled)
update: kn-a stays on p1: the registry still has p2, which went back (WHEN)
kn-a runs p1, kn-b runs p1, pg:16 is p1, exit 0
-- the registry has the image it went back to again: the note goes
(pulled)
update: kn-a: the registry no longer has p2, which it went back from: its note goes
(no notes)
-- two containers of one image name, one without the label: neither goes back (going back re-tags the name)
(pulled)
update: new images for kn-a kn-b: waiting until they are well
update: kn-a is unhealthy on its new image p3; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-a)
update: kn-b is unhealthy on its new image p3; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-b)
kn-a runs p3, kn-b runs p3, exit 1
kn-a pg:16 p3 p1 kept unhealthy
kn-b pg:16 p3 p1 kept unhealthy
-- both with it, and a stopped container of that name elsewhere on the machine without it: neither
(pulled)
update: new images for kn-a kn-b: waiting until they are well
update: kn-a is unhealthy on its new image p4; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-a)
update: kn-b is unhealthy on its new image p4; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-b)
kn-a runs p4, kn-b runs p4, exit 1
kn-a pg:16 p4 p1 kept unhealthy
kn-b pg:16 p4 p1 kept unhealthy
-- every container of that name with it: both go back, each from the image it was not well on
(pulled)
update: new images for kn-a kn-b: waiting until they are well
went back: kn-a p5 unhealthy, p1 restored
went back: kn-b p5 unhealthy, p1 restored
kn-a runs p1, kn-b runs p1, pg:16 is p1, exit 0
kn-a pg:16 p5 p1 back unhealthy
kn-b pg:16 p5 p1 back unhealthy
-- one that never starts, its image name shared with one that runs on the new image and may not move
(pulled)
update: not every container started: each is checked
update: new images for kn-a kn-b: waiting until they are well
update: kn-b never started on its new image p6; not put back: kn-a uses the same image name and keeps data; old image p1 kept for a manual go-back (kiwi-stack update --go-back kn-b)
kn-a runs p6, kn-b runs p6, pg:16 is p6
kn-b pg:16 p6 p1 kept never started; kn-a uses the same image name and keeps data
(status, with a note before it in the file)
not well after its update: kn-b p6 never started; kn-a uses the same image name and keeps data (WHEN); old image p1 kept for kiwi-stack update --go-back kn-b
went back: kn-x x2 unhealthy, x1 restored (WHEN)
-- the same with a newer image, the other one with the label now: the name goes back for both
went back: kn-b p7 never started, p1 restored
kn-a runs p1, kn-b runs p1, pg:16 is p1
kn-b pg:16 p7 p1 back never started
-- one that ran a moment and stopped (podman removes it): it ran, so the label decides, not 'never'
(pulled)
update: new images for kn-db: waiting until they are well
update: kn-db is not running on its new image d11; old image d1 kept for a manual go-back (kiwi-stack update --go-back kn-db)
exit 1
kn-db db:1 d11 d1 kept not running
-- one in another's network restarts with it: that one is judged, not this restart
(pulled)
update: new images for kn-dl kn-vpn: waiting until they are well
went back: kn-vpn v2 restarting, v1 restored
kn-vpn runs v1, kn-dl runs l2, exit 0
-- a check that runs every 5 minutes (Tang): asked once at once (podman), not waited for
still starting: kn-tang (its health check has not said healthy yet)
all kn-tang running
waited 60s
-- an apply holds the lock: the update waits and is tried again later
kiwi-stack: something has applied on this machine for 15 minutes: the update is tried again later
(tried again later)
exit 75
kiwi-stack: something has applied on this machine for 15 minutes: try again when it is done
exit 75
kiwi-stack: something has applied on this machine for 15 minutes: try again when it is done
exit 75
EOF
}
# Health checks (backlog 11): verify waits for healthy, and an update checks each container that got a new image: one
# that is not well goes back to the image it had when that is its choice (kiwi.update.go-back=true), else it stays and
# the old image is kept for a go-back by hand. A stand-in for podman and docker keeps its tags, its registry and its
# containers in files (the code looks at them in subshells); nothing real is run.
cat > "$tmp/health.sh" <<'EOF'
set -euo pipefail
F=$1; rm -rf "$F"; mkdir -p "$F/tag" "$F/remote" "$F/c" "$F/health" "$F/cfg" "$F/net" "$F/label" "$F/dead" "$F/quadlets"
export KS_WENT_BACK=$F/went-back KS_POSTPONED=$F/postponed KS_NOT_UPDATED=$F/not-updated KS_APPLY_LOCK=$F/apply.lock KS_QUADLET_DIR=$F/quadlets KS_STARTS_LOCK=$F/starts.lock
. "$KS_DISKS_SH"
eval "$(sed -n "/^compose() {/p; /^in_turn() {/,/^}/p; /^up_all() {/,/^}/p; /^checked_no() {/,/^}/p; /^compose_needs() {/p; /^compose_look() {/,/^}/p; /^kept_down() {/,/^}/p; /^KS_UPDATE_WAITS=/,/^# one image at a time/p" kiwi-stack)"
eval "$(sed -n "/^[rs][ey][a-z]*_file() {/,/^}/p; /^docker_state() /p; /^# The health checks of the containers/,/^# (the end of the health part)/p; /^compose_look() {/,/^}/p; /^verify() {/,/^}/p" kiwi-stack)"
eval "$(sed -n "/^pulls_end() {/,/^}/p; /^update_plan() {/p; /^pull_new() {/,/^}/p; /^pull_tries() {/,/^}/p; /^pulled_update() {/,/^}/p; /^update_one_by_one() {/,/^}/p; /^update_podman() {/,/^}/p; /^rolled_back() {/,/^}/p; /^update_docker.*() {/,/^}/p" kiwi-stack)"
/usr/local/bin/kiwi-stack() { :; }
# (tests/pull-power.sh has the real ones; $F/refused: what came now must not be used, the name leads to the image from before)
pulls() { echo "pulls $*" >> "$F/log"; [[ $1 != ks_pulled || ! -e $F/refused ]] || { here "$3" "$(cat "$F/refused")"; echo "warning: $3: it could not be removed" >&2; return 1; }; }
pull_order() { sed -nE 's/^(pulls .*|podman pull .*)/\1/p; s/^(podman auto-update --format).*/\1/p; s/^docker compose .* (pull|up)( .*)?$/\1/p' "$F/log" | paste -sd'|'; }
leave_first() { :; }; leans() { return 1; }         # (a master's word before it stops has a test of its own)
eval "$(sed -n "/^APPLY_LOCK=/,/^}/p; /^UPDATE_USAGE=/,/^update_verb() {/p" kiwi-stack | sed '$d'; sed -n "/^update_verb() {/,/^}/p" kiwi-stack)"
STACK_RUNTIME=${2:-podman} STACK_DIR=$F STACK_SERVICES="kn-web kn-db" KS_VERIFY_TRIES=0 KS_SLEEPING=$F/none
key() { printf '%s' "$1" | tr '/:@' '___'; }
tagged() { cat "$F/tag/$(key "$1")" 2>/dev/null || true; }
# ID SAYS...: what its check says at each look (the last one stays): starting, healthy, unhealthy; - no check; again: it
# restarts (and what is in its network with it); dead: it does not start; lazy: starting until its check is asked;
# shy: until it is asked a second time;
# crash: it starts, and stops a moment later (podman removes such a container; docker keeps it, exited)
image() { local id=$1; shift; echo "$*" > "$F/health/$id"; }
registry() { echo "$2" > "$F/remote/$(key "$1")"; }              # REF ID: what the registry has now
here() { echo "$2" > "$F/tag/$(key "$1")"; }                      # REF ID: what the name points at on the machine
label() { echo true > "$F/label/$1"; }                            # NAME: it may go back by itself
unit() { printf '[Container]\nImage=%s\n' "$2" > "$F/quadlets/$1.container"; }      # NAME REF: its unit names REF from now on
starts() { sed -n 's/^Image=//p' "$F/quadlets/$1.container" 2>/dev/null || true; }      # NAME: the name its unit starts, when it has one here
unlabel() { rm -f "$F/label/$1"; }
tick() { echo $(( $(cat "$F/clock" 2>/dev/null || echo 100) + 1 )) > "$F/clock"; cat "$F/clock"; }
create() {                                                         # NAME REF: a new container of what REF points at now
    local d=$F/c/$1 c
    mkdir -p "$d"; echo $(( $(cat "$d/life" 2>/dev/null || echo 0) + 1 )) > "$d/life"
    echo "$2" > "$d/ref"; tagged "$2" > "$d/img"; echo 0 > "$d/looks"; tick > "$d/started"; rm -f "$d/asked"
    for c in "$F"/net/*; do [[ -e $c && $(cat "$c") == "$1" ]] && create "${c##*/}" "$(cat "$F/c/${c##*/}/ref")"; done
    ! dead "$1"
}
dead() { [[ $(says1 "$(runs "$1")") == dead || $(cat "$F/dead/$1" 2>/dev/null) == "$(runs "$1")" ]]; }   # NAME: it does not start
dead_for() { echo "$2" > "$F/dead/$1"; }                          # NAME ID: that container does not start on that image
says1() { read -r w _ < "$F/health/$1"; echo "$w"; }
runs() { cat "$F/c/$1/img"; }
life() { cat "$F/c/$1/life"; }
moved_ones() {    # (compose up, podman auto-update): each container whose name points elsewhere now is made anew
    local c ok=0
    for c in "$F"/c/*; do c=${c##*/}; [[ $(tagged "$(cat "$F/c/$c/ref")") == "$(runs "$c")" ]] || create "$c" "$(cat "$F/c/$c/ref")" || ok=1; done
    return $ok
}
fake() {
    local tool=$1 c d n img says=() sha='' w st net err started; shift
    [[ $tool == docker ]] && sha=sha256:
    echo "$tool $*" >> "$F/log"
    case "$1 ${2:-}" in
        "ps -a") for c in "$F"/c/*; do echo "${c##*/}"; done; cut -d' ' -f1 "$F/others" 2>/dev/null || true ;;
        "container inspect")
            if [[ $4 == "{{."*"Image"*"}}|{{index .Config.Labels"* && ! -d $F/c/$5 ]]; then     # one elsewhere on the machine
                read -r c d n < <(awk -v n="$5" '$1 == n' "$F/others" 2>/dev/null) || return 125; echo "$d|${n:-}"; return 0
            fi
            d=$F/c/$5; [[ -d $d ]] || return 125
            img=$(runs "$5")
            [[ $tool != podman || $(says1 "$img") != crash ]] || return 125      # (podman: gone once it stopped)
            case $4 in
                *Health.Log*) printf '%s\n' '"starting up"' '"curl: (7) Failed to connect to localhost port 8080\n"' ;;
                *State.Status*)
                    n=$(( $(cat "$d/looks") + 1 )); echo "$n" > "$d/looks"
                    read -ra says < "$F/health/$img"
                    (( n <= ${#says[@]} )) || n=${#says[@]}
                    w=${says[n-1]} st=running net=bridge err='' started=$(cat "$d/started")
                    [[ ! -e $F/net/$5 ]] || net="container:$(cat "$F/net/$5")-$(life "$(cat "$F/net/$5")")"
                    case $w in
                        again) echo $(( $(life "$5") + 1 )) > "$d/life"; tick > "$d/started"; w=-
                               for c in "$F"/net/*; do [[ -e $c && $(cat "$c") == "$5" ]] && create "${c##*/}" "$(cat "$F/c/${c##*/}/ref")"; done ;;
                        dead) st=exited w=- err="OCI runtime error: exec format error" started=0001-01-01T00:00:00Z ;;
                        crash) st=exited w=- ;;
                        lazy) if [[ -e $d/asked ]]; then w=healthy; else w=starting; fi ;;
                        shy) if (( $(wc -l < "$d/asked") > 1 )); then w=healthy; else w=starting; fi 2>/dev/null ;;
                    esac
                    if dead "$5"; then st=exited w='' err="OCI runtime error: exec format error" started=0001-01-01T00:00:00Z; fi
                    if [[ $w == - ]]; then w=''; fi
                    echo "$st|$w|$([[ -z $w ]] || cat "$F/cfg/$img" 2>/dev/null || echo "10000000000 5000000000 3")|$5-$(life "$5")|$started|$net|$err" ;;
                "{{.Image}}|"*) echo "$sha$img|$(cat "$d/ref")|$(cat "$F/label/$5" 2>/dev/null || true)" ;;
                "{{."*"Image"*"}}|"*) echo "$(cat "$d/ref")|$(cat "$F/label/$5" 2>/dev/null || true)" ;;
                "{{.Image}}") echo "$sha$img" ;;
            esac ;;
        "inspect -f") [[ -d $F/c/$4 && $(says1 "$(runs "$4")") != dead ]] && echo running || echo exited ;;   # (docker, verify)
        "image inspect") if [[ -f $F/health/$5 ]]; then img=$5; else img=$(tagged "$5"); fi; [[ -n $img ]] && echo "$sha$img" ;;
        "tag "*) here "$3" "${2#sha256:}" ;;
        "rmi "*) rm -f "$F/tag/$(key "$2")" ;;
        "pull -q") here "$3" "$(cat "$F/remote/$(key "$3")")" ;;
        "healthcheck run") echo >> "$F/c/$3/asked" ;;
        "auto-update --dry-run")      # (a name the registry no longer has: "failed" for that one, the others as they are, and 125)
            n=0
            for c in "$F"/c/*; do c=${c##*/}; d=$(cat "$F/c/$c/ref")
                if [[ ! -e $F/remote/$(key "$d") ]]; then echo "$c.service $d failed"; echo "Error: checking image updates for container $c: reading manifest of $d: manifest unknown" >&2; n=125
                elif [[ $(cat "$F/remote/$(key "$d")") != "$(runs "$c")" ]]; then echo "$c.service $d pending"; else echo "$c.service $d false"; fi
            done
            return "$n" ;;
        "auto-update --format")   # as podman: every new image pulled first, then the units restarted one by one; one that
            local -A had=()           # does not start gets the image it had, its name points there again: "rolled back"
            for c in "$F"/c/*; do d=$(cat "$c/ref"); [[ -n ${had[$d]:-} ]] || had[$d]=$(runs "${c##*/}"); here "$d" "$(cat "$F/remote/$(key "$d")")"; done
            for c in "$F"/c/*; do c=${c##*/}; d=$(cat "$F/c/$c/ref")
                if [[ $(tagged "$d") == "$(runs "$c")" ]]; then echo "$c.service|$d|false"; continue; fi
                if create "$c" "$d"; then echo "$c.service|$d|true"
                else here "$d" "${had[$d]}"; create "$c" "$d"; echo "$c.service|$d|rolled back"; fi
            done ;;
        "compose --file")
            case $4 in
                pull) echo "(pulled)"; for c in "$F"/c/*; do d=$(cat "$c/ref"); here "$d" "$(cat "$F/remote/$(key "$d")")"; done ;;
                up) moved_ones || return 1 ;;
            esac ;;
        *) echo "the stand-in does not know: $tool $*" >&2; return 99 ;;
    esac
    return 0
}
podman() { fake podman "$@"; }
docker() { fake docker "$@"; }
systemctl() {
    case $1 in
        restart) create "${2%.service}" "$(n=$(starts "${2%.service}"); echo "${n:-$(cat "$F/c/${2%.service}/ref")}")" ;;
        is-active) if [[ -d $F/c/${2%.service} ]] && ! dead "${2%.service}"; then echo active; else echo failed; fi ;;
        is-failed) [[ -d $F/c/${3%.service} ]] && dead "${3%.service}" ;;
    esac
}
sleep() { echo "$1" >> "$F/slept"; }
slept() { if [[ -e $F/slept ]]; then awk '{s += $1} END {print s}' "$F/slept"; rm -f "$F/slept"; else echo 0; fi; }
logger() { :; }; misrouted() { :; }; tight() { return 1; }; again_later() { echo "(tried again later)"; }
backup_first() { :; }; mesh_route() { :; }
# (the old images have a test of their own: here, that an update looks at them when it ended well, and only then)
old_images() { TIDIED=1; }
update() {
    UPDATE_RC=0 TIDIED=0 REMEMBERED=0; update_verb "$@"; exec 8>&-      # (the lock and what it remembered go with each run, as with each process)
    (( $# )) || [[ $TIDIED == $(( UPDATE_RC == 0 )) ]] || echo "the old images: looked at ($TIDIED) after an update that ended with $UPDATE_RC"
}
notes() { if [[ -s $KS_WENT_BACK ]]; then cut -d' ' -f1-4,6- "$KS_WENT_BACK"; else echo "(no notes)"; fi; }
image w1 starting starting healthy; image w2 starting unhealthy; image w3 starting; image w4 starting healthy
image d1 -; image d2 - again -; image d3 -
here web:1 w1; here db:1 d1; registry web:1 w1; registry db:1 d1
create kn-web web:1; create kn-db db:1; label kn-web; label kn-db
echo "-- verify: one starts slowly, one has no check"
verify; echo "waited $(slept)s"
echo "-- verify: one without a check only"; STACK_SERVICES=kn-db verify; echo "waited $(slept)s"; STACK_SERVICES="kn-web kn-db"
echo "-- an update to an image its container is unhealthy on (it may go back)"
registry web:1 w2
update; echo "waited $(slept)s, runs $(runs kn-web) (web:1 is $(tagged web:1)), exit $UPDATE_RC"
notes
echo "-- status"; went_back_said | sed 's/([0-9T:Z-]*)/(WHEN)/'
echo "-- the next update: the registry still has it"; was=$(life kn-web)
update; echo "restarted: $([[ $(life kn-web) != "$was" ]] && echo yes || echo no), runs $(runs kn-web), notes: $(notes | wc -l)"
echo "-- an apply that pulls it (auto_update off)"; (
    eval "$(sed -n "/^KS_WENT_BACK=/p; /^declare -gA KS_PULL_RESULT=/p; /^ks_image_id() {/,/^}/p; /^ks_went_back_stays() {/,/^}/p" lib.sh)"
    ks_say() { echo ":: $*"; }; KS_STACK_RUNTIME=$STACK_RUNTIME
    podman pull -q web:1; ks_went_back_stays web:1; echo "web:1 is $(tagged web:1)"
    ks_went_back_stays db:1 )
echo "-- a newer image comes"; slept >/dev/null
registry web:1 w4
update; echo "waited $(slept)s, runs $(runs kn-web), $(notes)"
echo "-- the stack's own units start again after an update only when a container of the stack restarted in it"
echo "after that one: $(any_restarted && echo yes || echo no)"
update >/dev/null; echo "after one that found nothing newer: $(any_restarted && echo yes || echo no)"
( REMEMBERED=0; echo "after one that did not look at the images (auto_update off): $(any_restarted && echo yes || echo no)" )
echo "-- one without a check that restarts on its new image, one that stays up"
registry db:1 d2
update; echo "waited $(slept)s, runs $(runs kn-db)"
registry db:1 d3
update; echo "waited $(slept)s, runs $(runs kn-db), $(notes)"
echo "-- verify: unhealthy"; image w4 unhealthy; echo 0 > "$F/c/kn-web/looks"
verify 2>&1 || echo "failed ($?)"
echo "-- verify: never healthy"; image w4 starting; echo 0 > "$F/c/kn-web/looks"
verify 2>&1 || echo "failed ($?), waited $(slept)s"
echo "-- status: one look"; verify now 2>&1; echo "waited $(slept)s"
echo "-- verify for an apply: what the apply did not touch, or what was not well at its start, is named and it goes on"
at_start() { { echo "kn-web $*"; echo "kn-db kn-db-$(life kn-db) running -"; } > "$F/snap"; }   # ID STATE HEALTH of kn-web
for c in "kn-web-$(life kn-web) running healthy|" "kn-web-$(life kn-web) running healthy|kn-web" "kn-web-0 running healthy|" \
         "kn-web-0 running unhealthy|kn-web" "- restarting -|" "- absent -|" "kn-web-$(life kn-web) running healthy|all"; do
    at_start "${c%|*}"; echo "at its start: ${c%|*}; it restarted: ${c#*|}"
    { KS_VERIFY_SNAPSHOT=$F/snap KS_VERIFY_RESTARTED=${c#*|} verify 2>&1 || echo "failed ($?)"; } | sed 's/after [0-9]*s/after Ns/' | grep -v '^all '
    slept >/dev/null
done
image w4 healthy
echo "-- one that may not go back by itself (data): it stays on its new image, the old one is kept"
unlabel kn-db; image d4 - again -; registry db:1 d4
update 2>&1; echo "exit $UPDATE_RC, runs $(runs kn-db), kept: $(tagged localhost/kiwi-stack-before:kn-db)"; notes; slept >/dev/null
date +%s > "$F/c/kn-db/started"     # (it restarted a moment ago: its note stays)
went_back_said | sed 's/([0-9T:Z-]*)/(WHEN)/'
echo "-- the same image the next week: nothing to do"; was=$(life kn-db)
update 2>&1; echo "restarted: $([[ $(life kn-db) != "$was" ]] && echo yes || echo no), exit $UPDATE_RC, $(notes)"
echo "-- back by hand, then forgotten"
update --go-back kn-db 2>&1; echo "exit $UPDATE_RC, runs $(runs kn-db), kept tag: $(tagged localhost/kiwi-stack-before:kn-db)"; notes
( update --forget kn-db ); notes
( update --forget kn-db ) 2>&1 || echo "exit $?"
update --go-back kn-web 2>&1; echo "exit $UPDATE_RC"
echo "-- a check that never says healthy in its time does not go back by itself (and kn-db, forgotten, is tried again)"
image w5 starting; registry web:1 w5
update 2>&1; echo "exit $UPDATE_RC, runs $(runs kn-web)"; notes; slept >/dev/null
echo "-- a kept one without a check, up longer than the settle time since: its note goes, and the image it kept"
went_back_tidy; notes; echo "kept tag of kn-db: $(tagged localhost/kiwi-stack-before:kn-db)"
echo "-- unhealthy before the update already (a check that fails in every image): it takes each new image"
image w6 unhealthy; image w7 unhealthy; here web:1 w6; create kn-web web:1; rm -f "$KS_WENT_BACK"
registry web:1 w7
update 2>&1; echo "exit $UPDATE_RC, runs $(runs kn-web), $(notes)"; slept >/dev/null
echo "-- a new image that does not start (it never ran: back whatever the label; podman does that itself)"
image w8 healthy; here web:1 w8; registry web:1 w8; create kn-web web:1; unlabel kn-db; image d9 dead; registry db:1 d9
update 2>&1; echo "exit $UPDATE_RC, runs $(runs kn-db)"; notes; slept >/dev/null
echo "-- the same with a note there already (podman: image by image)"
registry db:1 d1; update >/dev/null 2>&1; image d10 dead; registry db:1 d10
rm -f "$KS_WENT_BACK"; echo "kn-web web:1 w2 w8 2026-12-01T00:00:00Z back unhealthy" > "$KS_WENT_BACK"
update > "$F/out" 2>&1; grep -E '^(went back|update: kn-)' "$F/out"; echo "exit $UPDATE_RC, runs $(runs kn-db)"; slept >/dev/null
echo "-- a registry away while a container has gone back"
rm -f "$KS_WENT_BACK"; echo "kn-web web:1 w2 w8 2026-12-01T00:00:00Z back unhealthy" > "$KS_WENT_BACK"
registry db:1 d3; date > "$KS_POSTPONED"
( KS_UPDATE_WAITS="0 0"
  podman() { if [[ "$1 ${2:-}" == "auto-update --dry-run" ]]; then echo "Error: pinging container registry docker.io: dial tcp: i/o timeout" >&2; return 125; fi; fake podman "$@"; }
  # (one image had come before the registry went away: nothing starts it, the running containers stay)
  docker() { if [[ "$1 ${2:-} ${4:-}" == "compose --file pull" ]]; then here db:1 d3; echo "Error: dial tcp: i/o timeout" >&2; return 1; fi; fake docker "$@"; }
  update > "$F/out" 2>&1; grep -v '^Error' "$F/out"; echo "exit $UPDATE_RC, runs $(runs kn-db), postponed: $([[ -e $KS_POSTPONED ]] && echo yes || echo no), $(notes)" )
rm -f "$KS_POSTPONED"; slept >/dev/null
echo "-- two containers of one image name; one went back from the image the registry still has"
STACK_SERVICES="kn-a kn-b"; image p1 healthy; image p2 healthy; here pg:16 p1; registry pg:16 p1; rm -rf "$F/c"/*
create kn-a pg:16; create kn-b pg:16
echo "kn-a pg:16 p2 p1 2026-12-01T00:00:00Z back unhealthy" > "$KS_WENT_BACK"
registry pg:16 p2
update 2>&1; echo "kn-a runs $(runs kn-a), kn-b runs $(runs kn-b), pg:16 is $(tagged pg:16), exit $UPDATE_RC"
echo "-- the registry has the image it went back to again: the note goes"
registry pg:16 p1; update 2>&1; echo "$(notes)"
echo "-- two containers of one image name, one without the label: neither goes back (going back re-tags the name)"
image p3 starting unhealthy; image p4 starting unhealthy; image p5 starting unhealthy; label kn-a; unlabel kn-b; registry pg:16 p3
update 2>&1; echo "kn-a runs $(runs kn-a), kn-b runs $(runs kn-b), exit $UPDATE_RC"; notes; slept >/dev/null
echo "-- both with it, and a stopped container of that name elsewhere on the machine without it: neither"
here pg:16 p1; create kn-a pg:16; create kn-b pg:16; rm -f "$KS_WENT_BACK"     # (both well on p1 again)
label kn-b; echo "kn-c pg:16" > "$F/others"; registry pg:16 p4
update 2>&1; echo "kn-a runs $(runs kn-a), kn-b runs $(runs kn-b), exit $UPDATE_RC"; notes; slept >/dev/null
echo "-- every container of that name with it: both go back, each from the image it was not well on"
here pg:16 p1; create kn-a pg:16; create kn-b pg:16; rm -f "$KS_WENT_BACK" "$F/others"; registry pg:16 p5
update 2>&1; echo "kn-a runs $(runs kn-a), kn-b runs $(runs kn-b), pg:16 is $(tagged pg:16), exit $UPDATE_RC"; notes; slept >/dev/null
echo "-- one that never starts, its image name shared with one that runs on the new image and may not move"
rm -f "$KS_WENT_BACK"; here pg:16 p1; registry pg:16 p1; create kn-a pg:16; create kn-b pg:16; unlabel kn-a; unlabel kn-b
image p6 healthy; image p7 healthy; dead_for kn-b p6; registry pg:16 p6
update 2>&1 | sed 's/([0-9T:Z-]*)/(WHEN)/'; echo "kn-a runs $(runs kn-a), kn-b runs $(runs kn-b), pg:16 is $(tagged pg:16)"; notes; slept >/dev/null
echo "(status, with a note before it in the file)"; { echo "kn-x x:1 x2 x1 2026-12-01T00:00:00Z back unhealthy"; cat "$KS_WENT_BACK"; } > "$F/notes2"
WENT_BACK=$F/notes2 went_back_said | sed 's/([0-9T:Z-]*)/(WHEN)/; s/, 20[0-9T:Z-]*)/, WHEN)/'
echo "-- the same with a newer image, the other one with the label now: the name goes back for both"
label kn-a; dead_for kn-b p7; registry pg:16 p7
update > "$F/out" 2>&1; grep -E '^(went back|update: kn-)' "$F/out" | sed 's/([0-9T:Z-]*)/(WHEN)/'
echo "kn-a runs $(runs kn-a), kn-b runs $(runs kn-b), pg:16 is $(tagged pg:16)"; went_back_tidy; notes; slept >/dev/null
echo "-- one that ran a moment and stopped (podman removes it): it ran, so the label decides, not 'never'"
STACK_SERVICES="kn-web kn-db"; rm -rf "$F/c"/*; rm -f "$KS_WENT_BACK"; image d11 crash; image d1 -
here web:1 w8; registry web:1 w8; here db:1 d1; registry db:1 d1; create kn-web web:1; create kn-db db:1; unlabel kn-db
registry db:1 d11
update 2>&1; echo "exit $UPDATE_RC"; notes; slept >/dev/null
echo "-- one in another's network restarts with it: that one is judged, not this restart"
STACK_SERVICES="kn-vpn kn-dl"; rm -rf "$F/c"/*; rm -f "$KS_WENT_BACK"
image v1 healthy; image v2 starting again healthy; image l1 -; image l2 -
here vpn:1 v1; here dl:1 l1; registry vpn:1 v1; registry dl:1 l1; create kn-vpn vpn:1; create kn-dl dl:1; echo kn-vpn > "$F/net/kn-dl"
label kn-vpn; label kn-dl; registry vpn:1 v2; registry dl:1 l2
update 2>&1; echo "kn-vpn runs $(runs kn-vpn), kn-dl runs $(runs kn-dl), exit $UPDATE_RC"; slept >/dev/null; rm -f "$F/net/kn-dl"
echo "-- a check that runs every 5 minutes (Tang): asked once at once (podman), not waited for"
STACK_SERVICES=kn-tang; rm -rf "$F/c"/*; image t1 lazy; echo "0 300000000000 3" > "$F/cfg/t1"; here tang:1 t1; create kn-tang tang:1
KS_HEALTH_WAIT=60 verify 2>&1; echo "waited $(slept)s"
if [[ $STACK_RUNTIME == docker ]]; then
    # Docker's own state still says starting after a successful check.
    (
        docker() {
            if [[ $1 == container && $4 == *Healthcheck.Test* ]]; then
                printf '%s\0' 0 CMD-SHELL /bin/sh -c 'check || exit 1'; echo
            else fake docker "$@"; fi
        }
        timeout() {
            [[ $* == "-k 1 30 docker exec kn-tang-1 /bin/sh -c check || exit 1" && $# == 9 ]] || return 1
            echo checked >> "$F/probes"
        }
        KS_HEALTH_WAIT=60 verify >/dev/null
        [[ $(cat "$F/probes") == checked && $(slept) == 0 ]]
    )
fi
if [[ $STACK_RUNTIME == podman ]]; then     # the first ask came before the program listened: asked again in its start period
    image t2 shy; echo "60000000000 300000000000 3" > "$F/cfg/t2"; here tang:1 t2
    for since in 0 3600; do
        create kn-tang tang:1; echo $(( $(date +%s) - since )) > "$F/c/kn-tang/started"; slept >/dev/null
        KS_HEALTH_WAIT=60 verify >/dev/null 2>&1; w=$(slept)
        [[ $since:$w == 0:5 || ( $since == 3600 && $w -ge 55 ) ]] || { echo "asked again: started $since s ago, waited $w s"; exit 1; }
    done
fi
echo "-- an apply holds the lock: the update waits and is tried again later"
exec 9>"$KS_APPLY_LOCK"; flock 9; backup_first() { echo "(a backup)"; }
( KS_APPLY_LOCK_WAIT=0; update ) 2>&1 || echo "exit $?"
( KS_APPLY_LOCK_WAIT=0; update --go-back kn-tang ) 2>&1 || echo "exit $?"
( KS_APPLY_LOCK_WAIT=0; update --forget kn-tang ) 2>&1 || echo "exit $?"
exec 9>&-; backup_first() { :; }
if [[ $STACK_RUNTIME == docker ]]; then
    # A tag can move before the pull (an interrupted update), or move back to the image that runs.
    STACK_SERVICES=kn-db; rm -rf "$F/c/kn-tang"; here db:1 d1; registry db:1 d3; create kn-db db:1
    backup_first() { echo backup >> "$F/log"; [[ ! -e $F/refuse ]]; }
    actions() { sed -n -e '/^backup$/p' -e 's/^docker compose --file [^ ]* \(pull\|up\).*/\1/p' "$F/log" | paste -sd' '; }
    expect() { [[ $(actions) == "$1" ]] || { echo "$2: expected [$1], got [$(actions)]"; exit 1; }; : > "$F/log"; }
    : > "$F/log"; STACK_AUTO_UPDATE=off update >/dev/null; expect "" "updates off"
    here db:1 d3; registry db:1 d1; update >/dev/null; expect pull "the image it runs"
    registry db:1 d3; touch "$F/refuse"
    if (update >/dev/null); then echo "a failed backup must stop the update"; exit 1; fi
    expect "pull backup" "backup failed"; rm "$F/refuse"
    [[ $(tagged db:1) == d1 ]] || { echo "a later start would take the new image without a backup"; exit 1; }
    here db:1 d3; update >/dev/null
    [[ $(pull_order) == "pulls ks_pull_mark db:1|pull|pulls ks_pulled 0 db:1|up" ]] || { echo "written down before the pull, on the disk before the start: $(pull_order)"; exit 1; }
    expect "pull backup up" "already fetched, not running"
    [[ $(runs kn-db) == d3 && ${PULL_RESULT[db:1]} == new ]]
    # what came must not be used (pulled twice after a power cut, and refused): the container stays, and it is tried again
    registry db:1 d1; echo d3 > "$F/refused"; was=$(life kn-db); : > "$F/log"; update > "$F/out" 2>&1; rm "$F/refused"
    [[ $(runs kn-db) == d3 && $(life kn-db) == "$was" && $(tagged db:1) == d3 && ${PULL_RESULT[db:1]} == failed ]] && grep -q "could not be removed" "$F/out" && grep -qx "not updated yet: db:1" "$F/out" ||
        { echo "docker: what came must not be used: $(cat "$F/out")"; exit 1; }
    expect pull "nothing restarts"
    # it came, and the registry of another image has an error: what came is settled all the same, and nothing is started
    docker() { fake docker "$@"; [[ "$1 ${4:-}" != "compose pull" ]] || { echo "manifest unknown" >&2; return 1; }; }
    was=$(life kn-db); update > "$F/out" 2>&1; docker() { fake docker "$@"; }
    [[ $(pull_order) == "pulls ks_pull_mark db:1|pull|pulls ks_pulled 1 db:1" && $(life kn-db) == "$was" ]] || { echo "docker: another image failed: $(pull_order), $(cat "$F/out")"; exit 1; }
    UPDATE_RC=0; registry db:1 d3; here db:1 d3; : > "$F/log"
    update >/dev/null; expect pull "nothing changed"
    image d3 dead; registry db:1 d1; update >/dev/null; expect pull "a stopped container"
    # On a tight disk, judge the image before cleanup. A bad image stays held next time.
    tight() { :; }; leans() { return 1; }
    image d3 healthy; image d4 unhealthy; registry db:1 d4; label kn-db
    old_images() { TIDIED=1; echo "clean ${JUDGED[kn-db]:-0}" >> "$F/log"; }
    compose() {
        if [[ $1 == config ]]; then echo db:1; return 0; fi
        docker compose --file "$STACK_DIR/docker-compose.yml" "$@"
    }
    update > "$F/out"
    grep -q ' pull kn-db$' "$F/log"
    [[ $(runs kn-db) == d3 && ${PULL_RESULT[db:1]} == back ]]
    [[ $(grep "^clean " "$F/log" | paste -sd, ) == "clean 0,clean 1,clean 1" ]]
    expect "pull backup up up" "reverted on a tight disk"
    update >/dev/null; expect pull "held on a tight disk"
    [[ $(runs kn-db) == d3 && ${PULL_RESULT[db:1]} == held ]]
    exit 0
fi
echo "-- an apply gave a unit another name of the image its container runs, and restarted nothing: the update asks by the unit's name"
STACK_SERVICES="kn-web kn-db"; rm -rf "$F/c"/*; rm -f "$KS_WENT_BACK"; image w11 healthy; image w12 healthy; image w13 starting unhealthy; image d1 -
here web:1 w11; here web:1.2 w11; registry web:1.2 w11; here db:1 d1; registry db:1 d1; create kn-web web:1; create kn-db db:1; label kn-web
unit kn-web web:1.2; registry web:1 w12; : > "$F/log"        # (the name it was made with has a newer image: not its unit's)
was=$(life kn-web); update; echo "restarted: $([[ $(life kn-web) != "$was" ]] && echo yes || echo no), runs $(runs kn-web), web:1 is $(tagged web:1), exit $UPDATE_RC"
grep -E "^podman (pull|auto-update --format)" "$F/log"
echo "-- a newer image by the unit's name: taken, and the container is made with that name"
registry web:1.2 w12; update; echo "runs $(runs kn-web), made as $(cat "$F/c/kn-web/ref")"
echo "-- one it is not well on, after another such apply: the unit's name goes back"
unit kn-web web:1.3; here web:1.3 w12; registry web:1.3 w13
update; echo "runs $(runs kn-web) (web:1.3 is $(tagged web:1.3)), exit $UPDATE_RC"; notes; slept >/dev/null
echo "-- the registry no longer has the name a container was made with: that one is asked for by its unit's name, and the update goes on"
rm -f "$KS_WENT_BACK"; here web:1 w12; create kn-web web:1; unit kn-web web:1.4; here web:1.4 w12; image w14 healthy; registry web:1.4 w14
rm -f "$F/remote/$(key web:1)"
update > "$F/out" 2>&1; grep -v '^Error' "$F/out" || true; echo "runs $(runs kn-web), exit $UPDATE_RC"
echo "-- one whose container has the name its unit names, and the registry does not have it: the update ends there, as before"
unit kn-web web:1.5; here web:1.5 w14; registry web:1.5 w14; rm -f "$F/remote/$(key db:1)"
update > "$F/out" 2>&1; grep -v '^Error' "$F/out" || true; echo "exit $UPDATE_RC"; registry db:1 d1
rm -f "$F/quadlets"/*
here web:1 w11; registry web:1 w12; create kn-web web:1; : > "$F/log"; update >/dev/null; slept >/dev/null
[[ $(runs kn-web) == w12 && $(pull_order) == "pulls ks_pull_mark web:1|podman pull -q web:1|pulls ks_pulled 0 web:1|podman auto-update --format" ]] ||
    { echo "pulled and on the disk before auto-update restarts it: $(pull_order)"; exit 1; }
# one that is pulled twice after a power cut: never by auto-update, and it stays on its image when what came must not be used
here web:1 w11; create kn-web web:1; echo "web:1 w11 - - again" > "$KS_PULLS"; echo w11 > "$F/refused"; was=$(life kn-web); : > "$F/log"; update > "$F/out" 2>&1
[[ $(runs kn-web) == w11 && $(life kn-web) == "$was" && $(pull_order) == "pulls ks_pull_mark web:1|podman pull -q web:1|pulls ks_pulled 0 web:1" ]] &&
    grep -q "could not be removed" "$F/out" && grep -q "web:1 not updated: its pull failed" "$F/out" || { echo "what came must not be used: $(pull_order)"; cat "$F/out"; exit 1; }
rm "$F/refused"; : > "$F/log"; update >/dev/null; [[ $(runs kn-web) == w12 && $(pull_order) != *auto-update* ]] || { echo "pulled twice, and used: $(pull_order)"; exit 1; }
rm "$KS_PULLS"; slept >/dev/null
echo "-- a full disk, one image at a time: each is checked before its old copy goes"
STACK_SERVICES="kn-web"; rm -rf "$F/c"/*; rm -f "$KS_WENT_BACK"; image w9 healthy; image w10 starting unhealthy
here web:1 w9; registry web:1 w10; create kn-web web:1; label kn-web; tight() { return 0; }; : > "$F/log"
old_images() { TIDIED=1; echo "(the old images are looked at)" >> "$F/log"; }
update; echo "waited $(slept)s, runs $(runs kn-web)"
grep -E "^(podman (tag|image prune)|\(the old images)" "$F/log"
# Two databases share a tag. The second still runs the good image and must never try the broken one.
STACK_SERVICES="kn-a kn-b"; rm -rf "$F/c"/*; rm -f "$KS_WENT_BACK"
image good healthy; image bad dead; here shared:1 good; registry shared:1 bad
create kn-a shared:1; create kn-b shared:1; KS_HEALTH_WAIT=0
update > "$F/tight" 2>&1
[[ $(runs kn-a) == good && $(life kn-b) == 1 && $(tagged shared:1) == good ]]
# The next run leaves a master alone when its image is still held back.
leave_first() { touch "$F/left"; }; leans() { touch "$F/considered"; return 1; }
update > "$F/held" 2>&1
[[ ! -e $F/left && ! -e $F/considered ]]
podman() { [[ $1 != tag ]] && fake podman "$@"; }
rm -f "$KS_WENT_BACK"
PULL_RESULT[shared:1]=back
rolled_back kn-a 2>"$F/warn"
[[ ${PULL_RESULT[shared:1]} == unavailable && -s $F/warn && -s $KS_WENT_BACK ]]
podman() { fake podman "$@"; }
keep_back > "$F/retry"
[[ $(tagged shared:1) == good ]]
EOF
for rt in podman docker; do
    out=$(bash "$tmp/health.sh" "$tmp/fake-$rt" "$rt" 2>&1) || { echo "health ($rt) ended early:"; echo "$out"; exit 1; }
    out=$(sed 's/went back ([0-9T:Z-]*)/went back (WHEN)/' <<<"$out")
    want=$("expect_$rt")
    [[ $out == "$want" ]] || { echo "health ($rt):"; diff <(echo "$want") <(echo "$out") || true; exit 1; }
done
# Old images (kiwi-server's backlog 270: a control node held 80 images of its control service, 6.5 of 7.0 GB unused). After an
# update or an apply that ended well, the images of the stack's own repositories go, unless a container uses one, an image
# name of the stack points at it, a container of the stack ran it before the image it runs now, or a note of an update
# names it. Never one with a name of another repository, never one without a name, never by force. A stand-in for podman
# and docker keeps the images ("ID SIZE NAME...") and the containers ("NAME IMAGE") in files.
cat > "$tmp/old.sh" <<'EOF'
set -euo pipefail
F=$1; rm -rf "$F"; mkdir -p "$F"
export KS_WENT_BACK=$F/went-back KS_IMAGES_STATE=$F/stack-images
eval "$(sed -n "/^ctr() {/p; /^image_id() {/p; /^WENT_BACK=/p; /^KEEP_TAG=/p; /^# Old images\./,/^# (the end of the old images)/p" kiwi-stack)"
STACK_RUNTIME=${2:-podman} STACK_SERVICES="kn-control kn-web kn-db" STACK_READY="kn-spare"; declare -A WAS_IMAGE=() JUDGED=()
STACK_IMAGES="registry.example/app/control:2.4.0 docker.io/library/nginx:1-alpine registry.example/db:16 registry.example/spare:1 docker.io/restic/restic:0.17"
# (docker lists an image of docker.io without that, and without library/)
as_listed() { if [[ $STACK_RUNTIME == docker ]]; then local n=${1#docker.io/}; echo "${n#library/}"; else echo "$1"; fi; }
image() { local id=$1 size=$2 n names=(); shift 2; for n in "$@"; do names+=("$(as_listed "$n")"); done; echo "$id $size ${names[*]}" >> "$F/images"; }
# ID NAME...: what the runtime knows an image without a name by. podman keeps the names it had; docker only the digests it
# was pulled by, so a name given on the machine leaves no trace there
known() {
    local id=$1 n k=(); shift
    for n in "$@"; do
        if [[ $STACK_RUNTIME == podman ]]; then k+=("$n"); elif [[ $n != localhost/* ]]; then k+=("$(as_listed "${n%:*}")@sha256:${n##*:}"); fi
    done
    echo "$id ${k[*]}" >> "$F/known"
}
freed() { echo $(( $(cat "$F/free") + $1 )) > "$F/free"; [[ ! -e $F/use ]] || echo $(( $(cat "$F/use") - $1 / 100000000 )) > "$F/use"; }   # (1 % for each 100 MB)
id_of() { awk -v n="$(as_listed "$1")" '{for (i = 3; i <= NF; i++) if ($i == n) {print $1; exit}}' "$F/images"; }
fake() {
    local tool=$1 sha='' slash='' id size names n c img left; shift
    if [[ $tool == docker ]]; then sha=sha256: slash=/; fi
    [[ ! -e $F/away ]] || return 125
    case "$1 ${2:-}" in
        "ps -aq") awk '{print "c-" $1}' "$F/containers" ;;
        "container inspect") for c in "${@:5}"; do awk -v c="${c#c-}" -v p="$slash" -v s="$sha" '$1 == c {print p $1 " " s $2}' "$F/containers"; done ;;
        "images --no-trunc")
            while read -r id size names; do
                [[ -n $names ]] || { echo "sha256:$id <none> <none>"; continue; }
                for n in $names; do if [[ $n == *@* ]]; then echo "sha256:$id ${n%%@*} <none>"; else echo "sha256:$id ${n%:*} ${n##*:}"; fi; done
            done < "$F/images" ;;
        "image inspect")
            case $4 in
                *NamesHistory*|*RepoDigests*)      # what each ID is known by (podman knows no RepoDigests of one without a name, docker no NamesHistory)
                    [[ $tool == podman && $4 == *NamesHistory* || $tool == docker && $4 == *RepoDigests* ]] || return 99
                    for id in "${@:5}"; do
                        read -r _ _ names < <(awk -v i="$id" '$1 == i' "$F/images") || { c=125; continue; }
                        left=$(awk -v i="$id" '$1 == i {$1 = ""; print}' "$F/known" 2>/dev/null || true)
                        if [[ $tool == docker ]]; then for n in $names; do [[ $n != *@* ]] || left+=" $n"; done; fi
                        echo "$sha$id $left" | tr -s ' ' | sed 's/ $//'
                    done
                    return "${c:-0}" ;;
                *RepoTags*)                       # how many names with a tag the image of that ID has
                    read -r _ _ names < <(awk -v i="$5" '$1 == i' "$F/images") || return 125
                    ! grep -qx "$5" "$F/named-since" 2>/dev/null || names+=" somebody/else:1"
                    left=0; for n in $names; do [[ $n == *@* ]] || left=$(( left + 1 )); done; echo "$left" ;;
                *) id=$(id_of "$5"); [[ -n $id ]] && echo "$sha$id" ;;
            esac ;;
        "rmi "*)
            echo "rmi $2" >> "$F/log"
            if read -r id size names < <(awk -v i="$2" '$1 == i' "$F/images"); then      # by its ID: not one with several names, not by force
                [[ $names != *" "* ]] && ! grep -qx "$id" "$F/refuse" 2>/dev/null || return 1
                ! awk -v i="$id" '$2 == i {f = 1} END {exit !f}' "$F/containers" || return 2
                sed -i "/^$id /d" "$F/images"; freed "$size"; return 0
            fi
            id=$(id_of "$2"); [[ -n $id && $2 != *:refused ]] || return 1
            read -r _ size names < <(awk -v i="$id" '$1 == i' "$F/images")
            left=$(tr ' ' '\n' <<<"$names" | grep -vxF -- "$(as_listed "$2")" | tr '\n' ' ' || true); left=${left% }
            if [[ -z $left ]]; then      # its last name: the image goes, unless a container uses it
                ! awk -v i="$id" '$2 == i {f = 1} END {exit !f}' "$F/containers" || return 2
                sed -i "/^$id /d" "$F/images"; freed "$size"
            else sed -i "s|^$id .*|$id $size $left|" "$F/images"; fi ;;
        "info --format") echo /var/lib/images ;;
        *) echo "the stand-in does not know: $tool $*" >&2; return 99 ;;
    esac
}
podman() { fake podman "$@"; }; docker() { fake docker "$@"; }
df() { case "$*" in *pcent*) printf 'Use%%\n %s%%\n' "$(cat "$F/use" 2>/dev/null || echo 40)" ;; *) printf 'Avail\n%s\n' "$(cat "$F/free")" ;; esac; }
logger() { echo "(journal) ${*:3}"; }
WELL=0 STARTING=0; verify() { STILL_STARTING=$STARTING; return "$WELL"; }
look() { if grep -qx "$1" "$F/sick" 2>/dev/null; then echo "running|unhealthy"; else echo "running|"; fi; }
here() { awk '{$2 = ""; print}' "$F/images" | tr -s ' ' | sed 's/ $//' | LC_ALL=C sort | tr '\n' ';'; }
tidy() { : > "$F/log"; old_images "$@" 2>&1 | sed 's|docker.io/library/||; s|docker.io/||'; }
echo 5000000000 > "$F/free"
image c1 1200000000 registry.example/app/control:2.1.0;  image c2 100000000 registry.example/app/control:2.2.0
image c3 100000000 registry.example/app/control:2.3.0;   image c4 100000000 registry.example/app/control:2.4.0 registry.example/app/control:2
image n0 50000000 docker.io/library/nginx:1.26;          image n1 50000000 docker.io/library/nginx:1-alpine
image d0 80000000 registry.example/db:15 localhost/mine:keep;   image d1 80000000 registry.example/db:16;   image k1 80000000 registry.example/db:14
image s1 10000000 registry.example/spare:1;              image r0 30000000 docker.io/restic/restic:0.16;   image r1 30000000 docker.io/restic/restic:0.17
image x1 10000000 quay.io/other/tool:1;                  image u1 10000000 registry.example/app/control:1.9
image g1 20000000 registry.example/gone:3;               image z1 10000000
printf '%s\n' "kn-control c4" "kn-web n1" "kn-db d1" "theirs u1" > "$F/containers"
printf '%s\n' "repository registry.example/gone" "ran kn-control c3 c2" "ran kn-web n1" > "$KS_IMAGES_STATE"
echo "kn-db registry.example/db:16 d1 k1 2026-12-01T00:00:00Z kept unhealthy" > "$KS_WENT_BACK"
before=$(here)
echo "-- not every container is running and healthy: nothing goes"
WELL=1; tidy; WELL=0 STARTING=1; tidy; STARTING=0; [[ $(here) == "$before" && ! -s $F/log ]] && echo "all still here"
echo "-- the runtime does not answer, or the stack's image names are not known: nothing is judged"
touch "$F/away"; tidy || echo "exit $?"; rm "$F/away"; ( STACK_IMAGES=''; tidy ); [[ $(here) == "$before" ]] && echo "all still here"
echo "-- all well: the old images of the stack's own repositories go"
tidy quiet; here | tr ';' '\n'; cat "$KS_IMAGES_STATE"
echo "-- again: nothing to do, nothing asked of the containers, the state file as it was"
verify() { touch "$F/asked"; }; was=$(stat -c %i "$KS_IMAGES_STATE"); tidy quiet; tidy
[[ $(stat -c %i "$KS_IMAGES_STATE") == "$was" && ! -s $F/log && ! -e $F/asked ]] && echo "untouched"
verify() { STILL_STARTING=$STARTING; return "$WELL"; }
echo "-- a newer image for the control service: the one it ran until now stays, the one before that goes"
image c5 100000000 registry.example/app/control:2.5.0; sed -i 's/^kn-control c4/kn-control c5/' "$F/containers"; STACK_IMAGES=${STACK_IMAGES/2.4.0/2.5.0}
tidy quiet; grep '^ran kn-control' "$KS_IMAGES_STATE"
echo "-- one the runtime refuses after all (something uses it since): it stays, the others go"
image c6 100000000 registry.example/app/control:refused; image c7 100000000 registry.example/app/control:2.0.9
tidy quiet; here | tr ';' '\n' | grep -c 'app/control'
echo "-- its note gone: the image it kept goes too; a container without one now keeps its line"
rm -f "$KS_WENT_BACK"; sed -i '/^kn-web /d' "$F/containers"; tidy quiet; grep -c '^ran kn-web n1$' "$KS_IMAGES_STATE"
echo "-- an update gave one a newer image, and nothing is noted of it yet: the image it ran when the update began stays"
sed -i '/^ran kn-db /d' "$KS_IMAGES_STATE"; image d2 80000000 registry.example/db:17; sed -i 's/^kn-db d1/kn-db d2/' "$F/containers"
STACK_IMAGES=${STACK_IMAGES/db:16/db:17}; WAS_IMAGE[kn-db]=d1; tidy quiet; grep '^ran kn-db' "$KS_IMAGES_STATE"; here | tr ';' '\n' | grep -c 'db:16'
EOF
expect_old() { cat <<'EOF'
-- not every container is running and healthy: nothing goes
old images stay for now: not every container is running and healthy
old images stay for now: not every container is running and healthy
all still here
-- the runtime does not answer, or the stack's image names are not known: nothing is judged
kiwi-stack: RUNTIME does not answer: no image was looked at
exit 1
kiwi-stack: the image names of this stack are not known here: an apply of this machine writes them
all still here
-- all well: the old images of the stack's own repositories go
old images removed: nginx 1.26
old images removed: registry.example/app/control 2.1.0 2.2.0
old images removed: registry.example/gone 3
old images removed: restic/restic 0.16
5 old image(s) removed: 1.4 GB more room for images
(journal) 5 old image(s) removed: 1.4 GB more room for images
c3 registry.example/app/control:2.3.0
c4 registry.example/app/control:2.4.0 registry.example/app/control:2
d0 registry.example/db:15 localhost/mine:keep
d1 registry.example/db:16
k1 registry.example/db:14
n1 nginx:1-alpine
r1 restic/restic:0.17
s1 registry.example/spare:1
u1 registry.example/app/control:1.9
x1 quay.io/other/tool:1
z1
repository nginx
repository registry.example/app/control
repository registry.example/db
repository registry.example/spare
repository restic/restic
ran kn-control c4 c3
ran kn-web n1
ran kn-db d1
-- again: nothing to do, nothing asked of the containers, the state file as it was
no old images of the stack here
untouched
-- a newer image for the control service: the one it ran until now stays, the one before that goes
old images removed: registry.example/app/control 2.3.0
1 old image(s) removed: 100 MB more room for images
(journal) 1 old image(s) removed: 100 MB more room for images
ran kn-control c5 c4
-- one the runtime refuses after all (something uses it since): it stays, the others go
old images removed: registry.example/app/control 2.0.9
1 old image(s) removed: 100 MB more room for images
(journal) 1 old image(s) removed: 100 MB more room for images
4
-- its note gone: the image it kept goes too; a container without one now keeps its line
old images removed: registry.example/db 14
1 old image(s) removed: 80 MB more room for images
(journal) 1 old image(s) removed: 80 MB more room for images
1
-- an update gave one a newer image, and nothing is noted of it yet: the image it ran when the update began stays
ran kn-db d2 d1
1
EOF
}
for rt in podman docker; do
    out=$(bash "$tmp/old.sh" "$tmp/old-$rt" "$rt" 2>&1) || { echo "old images ($rt) ended early:"; echo "$out"; exit 1; }
    out=$(sed "s|docker.io/library/||; s|docker.io/||; s|^kiwi-stack: $rt does|kiwi-stack: RUNTIME does|" <<<"$out")
    [[ $out == "$(expect_old)" ]] || { echo "old images ($rt):"; diff <(expect_old) <(echo "$out") || true; exit 1; }
done
# Images without a name. This is all that removes images: the runtime's own prune after an update, and an apply that
# removed every image nothing used once the disk was 75 % full, took images of any repository on the machine (the owner's
# rule: never other people's images). An old copy whose name points at a newer image now goes when everything the runtime
# knows it by is of the stack's own repositories: the names it had (podman), the digests it was pulled by (docker). By its
# ID, never by force. What a container uses, what a container of the stack ran before and what a note names stays: a
# release built anew under the same name leaves the image before without a name, and that one is still there to go back
# to. On a nearly full disk more goes, and it says so. The stand-in is the one of the old images above.
shellcheck -S warning tests/old-images-podman.sh
sed -n '1,/^tidy() {/p' "$tmp/old.sh" > "$tmp/nameless.sh"
cat >> "$tmp/nameless.sh" <<'EOF'
left() { awk '{print $1}' "$F/images" | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
echo 5000000000 > "$F/free"
STACK_SERVICES="kn-control kn-web kn-db" STACK_READY=''
STACK_IMAGES="registry.example/app/control:2 docker.io/library/nginx:1-alpine registry.example/db:16"
image c4 100000000 registry.example/app/control:2                      # built anew under the same name, three times:
image c3 100000000; known c3 registry.example/app/control:2            # the one its container ran before,
image c2 100000000; known c2 registry.example/app/control:2            # and the two before that one
image c1 100000000; known c1 registry.example/app/control:2 registry.example/app/control:2.1.0
image n1 50000000 docker.io/library/nginx:1-alpine;  image n0 50000000; known n0 docker.io/library/nginx:1-alpine
image d1 80000000 registry.example/db:16
image k1 80000000; known k1 localhost/kiwi-stack-before:kn-db registry.example/db:16   # an update kept it for a go-back; its note is gone
image b1 80000000; known b1 registry.example/db:16      # the image kn-db went back from: its note names it
image o1 10000000; known o1 quay.io/other/tool:1        # another repository's old copy
image z1 10000000                                       # made on the machine, never named: nothing says whose it is
image u1 10000000; known u1 registry.example/app/control:2     # a container of somebody else was made from it
printf '%s\n' "kn-control c4" "kn-web n1" "kn-db d1" "theirs u1" > "$F/containers"
printf '%s\n' "ran kn-control c4 c3" > "$KS_IMAGES_STATE"
echo "kn-db registry.example/db:16 b1 d1 2026-12-01T00:00:00Z back unhealthy" > "$KS_WENT_BACK"
echo "-- not every container is running and healthy: nothing goes"
WELL=1; tidy quiet; WELL=0; echo "left: $(left)"
echo "-- all well: the old copies go, by their IDs"
tidy quiet; echo "left: $(left)"; grep '^rmi' "$F/log" | tr '\n' ';'; echo; grep '^ran' "$KS_IMAGES_STATE"
echo "-- one that got a name since the look, one the runtime refuses: they stay"
image c5 100000000; known c5 registry.example/app/control:2; image c6 100000000; known c6 registry.example/app/control:2
image c7 100000000; known c7 registry.example/app/control:2
echo c5 > "$F/named-since"; echo c6 > "$F/refuse"; tidy quiet; echo "left: $(left)"; rm "$F/named-since" "$F/refuse"; tidy quiet >/dev/null
echo "-- the disk is nearly full, and it is not once the old images are gone: the one a container ran before stays"
image c8 500000000 registry.example/app/control:2.0.0; echo 78 > "$F/use"; tidy quiet; echo "left: $(left)"
echo "-- from 90 % full on the image each container ran before goes too, with a name or without; what a note names stays"
image n2 50000000 docker.io/library/nginx:1.27; sed -i 's/^kn-web n1/kn-web n2/' "$F/containers"; STACK_IMAGES=${STACK_IMAGES/nginx:1-alpine/nginx:1.27}
printf '%s\n' "ran kn-control c4 c3" "ran kn-web n2 n1" > "$KS_IMAGES_STATE"
cp -r "$F" "$F.was"; cp "$KS_IMAGES_STATE" "$F.state"; echo 76 > "$F/use"; cp -r "$F" "$F.one"
again() { rm -rf "$F"; cp -r "$F.one" "$F"; cp "$F.state" "$KS_IMAGES_STATE"; WAS_IMAGE=() JUDGED=() WELL=0; }
echo "76 %, and a pull found no room; kn-control is not well, only its earlier image stays:"
echo kn-control > "$F/sick"; WELL=1; tidy room; echo "left: $(left)"; again
echo "kn-web has no container on its new image, and what is noted is older than this update:"
sed -i '/^kn-web /d' "$F/containers"; printf '%s\n' "ran kn-control c4 c3" "ran kn-web y1 y0" > "$KS_IMAGES_STATE"
WAS_IMAGE[kn-web]=n1 WELL=1; tidy room; echo "left: $(left)"; again
WAS_IMAGE[kn-web]=n1 WAS_IMAGE[kn-control]=c3 JUDGED[kn-control]=1; echo "this update has not looked at kn-web yet:"; tidy room; echo "left: $(left)"
again; echo "all well:"; tidy room; echo "left: $(left)"; rm -rf "$F" "$F.one"; mv "$F.was" "$F"; cp "$F.state" "$KS_IMAGES_STATE"
for u in 74 75 89 90; do echo "$u" > "$F/use"; echo "$u %:"; tidy quiet; echo "left: $(left)"; done; grep '^ran' "$KS_IMAGES_STATE"
echo "-- nearly full, and a container is not well: the old images go all the same, the ones they ran before stay"
image c9 100000000 registry.example/app/control:2; sed -i 's/^kn-control c4/kn-control c9/; s/^c4 \([0-9]*\) .*/c4 \1 /' "$F/containers" "$F/images"
known c4 registry.example/app/control:2; image c0 100000000; known c0 registry.example/app/control:2
WELL=1; for u in 74 75; do echo "$u" > "$F/use"; echo "$u %:"; tidy quiet; echo "left: $(left)"; done
echo 95 > "$F/use"; echo "95 %:"; tidy quiet; WELL=0; echo "left: $(left)"; echo 40 > "$F/use"
echo "-- a name of their own that somebody gave it once, and a name by its digest only"
image m1 10000000; known m1 registry.example/app/control:2 localhost/mine:1; image p1 10000000 registry.example/app/control@sha256:abc
[[ $STACK_RUNTIME != podman ]] || known p1 registry.example/app/control:3@sha256:abc
tidy quiet; echo "left: $(left)"
EOF
expect_nameless() { cat <<'EOF'
-- not every container is running and healthy: nothing goes
old images stay for now: not every container is running and healthy
left: b1 c1 c2 c3 c4 d1 k1 n0 n1 o1 u1 z1
-- all well: the old copies go, by their IDs
old images without a name removed: nginx n0
old images without a name removed: registry.example/app/control c1 c2
old images without a name removed: registry.example/db k1
4 old image(s) removed: 330 MB more room for images
(journal) 4 old image(s) removed: 330 MB more room for images
left: b1 c3 c4 d1 n1 o1 u1 z1
rmi n0;rmi c1;rmi c2;rmi k1;
ran kn-control c4 c3
ran kn-web n1
ran kn-db d1
-- one that got a name since the look, one the runtime refuses: they stay
old images without a name removed: registry.example/app/control c7
1 old image(s) removed: 100 MB more room for images
(journal) 1 old image(s) removed: 100 MB more room for images
left: b1 c3 c4 c5 c6 d1 n1 o1 u1 z1
-- the disk is nearly full, and it is not once the old images are gone: the one a container ran before stays
old images removed: registry.example/app/control 2.0.0
1 old image(s) removed: 500 MB more room for images
(journal) 1 old image(s) removed: 500 MB more room for images
left: b1 c3 c4 d1 n1 o1 u1 z1
-- from 90 % full on the image each container ran before goes too, with a name or without; what a note names stays
76 %, and a pull found no room; kn-control is not well, only its earlier image stays:
a new image has no room on the disk: earlier images of kn-web are removed; the one an update's Go back uses stays
(journal) a new image has no room on the disk: earlier images of kn-web are removed; the one an update's Go back uses stays
old images removed: nginx 1-alpine
1 old image(s) removed: 50 MB more room for images
(journal) 1 old image(s) removed: 50 MB more room for images
left: b1 c3 c4 d1 n2 o1 u1 z1
kn-web has no container on its new image, and what is noted is older than this update:
a new image has no room on the disk: earlier images of kn-control are removed; the one an update's Go back uses stays
(journal) a new image has no room on the disk: earlier images of kn-control are removed; the one an update's Go back uses stays
old images without a name removed: registry.example/app/control c3
1 old image(s) removed: 100 MB more room for images
(journal) 1 old image(s) removed: 100 MB more room for images
left: b1 c4 d1 n1 n2 o1 u1 z1
this update has not looked at kn-web yet:
a new image has no room on the disk: earlier images of kn-control are removed; the one an update's Go back uses stays
(journal) a new image has no room on the disk: earlier images of kn-control are removed; the one an update's Go back uses stays
old images without a name removed: registry.example/app/control c3
1 old image(s) removed: 100 MB more room for images
(journal) 1 old image(s) removed: 100 MB more room for images
left: b1 c4 d1 n1 n2 o1 u1 z1
all well:
a new image has no room on the disk: earlier images of kn-control kn-web are removed; the one an update's Go back uses stays
(journal) a new image has no room on the disk: earlier images of kn-control kn-web are removed; the one an update's Go back uses stays
old images removed: nginx 1-alpine
old images without a name removed: registry.example/app/control c3
2 old image(s) removed: 150 MB more room for images
(journal) 2 old image(s) removed: 150 MB more room for images
left: b1 c4 d1 n2 o1 u1 z1
74 %:
left: b1 c3 c4 d1 n1 n2 o1 u1 z1
75 %:
left: b1 c3 c4 d1 n1 n2 o1 u1 z1
89 %:
left: b1 c3 c4 d1 n1 n2 o1 u1 z1
90 %:
the disk under the images is 90% full: earlier images of kn-control kn-web are removed; the one an update's Go back uses stays
(journal) the disk under the images is 90% full: earlier images of kn-control kn-web are removed; the one an update's Go back uses stays
old images removed: nginx 1-alpine
old images without a name removed: registry.example/app/control c3
2 old image(s) removed: 150 MB more room for images
(journal) 2 old image(s) removed: 150 MB more room for images
left: b1 c4 d1 n2 o1 u1 z1
ran kn-control c4
ran kn-web n2
ran kn-db d1
-- nearly full, and a container is not well: the old images go all the same, the ones they ran before stay
74 %:
old images stay for now: not every container is running and healthy
left: b1 c0 c4 c9 d1 n2 o1 u1 z1
75 %:
the disk under the images is 75% full: old images go although not every container is running and healthy
old images without a name removed: registry.example/app/control c0
1 old image(s) removed: 100 MB more room for images
(journal) 1 old image(s) removed: 100 MB more room for images
left: b1 c4 c9 d1 n2 o1 u1 z1
95 %:
left: b1 c4 c9 d1 n2 o1 u1 z1
-- a name of their own that somebody gave it once, and a name by its digest only
EOF
# (podman remembers the name somebody gave it, and it stays; docker lists both like an old copy of the stack's own repository)
if [[ $1 == podman ]]; then printf '%s\n' "old images without a name removed: registry.example/app/control p1" \
    "1 old image(s) removed: 10 MB more room for images" "(journal) 1 old image(s) removed: 10 MB more room for images" "left: b1 c4 c9 d1 m1 n2 o1 u1 z1"; else printf '%s\n' \
    "old images without a name removed: registry.example/app/control m1 p1" "2 old image(s) removed: 20 MB more room for images" \
    "(journal) 2 old image(s) removed: 20 MB more room for images" "left: b1 c4 c9 d1 n2 o1 u1 z1"; fi; }
for rt in podman docker; do
    out=$(bash "$tmp/nameless.sh" "$tmp/nameless-$rt" "$rt" 2>&1) || { echo "images without a name ($rt) ended early:"; echo "$out"; exit 1; }
    out=$(sed "s|docker.io/library/||; s|docker.io/||" <<<"$out")
    [[ $out == "$(expect_nameless "$rt")" ]] || { echo "images without a name ($rt):"; diff <(expect_nameless "$rt") <(echo "$out") || true; exit 1; }
done
# nothing else removes an image: no prune of the runtime in an update or an apply, of any repository on the machine
if grep -n 'image prune\|ks_stack_prune' kiwi-stack lib.sh; then echo "only the old images of the stack's own repositories go: no prune"; exit 1; fi
# an apply looks at them at its end, once its check has passed (both kinds of apply), and never fails for it; and its
# stack.env says which image names the stack has (the command reads them there), without one bash would read as more
out=$(bash -c '
set -euo pipefail
. ./lib.sh
/usr/local/bin/kiwi-stack() { echo "kiwi-stack $*"; return "${rc:-0}"; }
ks_warn() { echo "warning: $*"; }
ks_stack_old_images; rc=1; ks_stack_old_images; echo "goes on"
KS_STACK_IMAGES=(registry.example/app/control:2.4.0 "docker.io/library/nginx:1-alpine" "x:\$(reboot)" "a b" registry.example/db@sha256:0a1b)
ks_stack_image_names 2>&1')
[[ $out == "kiwi-stack old-images quiet
kiwi-stack old-images quiet
warning: the old images of the stack could not be looked at (kiwi-stack old-images)
goes on
registry.example/app/control:2.4.0 docker.io/library/nginx:1-alpine registry.example/db@sha256:0a1b" ]] || { echo "old images in an apply:"; echo "$out"; exit 1; }
grep -qxF '        echo "STACK_IMAGES=\"$(ks_stack_image_names)\""' lib.sh || { echo "stack.env does not say STACK_IMAGES"; exit 1; }
for f in ks_stack_apply ks_stack_parts; do
    sed -n "/^$f() {/,/^}/p" lib.sh | grep -A3 -xF '    ks_stack_verified' | grep -qx '    ks_stack_old_images.*' \
        || { echo "$f must look at the old images once its check has passed"; exit 1; }
done
grep -qxF '        (( UPDATE_RC )) || old_images quiet || true' kiwi-stack || { echo "an update that ended well must look at the old images"; exit 1; }
[[ $(grep -c '^        old-images) old_images "${@:2}" ;;$' kiwi-stack) == 2 ]] || { echo "old-images must be a verb in both runtimes"; exit 1; }
# an app whose restore broke off is kept down (kiwi-modules' backup.sh writes not-back/APP): said, and left out of a compose up
cat > "$tmp/kept.sh" <<'EOF'
set -euo pipefail
. "$KS_DISKS_SH"
eval "$(sed -n "/^compose() {/p; /^docker_state() {/p; /^in_turn() {/,/^}/p; /^up_all() {/,/^}/p; /^checked_no() {/,/^}/p; /^compose_needs() {/p; /^compose_look() {/,/^}/p; /^kept_down() {/,/^}/p; /^verify() {/,/^}/p" kiwi-stack)"
wait_for_disks() { :; }
KS_STARTS_LOCK=$1/run/starts.lock STACK_DIR=$1 STACK_RUNTIME=docker STACK_SERVICES="kn-web kn-paperless kn-paperless-db" KS_VERIFY_TRIES=0 KS_SLEEPING=$1/none
from_before() { return 1; }
wait_well() { :; }
docker() { case $* in *" config --services") printf '%s\n' kn-paperless-db kn-web kn-paperless kn-paperless-web kn-paperless-more ;; compose*) echo "docker $*" ;; inspect*) [[ ${!#} == kn-web ]] && echo running || echo exited ;; esac; }
up_all
mkdir -p "$1/kiwi/backup/not-back"; printf 'kn-paperless\nkn-paperless-db\n' > "$1/kiwi/backup/not-back/paperless"
echo kn-gone > "$1/kiwi/backup/not-back/gone"          # (an app that left meanwhile: compose does not know it)
up_all
verify now 2>&1 || echo "exit $?"
# one that asks for something on the machine first (x-kiwi-check), what lives in its network and what needs that; one in a profile is not asked
rm -r "$1/kiwi/backup/not-back"
cat > "$1/docker-compose.yml" <<'YML'
services:
  kn-web:
    image: x
    x-kiwi-check: /usr/bin/bash -c "exit 0"
  kn-paperless:
    image: x
    x-kiwi-check: /usr/bin/bash -c 'exit 1'
  kn-paperless-db:
    network_mode: service:kn-paperless
  kn-paperless-web:
    depends_on:
    - kn-paperless-db
    image: x
  kn-paperless-more:
    depends_on: [kn-web, "kn-paperless-web"]
  kn-ready:
    x-kiwi-check: 'false'
    profiles:
    - kiwi-ready
networks:
  kn-net:
    x-kiwi-check: 'false'
YML
up_all 2>&1
EOF
out=$(bash "$tmp/kept.sh" "$tmp/kept" 2>&1) || { echo "kept down ended early:"; echo "$out"; exit 1; }
want="docker compose --file $tmp/kept/docker-compose.yml up --detach --remove-orphans
docker compose --file $tmp/kept/docker-compose.yml rm --stop --force kn-paperless kn-paperless-db
docker compose --file $tmp/kept/docker-compose.yml up --detach --remove-orphans kn-web kn-paperless-web kn-paperless-more
kept down: kn-paperless, kn-paperless-db: the restore of paperless broke off (kiwi-stack restore paperless)
not running: kn-paperless (exited)
not running: kn-paperless-db (exited)
exit 1
kiwi-stack: kn-paperless does not start: what it needs on this machine is not there (/usr/bin/bash -c 'exit 1')
docker compose --file $tmp/kept/docker-compose.yml rm --stop --force kn-paperless kn-paperless-db kn-paperless-web kn-paperless-more
docker compose --file $tmp/kept/docker-compose.yml up --detach --remove-orphans kn-web"
[[ $out == "$want" ]] || { echo "kept down:"; diff <(echo "$want") <(echo "$out") || true; exit 1; }
# docker, one app must not take the others down with it: its check hangs, or its container cannot be removed. And what restarts with
# the VPN client leaves out an app whose restore broke off (docker restart starts one that is stopped), and one with no container;
# the ready ones and the leased ones refuse it, as podman's masked unit does
cat > "$tmp/apart.sh" <<'EOF'
set -euo pipefail
. "$KS_DISKS_SH"
eval "$(sed -n "/^compose() {/p; /^in_turn() {/,/^}/p; /^up_all() {/,/^}/p; /^profile_up() {/,/^}/p; /^checked_no() {/,/^}/p; /^compose_needs() {/p; /^compose_look() {/,/^}/p; /^kept_down() {/,/^}/p; /^vpn_restart() {/,/^}/p; /^vpn_restart_docker() {/,/^}/p; /^ready() {/,/^}/p; /^lease() {/,/^}/p" kiwi-stack)"
wait_for_disks() { :; }
KS_STARTS_LOCK=$1/run/starts.lock STACK_DIR=$1 STACK_RUNTIME=docker STACK_SERVICES="kn-web kn-loader" KS_CHECK_LIMIT=1; mkdir -p "$1/kiwi/backup/not-back"
proxy_now() { :; }
docker() {
    case $* in
        *" rm "*) echo "docker rm ${*: -1}"; [[ -z ${STUCK:-} ]] ;;
        *" config --services") printf '%s\n' kn-web kn-loader ;;
        *" up "*) echo "docker up ${*: -1}" ;;
        "inspect "*) case ${!#} in kn-gone) return 1 ;; *) echo true ;; esac ;;
        *) echo "docker $*" ;;
    esac
}
printf 'services:\n  kn-web:\n    image: x\n  kn-loader:\n    x-kiwi-check: sleep 20\n' > "$1/docker-compose.yml"
up_all 2>&1 && echo "hangs: 0"
STUCK=1; up_all 2>/dev/null || echo "stuck: $?"; STUCK=''
echo kn-loader > "$1/kiwi/backup/not-back/loader"
STACK_VPN_CONTAINER=kn-vpn STACK_VPN_DEPENDENTS="kn-loader kn-gone kn-other" STACK_LEASED="kn-loader" STACK_READY="kn-loader"
vpn_restart
(ready start 2>&1) || echo "ready: $?"
(lease start 2>&1) || echo "lease: $?"
# the same with an app whose check says no: in a profile, too
rm -r "$1/kiwi/backup/not-back"
printf 'services:\n  kn-loader:\n    x-kiwi-check: echo "kiwi-stack: no disk"; false\n    profiles:\n    - kiwi-leased\n' > "$1/docker-compose.yml"
vpn_restart 2>&1
(ready start 2>&1) || echo "ready: $?"
(lease start 2>&1) || echo "lease: $?"
sed -i 's/false$/true/' "$1/docker-compose.yml"
(lease start 2>&1)
# what it needs starts with it: that one's check counts too, unless it runs
printf '    depends_on:\n    - kn-db\n  kn-db:\n    x-kiwi-check: echo "kiwi-stack: no disk for it"; false\n    profiles:\n    - kiwi-leased\n' >> "$1/docker-compose.yml"
docker_state() { echo missing; }; (lease start 2>&1) || echo "lease, its database: $?"
docker_state() { echo running; }; (lease start 2>&1) || echo "lease, its database runs: $?"
# ...and what a running one needs, too: compose starts that as well
sed -i 's/^    - kn-db$/    - kn-api/' "$1/docker-compose.yml"; printf '  kn-api:\n    depends_on:\n    - kn-db\n    profiles:\n    - kiwi-leased\n' >> "$1/docker-compose.yml"
docker_state() { if [[ $1 == kn-api ]]; then echo running; else echo missing; fi; }; (lease start 2>&1) || echo "lease, the database of what runs: $?"
# a restore that takes an app down holds the lock: a start waits for it, and gives up in the end
(
    flock 7; sleep 1.5
    mkdir -p "$1/kiwi/backup/not-back"; echo kn-loader > "$1/kiwi/backup/not-back/loader"
) 7>"$KS_STARTS_LOCK" & sleep 0.5
KS_STARTS_WAIT=0 lease start 2>&1 || echo "lease in the middle: $?"
lease start 2>&1 || echo "lease after it: $?"
EOF
out=$(timeout 15 bash "$tmp/apart.sh" "$tmp/apart" 2>&1) || { echo "one app apart from the others ended early:"; echo "$out"; exit 1; }
want="kiwi-stack: kn-loader does not start: what it needs on this machine is not there (sleep 20)
docker rm kn-loader
docker up kn-web
hangs: 0
docker rm kn-loader
docker up kn-web
stuck: 1
kiwi-stack: kn-loader does not start: what it needs on this machine is not there (sleep 20)
docker restart kn-vpn kn-other
kn-loader stays down: its restore broke off (kiwi-stack restore)
ready: 1
kn-loader stays down: its restore broke off (kiwi-stack restore)
lease: 1
kiwi-stack: kn-loader does not start: no disk
docker restart kn-vpn kn-other
kiwi-stack: kn-loader does not start: no disk
ready: 1
kiwi-stack: kn-loader does not start: no disk
lease: 1
docker up kn-loader
kiwi-stack: kn-db does not start: no disk for it
lease, its database: 1
docker up kn-loader
kiwi-stack: kn-db does not start: no disk for it
lease, the database of what runs: 1
kiwi-stack: a restore has been stopping an app for 15 minutes: nothing was started
lease in the middle: 1
kn-loader stays down: its restore broke off (kiwi-stack restore)
lease after it: 1"
[[ $out == "$want" ]] || { echo "one app apart from the others:"; diff <(echo "$want") <(echo "$out") || true; exit 1; }
# an app whose disk is not mounted (nofail, and /etc/fstab names it): its containers ask before they start, and it is said which one.
# On, above and below its folder, through a link too (/mnt on CoreOS); not one that nobody mounts at the start, nor another app's
D=$tmp/disks; mkdir -p "$D/bin" "$D/real/data/app" "$D/etc/quadlets" "$D/stack"; ln -s real "$D/link"
root="1 0 254:1 / / rw - ext4 /dev/vda1 rw" disk="36 1 254:16 / $D/real/data rw - xfs /dev/vdb rw"; echo "$root" > "$D/table"
# (nothing may ask the folders: one on a server that does not answer waits for ever)
for f in mountpoint stat df findmnt; do printf '#!/bin/bash\necho "%s asks the folder" >&2; exit 1\n' "$f" > "$D/bin/$f"; chmod +x "$D/bin/$f"; done
printf '%s\n' '# a comment' "UUID=1 / ext4 defaults 0 1" "LABEL=data $D/real/data auto nofail 0 2" "/dev/sdz1 $D/usb\\040stick auto noauto 0 0" '/swap none swap sw 0 0' > "$D/fstab"
asks() { PATH=$D/bin:$PATH KS_FSTAB=$D/fstab KS_MOUNTINFO=$D/table ./kiwi-stack mounted "$@" 2>&1; }
for f in real/data/app real/data link/data/app real; do
    out=$(asks /etc "$D/$f") && { echo "$f: its disk is away, and nobody said so"; exit 1; }
    [[ $out == "kiwi-stack: the disk of $D/real/data (LABEL=data) is not mounted" ]] || { echo "$f: $out"; exit 1; }
done
asks "$D/real/database" "$D/usb stick" || { echo "a disk that no folder of the app needs keeps it down"; exit 1; }
printf '%s\n' "$root" "$disk" '' > "$D/table"
asks "$D/link/data/app" "$D/real" || { echo "the disk is there, and the app stays down"; exit 1; }
# a server that does not answer: what lies on a mounted disk is not looked at, not even for its links
printf '#!/bin/bash\n[[ "${!#}" != "%s"/real/data* ]] || sleep 60\nexec /usr/bin/readlink "$@"\n' "$D" > "$D/bin/readlink"; chmod +x "$D/bin/readlink"
cp "$D/fstab" "$D/fstab-own"; sed -i "s|^LABEL=data|server:/data|" "$D/fstab"
echo "LABEL=other $D/other auto nofail 0 2" >> "$D/fstab"             # (while another disk is missing)
began=$SECONDS; asks "$D/real/data/app" || { echo "a server that does not answer is taken for a disk that is missing"; exit 1; }
(( SECONDS - began < 4 )) || { echo "the look at the disks waits for a server that does not answer"; exit 1; }
rm "$D/bin/readlink"; mv "$D/fstab-own" "$D/fstab"
# a link on a mounted disk that leads to another one, which is away
echo "LABEL=old $D/archive auto nofail 0 2" >> "$D/fstab"; mkdir -p "$D/archive"; ln -s "$D/archive/photos" "$D/real/data/photos"
out=$(asks "$D/real/data/app" "$D/real/data/photos") && { echo "a link to a disk that is away, and nobody said so"; exit 1; }
[[ $out == "kiwi-stack: the disk of $D/archive (LABEL=old) is not mounted" ]] || { echo "a link to another disk: $out"; exit 1; }
# a link that lies in the bare folder itself, where the disk is not: it leads elsewhere, and the disk is away all the same
ln -s "$D/other" "$D/archive/stack"
out=$(asks --above "$D/archive/stack/kiwi") && { echo "a link in the bare folder hides that its disk is away"; exit 1; }
rm "$D/archive/stack"
# only the one a folder lies on, for the stack's own folder
out=$(asks --above "$D/archive/stack") && { echo "the stack's folder on a disk that is away"; exit 1; }
[[ $out == "kiwi-stack: the disk of $D/archive (LABEL=old) is not mounted" ]] || { echo "the stack's folder: $out"; exit 1; }
asks --above "$D" || { echo "a disk below the stack's folder is not the one it lies on"; exit 1; }
sed -i '$d' "$D/fstab"; rm "$D/real/data/photos"; echo "$root" > "$D/table"
cat > "$D/run.sh" <<'EOF'
set -euo pipefail
. "$KS_DISKS_SH"
eval "$(sed -n "/^compose() {/p; /^docker_state() {/p; /^in_turn() {/,/^}/p; /^up_all() {/,/^}/p; /^checked_no() {/,/^}/p; /^compose_needs() {/p; /^compose_look() {/,/^}/p; /^kept_down() {/,/^}/p; /^verify() {/,/^}/p" kiwi-stack)"
D=$1; export KS_FSTAB=$D/fstab KS_MOUNTINFO=$D/table PATH=$D/bin:$PATH
wait_for_disks() { echo "waits for: $*"; }
KS_STARTS_LOCK=$D/starts.lock STACK_DIR=$D/stack STACK_RUNTIME=docker STACK_SERVICES="kn-web kn-app" KS_VERIFY_TRIES=0 KS_SLEEPING=$D/none KS_QUADLET_DIR=$D/etc/quadlets
from_before() { return 1; }; wait_well() { :; }; misrouted() { :; }; systemctl() { [[ $2 == kn-web.service ]] && echo active || echo activating; }
docker() { case $* in *" config --services") printf '%s\n' kn-web kn-app ;; compose*) echo "docker ${*:4}" ;; inspect*) [[ ${!#} == kn-web ]] && echo running || echo missing ;; esac; }
printf 'services:\n  kn-web:\n    image: x\n  kn-app:\n    x-kiwi-check: true && %s/kiwi-stack mounted /etc '"'%s/real/data/app'"'\n' "$PWD" "$D" > "$STACK_DIR/docker-compose.yml"
up_all 2>&1
verify now 2>&1 || echo "exit $?"
STACK_RUNTIME=podman
printf '[Service]\nExecStartPre=/x/kiwi/through-vpn.sh has 1.2.3.4\nExecStartPre=/usr/local/bin/kiwi-stack mounted /etc %s/link/data/app\n' "$D" > "$KS_QUADLET_DIR/kn-app.container"
verify now 2>&1 || echo "exit $?"
wait_for_stack_disks
STACK_RUNTIME=docker; echo "== an apply: said, and it does not fail"
printf '  kn-front:\n    image: x\n    depends_on:\n    - kn-app\n' >> "$STACK_DIR/docker-compose.yml"; STACK_SERVICES+=" kn-front"
KS_VERIFY_SNAPSHOT=$D/snapshot verify now 2>&1 || echo "exit $?"
STACK_SERVICES+=" kn-gone"; KS_VERIFY_SNAPSHOT=$D/snapshot verify now 2>&1 || echo "exit $?"      # (another one that is down fails it)
STACK_RUNTIME=podman STACK_SERVICES="kn-web kn-app"; echo "== the disk is there"
cat "$D/table-with" > "$D/table"
verify now 2>&1 || echo "exit $?"
EOF
printf '%s\n' "$root" "$disk" > "$D/table-with"
out=$(bash "$D/run.sh" "$D" 2>&1) || { echo "a missing disk ended early:"; echo "$out"; exit 1; }
gone="the disk of $D/real/data (LABEL=data) is not mounted"
want="waits for: $D/real/data
kiwi-stack: kn-app does not start: the disk of $D/real/data (LABEL=data) is not mounted
docker rm --stop --force kn-app
docker up --detach --remove-orphans kn-web
kept down: kn-app: the disk of $D/real/data (LABEL=data) is not mounted
not running: kn-app (missing)
exit 1
kept down: kn-app: the disk of $D/real/data (LABEL=data) is not mounted
not running: kn-app (activating)
exit 1
waits for: $D/real/data
== an apply: said, and it does not fail
kept down: kn-app: $gone
kept down: kn-front: $gone
the others are running
kept down: kn-app: $gone
kept down: kn-front: $gone
not running: kn-gone (missing)
exit 1
== the disk is there
not running: kn-app (activating)
exit 1"
[[ $out == "$want" ]] || { echo "a missing disk:"; diff <(echo "$want") <(echo "$out") || true; exit 1; }
# docker: what a container has mounted is compared with what is there now (docker started it on the bare folder before the disk came);
# one that gives no answer runs on; a disk inside the stack's folder counts too
mkdir -p "$D/proc/11" "$D/proc/12" "$D/proc/13"
cat > "$D/starts.sh" <<'EOF'
set -euo pipefail
. "$KS_DISKS_SH"
eval "$(sed -n "/^compose() {/p; /^docker_state() {/p; /^in_turn() {/,/^}/p; /^up_all() {/,/^}/p; /^checked_no() {/,/^}/p; /^compose_needs() {/p; /^compose_look() {/,/^}/p; /^kept_down() {/,/^}/p" kiwi-stack)"
eval "$(sed -n "/^profile_up() {/,/^}/p" kiwi-stack)"
# checked_no runs the command in another shell. Both it and the timeout check use this checkout.
eval "$(declare -f checked_no | sed "s|/usr/local/bin/kiwi-stack|$PWD/kiwi-stack|g")"
D=$1; export KS_FSTAB=$D/fstab KS_MOUNTINFO=$D/table KS_PROC=$D/proc PATH=$D/bin:$PATH
KS_STARTS_LOCK=$D/starts.lock STACK_DIR=$D/stack STACK_RUNTIME=docker STACK_SERVICES="kn-web kn-app kn-net" KS_CHECK_LIMIT=1
wait_for_disks() { echo "waits for: $*"; }
docker() {
    case $* in
        *" config --services") printf '%s\n' kn-web kn-app kn-net ;;
        compose*) echo "docker ${*:4}" ;;
        "inspect -f {{.State.Status}} "*) echo running ;;
        inspect*) printf '/kn-web\t11\t%s\t/data\t/data\n/kn-app\t12\t%s\t/data\t/data%b\n/kn-net\t13\t%s\t/etc/x\t/etc/x\n' "$D/real/data/web dir" "${SRC:-$D/link/data/app}" "${OWN:-}" "$D/stack/x" ;;
    esac
}
printf 'services:\n  kn-web:\n    image: x\n  kn-app:\n    x-kiwi-check: %s\n  kn-net:\n    network_mode: service:kn-app\n' "${CHECK:-true}" > "$STACK_DIR/docker-compose.yml"
[[ -z ${INSIDE:-} ]] || printf '    volumes:\n    - a_volume:/x\n    - "%s/stack/inside/a b:/data:z"\n' "$D" >> "$STACK_DIR/docker-compose.yml"
up_all 2>&1
EOF
starts() { env "$@" bash "$D/starts.sh" "$D" 2>&1; }
printf '%s\n' "$root" "$disk" > "$D/table"
printf '%s\n' "9 1 254:16 /web\\040dir /data rw - xfs /dev/vdb rw" > "$D/proc/11/mountinfo"
printf '%s\n' "9 1 254:16 /app /data rw - xfs /dev/vdb rw" > "$D/proc/12/mountinfo"
printf '%s\n' "9 1 254:1 $D/stack/x /etc/x rw - ext4 /dev/vda1 rw" > "$D/proc/13/mountinfo"
same="waits for: 
docker up --detach --remove-orphans"
[[ $(starts) == "$same" ]] || { echo "each on its disk, and yet:"; starts; exit 1; }
printf '%s\n' "9 1 254:16 / /data rw - nfs4 server:/data/app rw" > "$D/proc/12/mountinfo"               # (a network mount has the folder there)
[[ $(starts) == "$same" ]] || { echo "an app on a network mount:"; starts; exit 1; }
: > "$D/proc/12/mountinfo"                                                                         # (it ended meanwhile)
[[ $(starts) == "$same" ]] || { echo "an app that ended meanwhile:"; starts; exit 1; }
printf '%s\n' "9 1 254:1 $D/real/data/app /data rw - ext4 /dev/vda1 rw" > "$D/proc/12/mountinfo"      # (what lay under the disk)
want="waits for: 
kiwi-stack: kn-app runs without the disk of $D/real/data (LABEL=data), which was mounted after it started: it starts again
docker rm --stop --force kn-app kn-net
docker up --detach --remove-orphans kn-web kn-app kn-net"
mkdir -p "$D/lease"; echo running > "$D/lease/state-app"        # (only taken down: kiwi-lease knows whether it may run here)
got=$(starts STACK_LEASED=kn-app KIWI_LEASE_RUN="$D/lease")
[[ $got == *"--profile kiwi-leased rm --stop --force kn-app"* && $got != *"up --detach kn-app"* && ! -e $D/lease/state-app ]] || { echo "a leased app on what lay under its disk: $got"; exit 1; }
[[ $(starts) == "$want" ]] || { echo "an app on what lay under its disk:"; diff <(echo "$want") <(starts); exit 1; }
printf '%s\n' "9 1 254:16 /app /data rw - xfs /dev/vdb rw" > "$D/proc/12/mountinfo"
# its folder is a link on the disk, to another place there or on the system disk: the container has what is behind it, and runs on.
# Behind the link lies what lay under the disk: it starts again. A link that gives no answer: it runs on
mkdir -p "$D/real/data/store/app" "$D/local"; ln -s store/app "$D/real/data/moved"; ln -s "$D/local" "$D/real/data/out"
printf '%s\n' "9 1 254:16 /store/app /data rw - xfs /dev/vdb rw" > "$D/proc/12/mountinfo"
[[ $(starts SRC="$D/real/data/moved") == "$same" ]] || { echo "a link on the disk:"; starts SRC="$D/real/data/moved"; exit 1; }
printf '%s\n' "9 1 254:1 $D/local /data rw - ext4 /dev/vda1 rw" > "$D/proc/12/mountinfo"
[[ $(starts SRC="$D/real/data/out") == "$same" ]] || { echo "a link off the disk:"; starts SRC="$D/real/data/out"; exit 1; }
printf '%s\n' "9 1 254:1 $D/real/data/store/app /data rw - ext4 /dev/vda1 rw" > "$D/proc/12/mountinfo"
[[ $(starts SRC="$D/real/data/moved") == "$want" ]] || { echo "a link to what lay under the disk:"; starts SRC="$D/real/data/moved"; exit 1; }
printf '#!/bin/bash\n[[ "${!#}" != "%s"/real/data* ]] || exit 124\nexec /usr/bin/readlink "$@"\n' "$D" > "$D/bin/readlink"; chmod +x "$D/bin/readlink"
[[ $(starts SRC="$D/real/data/moved") == "$same" ]] || { echo "a link that gives no answer:"; starts SRC="$D/real/data/moved"; exit 1; }
rm "$D/bin/readlink"
# a disk is mounted inside its folder: the container has it, or began before it came. One with something of its own there, as its
# compose file says, is not started again and again for it; a name that only begins alike is no such thing
echo "LABEL=in $D/real/data/app/cache auto nofail 0 2" >> "$D/fstab"; echo "37 36 254:32 / $D/real/data/app/cache rw - xfs /dev/vdc rw" >> "$D/table"
printf '%s\n' "9 1 254:16 /app /data rw - xfs /dev/vdb rw" "10 9 254:32 / /data/cache rw - xfs /dev/vdc rw" > "$D/proc/12/mountinfo"
[[ $(starts) == "$same" ]] || { echo "a disk inside its folder:"; starts; exit 1; }
printf '%s\n' "9 1 254:16 /app /data rw - xfs /dev/vdb rw" "10 9 254:1 /srv/mine /data/cache rw - ext4 /dev/vda1 rw" > "$D/proc/12/mountinfo"
[[ $(starts OWN='\t/data/cache') == "$same" ]] || { echo "a folder of its own over a disk inside its folder:"; starts OWN='\t/data/cache'; exit 1; }
sed -i '$d' "$D/proc/12/mountinfo"
[[ $(starts OWN='\t/data/cac\t/other') == *"docker rm --stop --force kn-app kn-net"* ]] || { echo "it began before the disk inside its folder came:"; starts OWN='\t/data/cac\t/other'; exit 1; }
sed -i '$d' "$D/fstab"; sed -i '$d' "$D/table"
# a disk that is mounted when somebody looks, and is not now: the container has it, and runs on
printf '%s\n' "$root" "36 1 0:50 / $D/real/data rw - autofs systemd-1 rw" > "$D/table"
printf '%s\n' "9 1 254:16 /app /data rw - xfs /dev/vdb rw" > "$D/proc/12/mountinfo"
[[ $(starts) == "$same" ]] || { echo "a disk that is mounted when somebody looks:"; starts; exit 1; }
printf '%s\n' "$root" "36 1 0:50 / $D/real/data rw - autofs systemd-1 rw" "$disk" > "$D/table"
[[ $(starts) == "$same" ]] || { echo "...and somebody has:"; starts; exit 1; }
printf '%s\n' "$root" "$disk" > "$D/table"
# the check of its disk gives no answer in time: it runs on; one that asks for the way through the VPN is not left running so
want="waits for: 
kiwi-stack: kn-app is left as it runs: no answer whether its disk is mounted
docker up --detach --remove-orphans kn-web kn-net"
got=$(starts CHECK="$PWD/kiwi-stack mounted /x; sleep 30")
[[ $(sort <<<"$got") == "$(sort <<<"$want")" ]] || { echo "no answer whether its disk is mounted:"; echo "$got"; exit 1; }
got=$(starts CHECK="true && $PWD/kiwi-stack mounted /x; sleep 30")
[[ $(sort <<<"$got") == "$(sort <<<"$want")" ]]
got=$(starts CHECK="sleep 30 && $PWD/kiwi-stack mounted /x")
[[ $got == *"docker rm --stop --force kn-app kn-net"* ]]
got=$(starts CHECK="sleep 30")
[[ $got == *"docker rm --stop --force kn-app kn-net"* ]] || { echo "another check without an answer:"; echo "$got"; exit 1; }
# a disk mounted inside the stack's folder
printf '%s\n' "LABEL=in $D/stack/inside auto nofail 0 2" >> "$D/fstab"
want="waits for: $D/stack/inside
kiwi-stack: kn-net does not start: the disk of $D/stack/inside (LABEL=in) is not mounted
docker rm --stop --force kn-net
docker up --detach --remove-orphans kn-web kn-app"
[[ $(starts INSIDE=1) == "$want" ]] || { echo "a disk inside the stack's folder:"; diff <(echo "$want") <(starts INSIDE=1); exit 1; }
# ...or behind a link in it
sed -i "s|^LABEL=in $D/stack/inside|LABEL=in $D/faraway|" "$D/fstab"; mkdir -p "$D/faraway"; ln -s "$D/faraway" "$D/stack/inside"
[[ $(starts INSIDE=1) == "${want//"$D/stack/inside"/"$D/faraway"}" ]] || { echo "a disk behind a link in the stack's folder:"; starts INSIDE=1; exit 1; }
rm "$D/stack/inside"
sed -i '$d' "$D/fstab"
# an app that needs two disks waits for both: the first one alone starts nothing, and nobody waited for the second. The disks are
# asked for before the look at what may start: one that comes between the two starts nothing either, but for the wait
printf '%s\n' "LABEL=two $D/two auto nofail 0 2" "LABEL=below $D/real/data/app/below auto nofail 0 2" >> "$D/fstab"; echo "$root" > "$D/table"
got=$(starts CHECK="$PWD/kiwi-stack mounted $D/two/x $D/link/data/app")
[[ $got == "waits for: $D/real/data $D/real/data/app/below $D/two"$'\n'* ]] || { echo "an app that needs more than one disk:"; echo "$got"; exit 1; }
got=$(starts CHECK="$PWD/kiwi-stack mounted $D/two/x && true && $PWD/kiwi-stack mounted $D/link/data/app")
[[ $got == "waits for: $D/real/data $D/real/data/app/below $D/two"$'\n'* ]] || { echo "two looks at disks in one check:"; echo "$got"; exit 1; }
sed -i '$d' "$D/fstab"; sed -i '$d' "$D/fstab"
# the wait for a disk: once one is there what waited starts, with the stack's own service where that is down
printf '#!/bin/bash\necho "systemctl $*" >> "%s/calls"; case $1 in is-active) cat "%s/state" ;; show) echo "ActiveEnterTimestampMonotonic=$(cat "%s/since")" ;; esac\n' "$D" "$D" "$D" > "$D/bin/systemctl"
echo 0 > "$D/since"
printf '#!/bin/bash\n[[ $1 == LABEL=data ]]\n' > "$D/bin/findfs"; printf '#!/bin/bash\necho a-disk.mount\n' > "$D/bin/systemd-escape"
chmod +x "$D/bin/systemctl" "$D/bin/findfs" "$D/bin/systemd-escape"
sed "s|/usr/local/bin/kiwi-stack up|echo up >> $D/calls|" kiwi-stack > "$D/waits"
for state in active failed; do
    echo "$state" > "$D/state"; rm -f "$D/calls"; echo "$root" > "$D/table"
    ( sleep 1.5; cat "$D/table-with" > "$D/table" ) &
    PATH=$D/bin:$PATH KS_FSTAB=$D/fstab KS_MOUNTINFO=$D/table KS_DISK_POLL=0.5 timeout 20 bash "$D/waits" when-mounted "$D/real/data" >/dev/null 2>&1 || { echo "the wait for a disk does not end"; exit 1; }
    wait
    grep -qx "systemctl start --no-block a-disk.mount" "$D/calls" || { echo "a disk that came late is not mounted"; exit 1; }
    case $state in active) want=up ;; failed) want="systemctl start kiwi-stack.service" ;; esac
    grep -qx "$want" "$D/calls" || { echo "the disk is there, the stack is $state, and nothing starts:"; cat "$D/calls"; exit 1; }
done
# one that was mounted since the start is not mounted by itself: somebody unmounted it. Mounted again, what waits for it starts
echo 62828315 > "$D/since"; echo active > "$D/state"; rm -f "$D/calls"; echo "$root" > "$D/table"
( sleep 1.5; cat "$D/table-with" > "$D/table" ) &
PATH=$D/bin:$PATH KS_FSTAB=$D/fstab KS_MOUNTINFO=$D/table KS_DISK_POLL=0.5 timeout 20 bash "$D/waits" when-mounted "$D/real/data" >/dev/null 2>&1 || { echo "the wait for a disk does not end"; exit 1; }
wait
if grep -q "^systemctl start" "$D/calls"; then echo "a disk that somebody unmounted is mounted again:"; cat "$D/calls"; exit 1; fi
grep -qx up "$D/calls" || { echo "the disk is mounted again, and nothing starts"; exit 1; }
# what is there: a volume of LVM, by its own path; an encrypted one, by the disk under it; and a path says no more than it is there
late() { # DEVICE CRYPTTAB: is a mount of it asked for?
    rm -f "$D/calls"
    # shellcheck disable=SC2016   # (for the shell it starts)
    PATH=$D/bin:$PATH KS_CRYPTTAB=$2 bash -c 'set -euo pipefail; . "$KS_DISKS_SH"; DISK_AT=(/mnt/x) DISK_REAL=(/mnt/x) DISK_DEV=("$1") DISK_ON=(""); mount_late 1 /mnt/x; echo goes on' _ "$1" | grep -qx "goes on" || { echo "the wait ended"; return; }
    if grep -q "^systemctl start" "$D/calls" 2>/dev/null; then echo yes; else echo no; fi
}
echo 0 > "$D/since"; : > "$D/disk"; printf '%s\n' "open $D/disk none luks" "shut $D/nodisk none luks" > "$D/crypttab"
got="$(late "$D/disk" "$D/none") $(late "$D/nodisk" "$D/none") $(late LABEL=data "$D/none") $(late LABEL=no "$D/none") $(late /dev/mapper/open "$D/crypttab") $(late /dev/mapper/shut "$D/crypttab") $(late /dev/mapper/vg-data "$D/crypttab") $(late /dev/mapper/vg-data "$D/none")"
[[ $got == "yes no yes no yes no no no" ]] || { echo "which disks are there: $got"; exit 1; }
if [[ -e /dev/mapper/control ]]; then [[ $(late /dev/mapper/control "$D/crypttab") == yes ]] || { echo "a volume of LVM that is there is not mounted"; exit 1; }; fi
# the stack's own folder on such a disk: docker has started what ran when the power went, on folders it made. Stopped, nothing starts
out=$(sed -n '/^if gone=$(disk_gone "$STACK_DIR" above); then$/,/^fi$/p' kiwi-stack)
[[ -n $out ]] || { echo "the stack's own folder is not looked at"; exit 1; }
echo "$root" > "$D/table"
for at in "$D/real/data/stack:1" "$D/real:0"; do
    out2=$(PATH=$D/bin:$PATH KS_FSTAB=$D/fstab KS_MOUNTINFO=$D/table STACK_DIR=${at%:*} bash -c 'docker() { echo "docker $*" >&2; }; STACK_RUNTIME=docker STACK_SERVICES="kn-a kn-b"
        . "$KS_DISKS_SH"; wait_for_disks() { echo "waits for: $*"; }; set -- start; eval "$0"; echo "goes on"' "${out/>\/dev\/null 2>&1/}" 2>&1) || true
    want="goes on"
    [[ $at != *:1 ]] || want="docker stop kn-a kn-b
waits for: $D/real/data
kiwi-stack: the disk of $D/real/data (LABEL=data) is not mounted, and the stack lies on it: nothing starts"
    [[ $out2 == "$want" ]] || { echo "the stack's folder ${at%:*}:"; echo "$out2"; exit 1; }
done

# an apply with the stack's folder on such a disk ends before it writes a thing there; on a machine with its disk, or none, it goes on
for at in "$D/real/data/stack:ends" "$D/real:goes on"; do
    # shellcheck disable=SC2016
    out=$(PATH=$D/bin:$PATH KS_FSTAB=$D/fstab KS_MOUNTINFO=$D/table DD=${at%:*} bash -c 'set -euo pipefail; . ./lib.sh
        ks_content() { cat kiwi-stack; }; ks_die() { echo "$*"; echo ends; exit 0; }; ks_retire_docker() { echo "goes on"; exit 0; }
        KS_STACK_DIR=$DD KS_STACK_USER=root KS_STACK_ENV=/none KS_STACK_RUNTIME=podman; ks_stack_unpack' 2>&1) || true
    [[ ${out##*$'\n'} == "${at##*:}" ]] || { echo "an apply, the stack in ${at%:*}: $out"; exit 1; }
    [[ $at != *:ends || $out == "the disk of $D/real/data (LABEL=data) is not mounted, and the stack lies on it"* ]] || { echo "an apply says: $out"; exit 1; }
done

# the stack's folders: a data folder that root holds becomes the stack user's; one that is a link is left as it is (chown
# followed it, and a container that is root can put a link that is root's into a folder it may write)
D=$(mktemp -d); mkdir -p "$D/stack/app" "$D/stack/plain" "$D/stack/theirs" "$D/stack/cfg" "$D/elsewhere"; ln -s "$D/elsewhere" "$D/stack/app/data"
out=$(D=$D bash -s <<'EOF'
. ./lib.sh
stat() { [[ $3 == */theirs ]] && echo 999 || echo 0; }; chown() { echo "chown $*"; }; chmod() { echo "chmod $*"; }; install() { echo "install $*"; }
KS_STACK_DIRS=(app/data cfg new plain theirs "$D/elsewhere"); KS_STACK_FILES=(cfg/a.conf:0644)
ks_stack_folders "$D/stack" core
EOF
)
want="chown -h root:root stack/cfg
chmod go-w stack/cfg
install -d -m 0755 -o core -g core stack/new
chown -h core:core stack/plain"
[[ ${out//"$D/"/} == "$want" ]] || { echo "folders:"; diff <(echo "$want") <(echo "${out//"$D/"/}") || true; exit 1; }
rm -rf "$D"
# router advertisements: not set, a machine takes them as any machine does and nothing is loaded (a table from before
# goes); "none": it takes none; a router the network names, by its MAC address; a list without any MAC address: nothing
bash -c '
set -euo pipefail
. ./lib.sh
R=$(mktemp -d); KS_RA_FILE=$R/ra.nft KS_SYSTEMD_DIR=$R; : > "$R/log"
nft() { echo "nft $*" >> "$R/log"; [[ $1 != -s ]] || cat "$R/ra.nft"; }
ks_say() { echo "say: $*" >> "$R/log"; }; ks_warn() { :; }; ks_unit() { cat > "$R/$1"; }; ks_enable() { :; }; ks_disable() { :; }; ks_replace() { mv "$1" "$2"; }
ks_firewall_ra; KS_STACK_RA=(); ks_firewall_ra; KS_STACK_RA=(02:00:00:00:00:a nonsense); ks_firewall_ra
[[ ! -s $R/log && ! -e $R/ra.nft ]]                                # not set, empty, nothing that is a MAC address: nothing
KS_STACK_RA=(none); ks_firewall_ra
grep -q "^nft -f $R/ra.nft$" "$R/log" && grep -q "none taken on this machine" "$R/log" && [[ -e $R/kiwi-ra.service ]]
rm "$R/kiwi-ra.service"; : > "$R/log"; ks_firewall_ra; [[ -s $R/kiwi-ra.service ]]; ! grep -q "^nft -f\|^say" "$R/log"      # the same again: left alone
unset KS_STACK_RA; ks_firewall_ra
grep -q "^nft delete table inet kiwi_ra$" "$R/log" && [[ ! -e $R/ra.nft && ! -e $R/kiwi-ra.service ]]   # not set any more: gone
rm -rf "$R"
KS_STACK_RA=(none)
out=$(ks_ra_nft)
[[ $(grep -c "nd-router-advert" <<<"$out") == 1 ]] && grep -q "^    icmpv6 type nd-router-advert drop$" <<<"$out"
KS_STACK_RA=(02:00:00:00:00:AA bad 02:00:00:00:00:bb)
out=$(ks_ra_nft 2>/dev/null)
grep -q "^    icmpv6 type nd-router-advert ether saddr { 02:00:00:00:00:aa,02:00:00:00:00:bb } accept$" <<<"$out"
[[ $(tail -n 3 <<<"$out" | head -n 1) == "    icmpv6 type nd-router-advert drop" ]]
if grep -q "bad" <<<"$out"; then exit 1; fi
grep -q "ks_firewall_lan ks_firewall_ra ks_vlans" lib.sh
'
# the same rule on this kernel, with a router beside the machine that advertises itself (tests/ra-netns.sh),
# wherever a network namespace can be made
if command -v nft >/dev/null 2>&1 && command -v ip >/dev/null 2>&1 && command -v nsenter >/dev/null 2>&1; then
    if [[ $EUID == 0 ]] && unshare -n ip link set lo up 2>/dev/null; then unshare -n bash tests/ra-netns.sh
    elif unshare -rn ip link set lo up 2>/dev/null; then unshare -rn bash tests/ra-netns.sh
    elif sudo -n true 2>/dev/null; then sudo unshare -n bash tests/ra-netns.sh
    else echo "left out: tests/ra-netns.sh (no network namespace to be had here)"; fi
else
    echo "left out: tests/ra-netns.sh (no nft, ip or nsenter here)"
fi

# An apply on docker touches only what changed (ks_docker_up; with docker itself: tests/docker-only-changed.sh). A stand-in for
# docker keeps each container's ID and network; `up` makes anew what the case names. A master's names lead away before its
# VPN server goes, and only then
out=$(bash -c '. ./lib.sh; set +e; trap - ERR; d=$(mktemp -d); trap "rm -rf $d" EXIT
exec 9>&1; echo 7 > $d/workers; KS_STACK_RUNTIME=docker KS_STACK_DIR=$d KS_STACK_PREFIX=kn KS_PENDING=$d/etc/restart-pending KS_STACK_UNITS=() KS_STACK_QUADLETS=() KS_STACK_FILES=(docker-compose.yml:0644 web/f:0644 vpn/f:0644 kn-nginx/nginx.conf:0644)
KS_STACK_SERVICES=(kn-vpn-server kn-pihole kn-web kn-nginx) KS_STACK_LIVE=() KS_PULL_MISSING=(); mkdir -p $d/web $d/vpn $d/id $d/kn-nginx $d/etc
ks_say() { :; }; ks_warn() { echo "warn: $*"; }; ks_stack_leave() { echo "leave: $*"; }
systemctl() { [[ $* == *is-active* && ! -e $d/off ]]; }
docker() {
    local s=${!#}
    case "$1 $*" in
        *HostConfig.NetworkMode*) [[ $s != kn-pihole ]] && net=drill || net=container:$(cat $d/id/kn-vpn-server); echo "$(cat $d/id/$s) $net true" ;;
        *Mounts*) case $s in kn-web) echo $d/web/f ;; kn-vpn-server) echo $d/vpn ;; kn-nginx) echo $d/kn-nginx/nginx.conf ;; esac ;;
        *State.Running*) echo true ;;
        "exec "*worker*) cat $d/workers ;;       # (new ones after a reload)
        "exec "*) echo "$*" >&9; [[ $* != *reload || -e $d/deaf ]] || echo 8 > $d/workers ;;
        *config-hash*) echo "h1 i1 app:1" ;;
        "inspect "*Config.Image*) echo "i1 $s:1" ;;
        "compose "*) echo "$s ${HASH:-h1}" ;;
        "image "*) if [[ $s == "${NEWER:-}" ]]; then echo i2; else echo i1; fi ;;
        "restart "*) echo "restart: $s" >&2 ;;
    esac
}
printf "#!/bin/bash\n[[ ! -e $d/refuse ]] || exit 1\necho \"up\${KS_LEFT:+, left}\"\nfor s in \$(cat $d/anew 2>/dev/null); do echo \"\$(cat $d/id/\$s)+\" > $d/id/\$s; done\n" > $d/cli; chmod +x $d/cli
eval "$(declare -f ks_docker_up | sed "s|/usr/local/bin/kiwi-stack|$d/cli|")"
for s in "${KS_STACK_SERVICES[@]}"; do echo $s-1 > $d/id/$s; done
net="networks:\n  a: 1\n"; PI=1; compose() { printf "services:\n  x: $1\n  kn-pihole:\n    network_mode: \"service:kn-vpn-server\"\n    e: $PI\n$net" > $d/docker-compose.yml; }; compose 1; echo 1 > $d/web/f; echo 1 > $d/vpn/f; echo 1 > $d/kn-nginx/nginx.conf
apply() { echo "== $1"; ks_stack_remember; "${@:2}"; ks_stack_compare; ks_stack_note_pending; if ks_docker_runs && ks_docker_up && (( ! KS_DOCKER_WHOLE )); then echo "touched: ${KS_TOUCHED[*]:-none}"; else echo "the whole stack"; fi; }
web() { echo 2 > $d/web/f; }; vpn() { echo 2 > $d/vpn/f; }
apply "nothing" true
apply "a file of the web part" web
conf() { echo 2 > $d/t; ks_put $d/t $d/kn-nginx/nginx.conf 0644 "$(id -u):$(id -g)"; }
apply "the configuration of the proxy" conf
conf3() { echo 3 > $d/t; ks_put $d/t $d/kn-nginx/nginx.conf 0644 "$(id -u):$(id -g)"; }
touch $d/deaf; KS_PROXY_WAIT=1 apply "a configuration the running proxy does not take" conf3; rm $d/deaf
apply "a file of the VPN server" vpn
echo kn-vpn-server kn-pihole > $d/anew; HASH=h2 apply "a setting of the VPN server" compose 2
echo kn-pihole > $d/anew; PI=2; apply "a setting of the Pi-hole alone, which lives in the VPN server'"'"'s network" compose 2
NEWER=kn-pihole:1 apply "a newer image of the Pi-hole alone" true
echo "== the same setting, and the apply was cut off before its up"; ks_stack_remember; PI=3; compose 2; ks_stack_compare; ks_stack_note_pending; apply "the next one" true; rm $d/anew
touch $d/refuse; apply "compose fails" true; rm $d/refuse
held_files() { echo 3 > $d/web/f; }
KS_HOLD_RESTARTS=1 NEWER=kn-pihole:1 apply "a held image and a file" held_files
echo "waiting: $(paste -sd, "$KS_PENDING")"
KS_HOLD_RESTARTS=1 apply "still held" true
echo "waiting: $(paste -sd, "$KS_PENDING")"
apply "release" true
net="networks:\n  a: 2\n"; apply "a network" compose 2; apply "and the apply after one that was cut off there" true
rm $d/etc/whole-pending; touch $d/off; apply "a stack that does not run" true
' 2>&1)
[[ $out == "== nothing
up
touched: none
== a file of the web part
up
restart: kn-web
touched: kn-web
== the configuration of the proxy
up
exec kn-nginx nginx -t
exec kn-nginx nginx -s reload
touched: none
== a configuration the running proxy does not take
up
exec kn-nginx nginx -t
exec kn-nginx nginx -s reload
warn: kn-nginx did not reload its new configuration: restarting it
restart: kn-nginx
touched: kn-nginx
== a file of the VPN server
leave: kn-vpn-server
up, left
restart: kn-vpn-server
restart: kn-pihole
touched: kn-vpn-server kn-pihole
== a setting of the VPN server
leave: kn-vpn-server
up, left
touched: kn-vpn-server kn-pihole
== a setting of the Pi-hole alone, which lives in the VPN server's network
leave: kn-pihole
up, left
touched: kn-pihole
== a newer image of the Pi-hole alone
leave: kn-pihole
up, left
touched: kn-pihole
== the same setting, and the apply was cut off before its up
== the next one
leave: kn-pihole
up, left
touched: kn-pihole
== compose fails
warn: docker compose up did not end well: the whole stack stops and starts
the whole stack
== a held image and a file
up
touched: none
waiting: kn-pihole,kn-web
== still held
up
touched: none
waiting: kn-pihole,kn-web
== release
leave: kn-pihole
up, left
restart: kn-web
restart: kn-pihole
touched: kn-web kn-pihole
== a network
the whole stack
== and the apply after one that was cut off there
the whole stack
== a stack that does not run
the whole stack" ]] || { echo "an apply on docker:"; echo "$out"; exit 1; }

# `kiwi-stack stop` on podman names what needs others first: systemctl queues the units one by one, and a database that is
# stopping already waits for nobody (backlog 225)
D=$tmp/units-down; mkdir -p "$D/bin"
cat > "$D/bin/systemctl" <<'EOF'
#!/bin/bash
# (as systemd answers: a block for each unit, its lines in an order of their own)
[[ $* == "show -p Id -p After "* ]] || exit 1
[[ ! -e $0.dead ]] || exit 1
printf 'Id=kn-nginx.service\nAfter=network.target basic.target\n\nId=web.service\nAfter=app.service kn-nginx.service -.mount\n\n'
printf 'After=network.target\nId=db.service\n\nAfter=db.service network.target\nId=app.service\n'
EOF
chmod +x "$D/bin/systemctl"
down() { env PATH="$D/bin:$PATH" STACK_SERVICES="kn-nginx web db app alone" bash -euo pipefail -c "$(sed -n '/^units() {/p; /^units_down() {/,/^}/p' kiwi-stack)"'; units_down' | tr '\n' ' '; }
out=$(down)
before() { local a=${out%%"$1.service"*} b=${out%%"$2.service"*}; (( ${#a} < ${#b} )); }
before web app && before app db && before web kn-nginx && [[ $(wc -w <<< "$out") == 5 && $out == *"alone.service"* ]] || { echo "the order of a stop: $out"; exit 1; }
touch "$D/bin/systemctl.dead"; out=$(down)
[[ $(wc -w <<< "$out") == 5 ]] || { echo "a stop without systemd's answer: $out"; exit 1; }      # all of them all the same
grep -q 'units_down); .*systemctl stop "${u\[@\]}"' kiwi-stack || { echo "kiwi-stack stop does not go by the order"; exit 1; }

# the LAN's cache is gone in the middle of a pull: after three misses its open connections are closed, not before, never
# while it answers, never another machine's; and the watch ends with the update that started it (backlog 450)
D=$tmp/cache-watch; mkdir -p "$D/bin"
printf '[[registry.mirror]]\nlocation = "%s"\n' cache.yuzu.internal/docker.io ghcr.io/someone/mirror cache.yuzu.internal/quay.io > "$D/mirrors.conf"
cat > "$D/bin/getent" <<'EOF'
#!/bin/bash
echo "getent $2" >> "$W/log"; echo "192.168.9.9 STREAM $2"
EOF
cat > "$D/bin/timeout" <<'EOF'
#!/bin/bash
[[ $* == *"/dev/tcp/192.168.9.9/443"* ]] || exit 9
echo ask >> "$W/log"; n=$(grep -c ask "$W/log")
case $(cat "$W/how") in there) exit 0 ;; gone) exit 124 ;; now-and-then) (( n % 3 == 0 )) ;; esac
EOF
cat > "$D/bin/ss" <<'EOF'
#!/bin/bash
[[ $* == *"dst 192.168.9.9 dport = :443" ]] || exit 9
if [[ $1 == -K* ]]; then echo "close after $(grep -c ask "$W/log")" >> "$W/log"; touch "$W/closed"; elif [[ ! -e $W/closed ]]; then echo "0 0 192.168.9.2:5000 192.168.9.9:443"; fi
EOF
printf '#!/bin/bash\necho "says $*" >> "$W/log"\n' > "$D/bin/logger"
chmod +x "$D/bin/"*
watch() { # HOW   (an update of one second beside it; the watch must end by itself after it)
    rm -f "$D/log" "$D/closed"; echo "$1" > "$D/how"; sleep 1 & local up=$!
    W=$D PATH="$D/bin:$PATH" KS_MIRRORS_CONF=${2:-$D/mirrors.conf} KS_CACHE_WATCH=0.05 /usr/bin/timeout 20 bash ./kiwi-stack cache-watch "$up" || { echo "cache-watch $1: exit $?"; exit 1; }
    touch "$D/log"
}
watch gone
[[ $(grep -c "^close" "$D/log") == 1 && $(grep "^close" "$D/log") == "close after 3" && $(grep -c "^getent" "$D/log") == 1 ]] || { echo "a cache that is gone:"; sort "$D/log" | uniq -c; exit 1; }
grep -q "says -t kiwi-stack cache.yuzu.internal does not answer" "$D/log"
for how in there now-and-then; do
    watch "$how"
    if grep -q "^close" "$D/log" || [[ $(grep -c ask "$D/log") -lt 4 ]]; then echo "a cache that answers ($how):"; sort "$D/log" | uniq -c; exit 1; fi
done
grep -v cache. "$D/mirrors.conf" > "$D/none.conf"; watch gone "$D/none.conf"; watch gone "$D/not-there.conf"
[[ ! -s $D/log ]] || { echo "no cache on the LAN, and something was asked"; exit 1; }
[[ $(grep -c '( /usr/local/bin/kiwi-stack cache-watch $$ .*7>&- 8>&- & )' kiwi-stack lib.sh | paste -sd" ") == "kiwi-stack:1 lib.sh:1" ]] || { echo "an update or an apply does not start the watch"; exit 1; }

# is the cache on this machine's LAN now? Its name then leads to its LAN address and it is podman's first mirror; else neither,
# and every other mirror stays. Never over the VPN, never without the name's certificate (backlog 450)
D=$tmp/cache-near; mkdir -p "$D/bin"
cat > "$D/full.conf" <<'EOF'
# kiwi-server: the cache on this LAN first, then a copy elsewhere, the registry itself when none answers
# cache cache.yuzu.internal 192.168.9.7

[[registry]]
prefix = "docker.io"
location = "docker.io"

[[registry.mirror]]
location = "cache.yuzu.internal/docker.io"

[[registry.mirror]]
location = "ghcr.io/someone/mirror"

[[registry]]
prefix = "ghcr.io"
location = "ghcr.io"

[[registry.mirror]]
location = "cache.yuzu.internal/ghcr.io"
EOF
printf '127.0.0.1 localhost\n10.10.0.11 cache.yuzu.internal\n' > "$D/hosts.was"
cat > "$D/bin/ip" <<'EOF'
#!/bin/bash
case "$*" in
    "-4 route show default table main") echo "default via 192.168.9.1 dev eno1 proto dhcp" ;;
    "-4 -o route get 192.168.9."*) echo "${!#} dev eno1 src 192.168.9.2 uid 0" ;;
    "-4 -o route get 10.10.0.11") echo "10.10.0.11 dev kiwi-mesh-a src 10.10.0.8 uid 0" ;;
    "-4 -o route get 10.79.0.4") echo "local 10.79.0.4 dev lo src 10.79.0.4 uid 0" ;;
    *) exit 1 ;;
esac
EOF
cat > "$D/bin/curl" <<'EOF'
#!/bin/bash
echo "$*" >> "$W/log"
if [[ $* == *"https://cache.yuzu.internal/lan" ]]; then [[ -s $W/told ]] && cat "$W/told" || exit 7
elif [[ $* == *"--resolve cache.yuzu.internal:443:$(cat "$W/there") "*"https://cache.yuzu.internal/v2/" ]]; then printf 200; else printf 000; exit 60; fi
EOF
chmod +x "$D/bin/"*
near() { # TOLD THERE WANTED   (what it says of itself; where it really answers; the address wanted, or "")
    printf '%s' "$1" > "$D/told"; echo "${2:-nowhere}" > "$D/there"; : > "$D/log"
    W=$D PATH="$D/bin:$PATH" KS_MIRRORS_FULL=$D/full.conf KS_MIRRORS_CONF=$D/live.conf KS_HOSTS_FILE=$D/hosts KS_CACHE_NEAR=$D/state/near \
        bash ./kiwi-stack cache-near > "$D/said" 2>&1 || { echo "cache-near ($*): exit $?"; cat "$D/said"; exit 1; }
    local first; first=$(awk '$2 == "cache.yuzu.internal" { print $1; exit }' "$D/hosts")
    [[ $first == "${3:-10.10.0.11}" && $(grep -c cache.yuzu.internal/ "$D/live.conf") == $([[ -n $3 ]] && echo 2 || echo 0) && $(grep -c 'ghcr.io/someone/mirror' "$D/live.conf") == 1 \
        && $(grep -c '^\[\[registry\]\]$' "$D/live.conf") == 2 && $(grep -c '^\[\[registry.mirror\]\]$' "$D/live.conf") == $([[ -n $3 ]] && echo 3 || echo 1) ]] \
        || { echo "cache-near ($*):"; cat "$D/hosts" "$D/live.conf" "$D/said"; exit 1; }
    [[ $(tail -n 2 "$D/hosts") == "$(cat "$D/hosts.was")" ]] || { echo "cache-near ($*) changed other lines:"; cat "$D/hosts"; exit 1; }
}
cp "$D/hosts.was" "$D/hosts"
near "" "" ""                                   # the first look of a machine, and no cache there (mango, 25 Dec 2026)
[[ $(cat "$D/state/near") == "cache.yuzu.internal  away" && $(cat "$D/said") == "the cache on this LAN: cache.yuzu.internal is not there" ]] || { cat "$D/state/near" "$D/said"; exit 1; }
near "" "" ""
near "" 192.168.9.7 192.168.9.7                 # (before the VPN is there: where kiwi-server saw it last)
near "192.168.9.20" 192.168.9.20 192.168.9.20   # it has another address by now, and says so
near "" 192.168.9.20 192.168.9.20               # the VPN is away: where it answered last
near "192.168.9.20" "" ""                       # it is off: its name and its mirrors go, the others stay
[[ $(cat "$D/state/near") == "cache.yuzu.internal 192.168.9.20 away" && $(cat "$D/said") == "the cache on this LAN: cache.yuzu.internal is not there" ]] || { cat "$D/state/near" "$D/said"; exit 1; }
near "10.10.0.11" 10.10.0.11 ""                 # that way is the VPN
near "93.184.216.34" 93.184.216.34 ""; near "x;y" "" ""         # no address of a LAN, no address at all
if grep -q -- "--resolve [^ ]*:443:\(10.10\|93\|x\)" "$D/log"; then echo "asked an address outside the LAN"; exit 1; fi
near "10.79.0.4" 10.79.0.4 10.79.0.4            # the cache's own machine
[[ $(cat "$D/said") == "the cache on this LAN: cache.yuzu.internal at 10.79.0.4" ]] || { cat "$D/said"; exit 1; }
rm "$D/full.conf"; W=$D PATH="$D/bin:$PATH" KS_MIRRORS_FULL=$D/full.conf KS_MIRRORS_CONF=$D/none/live.conf KS_HOSTS_FILE=$D/hosts KS_CACHE_NEAR=$D/state/near bash ./kiwi-stack cache-near
[[ $(cat "$D/hosts") == "$(cat "$D/hosts.was")" && ! -e $D/none && ! -s $D/state/near ]] || { echo "no cache in the settings any more: its name stays"; cat "$D/hosts"; exit 1; }

# apt's proxy named by the cache's name: at the address the last look found, direct when it was away or does not answer
D=$tmp/cache-apt; mkdir -p "$D"
bash -euo pipefail -c '. ./lib.sh; ks_is_debian() { :; }; ks_say() { :; }
    ks_write() { if [[ $1 == */kiwi-apt-proxy ]]; then cat > "'"$D"'/detect"; else cat > /dev/null; fi; }
    KS_ROLE_APT_PROXY=http://cache.yuzu.internal:3142 ks_apt_proxy; mv "'"$D"'/detect" "'"$D"'/named"
    KS_ROLE_APT_PROXY=http://192.168.9.7:3142 ks_apt_proxy'
sed -i "s|/var/lib/kiwi-stack/cache-near|$D/near|" "$D/named"
mkdir -p "$D/bin"; printf '#!/bin/bash\n[[ $* == *"/dev/tcp/$(cat %s)/3142"* ]]\n' "$D/there" > "$D/bin/timeout"; chmod +x "$D/bin/timeout"
says() { PATH="$D/bin:$PATH" sh "$D/$1" "${2:-http://deb.debian.org/debian}"; }
echo "cache.yuzu.internal 192.168.9.7 near" > "$D/near"; echo 192.168.9.7 > "$D/there"
[[ $(says named) == "http://192.168.9.7:3142" && $(says detect) == "http://192.168.9.7:3142" && $(says named http://vendor.example/x) == DIRECT ]] || { echo "apt's proxy:"; cat "$D/named"; says named; exit 1; }
echo 192.168.9.8 > "$D/there"; [[ $(says named) == DIRECT && $(says detect) == DIRECT ]]
echo 192.168.9.7 > "$D/there"; echo "cache.yuzu.internal 192.168.9.7 away" > "$D/near"; [[ $(says named) == DIRECT ]]
rm "$D/near"; [[ $(says named) == DIRECT ]]

# a program whose output goes into `grep -q` is cut off at its next write once the first match is found, and under pipefail
# what was found counts as not found (kiwi-modules' backup.sh: 13 of 12000 tries on a busy core). ip writes address by address
grep -nE '(^|[^|])\| *grep +-[a-zA-Z]*q' lib.sh kiwi-stack | grep -vE '^[a-z.-]+:[0-9]+: *#' && { echo "a pipe into grep -q: grep ... >/dev/null reads to the end"; exit 1; }
mkdir -p "$tmp/slow"; printf '#!/bin/sh\necho "2: eth0    inet 192.168.9.7/24 scope global eth0"; sleep 0.3; echo "2: eth0    inet 192.168.9.8/24 scope global secondary eth0"\n' > "$tmp/slow/ip"; chmod +x "$tmp/slow/ip"
mine=$(grep -oE 'mine\(\) \{ .* \}' kiwi-stack); [[ -n $mine ]]
PATH="$tmp/slow:$PATH" bash -c 'set -euo pipefail; ifc=eth0 ip=192.168.9.7; '"$mine"'; mine' || { echo "an address that is there first of two counted as not there"; exit 1; }

if [[ -s $tmp/unexpected ]]; then echo "missing stand-in:"; sort -u "$tmp/unexpected"; exit 1; fi
echo "kiwi-stack checks: ok"
