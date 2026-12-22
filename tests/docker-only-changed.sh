#!/bin/bash
# An apply on docker, with docker itself: which containers it makes anew, restarts, or leaves as they run. tests/check.sh
# has the same with a stand-in; this shows that docker and compose answer as the code reads them:
#   - `compose up` makes a container anew for another setting or image, and with it what lives in its network;
#   - it does not see that a mounted file changed, and leaves a network whose subnet changed as it is;
#   - a container that restarts leaves those in its network without one until they restart too.
#
#   tests/docker-only-changed.sh     as root on a machine with docker and its compose plugin and without kiwi-stack (a
#                                    throwaway VM or container). It needs the image alpine:3.25 there.
# It writes the files, compares them and brings the stack up with lib.sh's functions; systemctl and the command kiwi-stack
# are stand-ins (its `up` is the one compose line). Not part of tests/check.sh. Ends with 1 when something is not as it says.
# shellcheck disable=SC2034,SC1091
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
[[ ! -e /usr/local/bin/kiwi-stack ]] || { echo "this machine has a kiwi-stack: not here"; exit 2; }
docker compose version >/dev/null 2>&1 && docker image inspect alpine:3.25 >/dev/null 2>&1 || { echo "needs docker, its compose plugin and alpine:3.25"; exit 2; }
work=$(mktemp -d)
trap 'docker compose --file "$work/s/docker-compose.yml" down -t 1 >/dev/null 2>&1; docker image rm drill-app:1 >/dev/null 2>&1; rm -rf "$work" /usr/local/bin/kiwi-stack' EXIT
. "$here/lib.sh"
set +e; trap - ERR
KS_STACK_RUNTIME=docker KS_STACK_DIR=$work/s KS_STACK_PREFIX=kn KS_PENDING=$work/etc/restart-pending KS_STACK_UNITS=() KS_STACK_QUADLETS=()
KS_STACK_SERVICES=(kn-net kn-in kn-web kn-app) KS_STACK_LEASED=() KS_STACK_FILES=(docker-compose.yml:0644 kn-net/f:0644 kn-web/f:0644) KS_STACK_LIVE=() KS_PULL_MISSING=()
mkdir -p "$KS_STACK_DIR"/kn-net "$KS_STACK_DIR"/kn-web
printf '#!/bin/bash\n[[ ! -e %s/refuse ]] || exit 1\nexec docker compose --file %s/docker-compose.yml up --detach --remove-orphans >/dev/null 2>&1\n' "$work" "$KS_STACK_DIR" > /usr/local/bin/kiwi-stack
chmod +x /usr/local/bin/kiwi-stack
systemctl() { case "$*" in *is-active*) return 0 ;; esac; }
docker tag alpine:3.25 drill-app:1
V=1 NET=172.31.8 W=1 N=1
files() {
    printf 'web %s\n' "$W" > "$work/new"; mv "$work/new" "$KS_STACK_DIR/kn-web/f"      # a new file under the name, as an apply writes it
    printf 'net %s\n' "$N" > "$work/new"; mv "$work/new" "$KS_STACK_DIR/kn-net/f"
    cat > "$KS_STACK_DIR/docker-compose.yml" <<Y
name: drill
services:
  kn-net: {container_name: kn-net, image: "alpine:3.25", init: true, command: [sleep, "9999"], environment: {V: "$V"}, volumes: ["./kn-net/f:/f:ro"], networks: [drill]}
  kn-in: {container_name: kn-in, image: "alpine:3.25", init: true, command: [sleep, "9999"], network_mode: "service:kn-net", depends_on: [kn-net]}
  kn-web: {container_name: kn-web, image: "alpine:3.25", init: true, command: [sleep, "9999"], volumes: ["./kn-web/f:/f:ro"], networks: [drill]}
  kn-app: {container_name: kn-app, image: "drill-app:1", init: true, command: [sleep, "9999"], networks: [drill]}
  kn-lease: {container_name: kn-lease, image: "alpine:3.25", init: true, command: [sleep, "9999"], environment: {L: "${L:-1}"}, networks: [drill], profiles: [kiwi-leased]}
networks:
  drill: {ipam: {config: [{subnet: $NET.0/24}]}}
Y
}
now() { for s in "${KS_STACK_SERVICES[@]}"; do echo "$s $(docker inspect -f '{{.Id}} {{.State.StartedAt}}' "$s" 2>/dev/null)"; done; }
bad=0
want() { # WHAT SERVICES...: these have another container or start time than before, and no other has
    local what=$1 got; shift
    got=$(diff <(echo "$was") <(now) | sed -n 's/^> \([^ ]*\) .*/\1/p' | paste -sd' ')
    if [[ $got == "$*" ]]; then echo "ok: $what: ${got:-none}"; else echo "WRONG: $what: ${got:-none}, not ${*:-none}"; bad=1; fi
    docker exec kn-in ip -4 -o addr show eth0 2>/dev/null | grep -qF " $NET." || { echo "WRONG: $what: kn-in has no network"; bad=1; }
    [[ "$(docker exec kn-web cat /f) $(docker exec kn-net cat /f)" == "web $W net $N" ]] || { echo "WRONG: $what: a container reads the file of before"; bad=1; }
}
write() { ks_stack_remember; files; ks_stack_compare; ks_stack_note_pending; }
apply() {   # what ks_stack_apply does with a docker stack
    was=$(now); write
    if ks_docker_runs && ks_docker_up; then how=changed
    else docker compose --file "$KS_STACK_DIR/docker-compose.yml" down -t 1 >/dev/null 2>&1; /usr/local/bin/kiwi-stack up; rm -f "$KS_PENDING" "$(ks_pending_whole)"; how=whole; fi
}
files; /usr/local/bin/kiwi-stack up || { echo "the stack did not start"; exit 2; }
apply; want "nothing changed"
W=2; apply; want "a file kn-web mounts" kn-web
N=2; apply; want "a file kn-net mounts, kn-in lives in its network" kn-net kn-in
V=2; apply; want "a setting of kn-net" kn-net kn-in
W=3 V=3; apply; want "a file and a setting, of two" kn-net kn-in kn-web
c=$(docker create alpine:3.25); docker commit -c 'LABEL drill=2' "$c" drill-app:1 >/dev/null; docker rm "$c" >/dev/null
apply; want "a newer image under kn-app's name" kn-app
W=4; was=$(now); write; keep=$was; apply; was=$keep; want "a file of kn-web, the apply that wrote it was cut off" kn-web
anew() { local s l=''; for s in "${KS_STACK_SERVICES[@]}"; do [[ $s == kn-in ]] || ! ks_docker_made_anew "$s" || l+="$s "; done; echo "${l:-none}"; }
said=$(anew); V=4; files; said+="/ $(anew)"      # (asked before a master's VPN server goes; one in another's network is not asked for)
[[ $said == "none/ kn-net " ]] && echo "ok: known before compose does it: kn-net" || { echo "WRONG: made anew, as said before: $said"; bad=1; }
NET=172.31.9; apply; want "the network's subnet" kn-net kn-in kn-web kn-app; [[ $how == whole ]] || { echo "WRONG: not a start of the whole stack"; bad=1; }
apply; want "nothing changed after it"
C() { docker compose --file "$KS_STACK_DIR/docker-compose.yml" --profile kiwi-leased "$@" >/dev/null 2>&1; }
C up --detach kn-lease; KS_STACK_SERVICES+=(kn-lease) KS_STACK_LEASED=(kn-lease)
apply; want "a part that runs by its permission, nothing changed"; [[ -z ${KS_TOUCHED[*]} ]] || { echo "WRONG: named: ${KS_TOUCHED[*]}"; bad=1; }
L=2; apply; want "its setting: compose up leaves it"; [[ ${KS_TOUCHED[*]} == kn-lease ]] && echo "ok: it is named for ks_stack_leased" || { echo "WRONG: named: ${KS_TOUCHED[*]:-none}"; bad=1; }
C rm -sf kn-lease; KS_STACK_SERVICES=(kn-net kn-in kn-web kn-app) KS_STACK_LEASED=()
touch "$work/refuse"; W=5; was=$(now); write; if ks_docker_up; then echo "WRONG: compose up failed and nobody said so"; bad=1; else echo "ok: compose up failed: the whole stack starts"; fi
(( ! bad )) && echo "docker-only-changed: passed"
exit "$bad"
