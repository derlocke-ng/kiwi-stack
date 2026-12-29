#!/bin/bash
# An apply on docker, with docker itself: which containers it makes anew, restarts, or leaves as they run. tests/check.sh
# has the same with a stand-in; this shows that docker and compose answer as the code reads them:
#   - `compose up` makes a container anew for another setting or image, and with it what lives in its network;
#   - it does not see that a mounted file changed, and leaves a network whose subnet changed as it is;
#   - a container that restarts leaves those in its network without one until they restart too.
#
#   tests/docker-only-changed.sh     as root on a machine with docker and its compose plugin and without kiwi-stack (a
#                                    throwaway VM). It needs the image alpine:3.25 there.
# It writes the files, compares them and brings the stack up with lib.sh's functions; systemctl and the command kiwi-stack
# are stand-ins (its `up` is the one compose line). Not part of tests/check.sh. Ends with 1 when something is not as it says.
# shellcheck disable=SC2034,SC1091,SC2154
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
[[ ! -e /usr/local/bin/kiwi-stack ]] || { echo "this machine has a kiwi-stack: not here"; exit 2; }
docker compose version >/dev/null 2>&1 && docker image inspect alpine:3.25 >/dev/null 2>&1 || { echo "needs docker, its compose plugin and alpine:3.25"; exit 2; }
# Compose would take down an earlier project of the same name, and a tag would replace somebody else's image.
export COMPOSE_PROJECT_NAME=drill
used=$(docker ps -a --format '{{.Names}} {{.Label "com.docker.compose.project"}}' && docker image ls --format '{{.Repository}}:{{.Tag}}' && docker network ls --format '{{.Name}}') || exit 2
if grep -Eq '^kn-(net|in|web|app|lease) | drill$|^drill-app:[12]$|^drill_drill$' <<<"$used"; then echo "the names of this test are in use: not here"; exit 2; fi
work=$(mktemp -d) || exit 2
trap 'docker compose --file "$work/s/docker-compose.yml" down -t 1 >/dev/null 2>&1; docker image rm drill-app:1 drill-app:2 >/dev/null 2>&1; rm -rf "$work"' EXIT
. "$here/lib.sh"
set +e; trap - ERR
KS_STACK_RUNTIME=docker KS_STACK_DIR=$work/s KS_STACK_PREFIX=kn KS_PENDING=$work/etc/restart-pending KS_STACK_UNITS=() KS_STACK_QUADLETS=()
KS_STACK_SERVICES=(kn-net kn-in kn-web kn-app) KS_STACK_LEASED=() KS_STACK_FILES=(docker-compose.yml:0644 kn-net/f:0644 kn-web/f:0644) KS_STACK_LIVE=() KS_PULL_MISSING=()
mkdir -p "$KS_STACK_DIR"/kn-net "$KS_STACK_DIR"/kn-web "$KS_STACK_DIR"/kiwi/backup; echo 1 > "$KS_STACK_DIR/kn-net/g"
/usr/local/bin/kiwi-stack() { [[ ! -e $work/refuse ]] && docker compose --file "$KS_STACK_DIR/docker-compose.yml" up --detach --remove-orphans >/dev/null 2>&1; }
systemctl() { case "$*" in *is-active*) return 0 ;; esac; }
docker tag alpine:3.25 drill-app:1
V=1 I=1 NET=172.31.8 W=1 N=1 A=1 APP=drill-app:1 bundle=''
files() {
    printf 'web %s\n' "$W" > "$work/new"; mv "$work/new" "$KS_STACK_DIR/kn-web/f"      # a new file under the name, as an apply writes it
    printf 'net %s\n' "$N" > "$work/new"; mv "$work/new" "$KS_STACK_DIR/kn-net/f"
    if [[ -n $bundle ]]; then ks_content stack/docker-compose.yml > "$KS_STACK_DIR/docker-compose.yml"; else compose > "$KS_STACK_DIR/docker-compose.yml"; fi
}
service() {     # NAME IMAGE NETWORK-LINE [MORE LINES]: its part of the file, as kiwi-modules writes it
    printf '  %s:\n    image: "%s"\n    container_name: %s\n    init: true\n    command: [sleep, "9999"]\n    %s\n' "$1" "$2" "$1" "$3"
    (( $# < 4 )) || printf '    %s\n' "${@:4}"
}
compose() {
    printf 'name: drill\nservices:\n'
    service kn-net alpine:3.25 'networks: [drill]' "environment: {V: \"$V\"}" 'volumes: ["./kn-net/f:/f:ro"]'
    service kn-in alpine:3.25 'network_mode: "service:kn-net"' 'depends_on: [kn-net]' "environment: {I: \"$I\"}"
    service kn-web alpine:3.25 'networks: [drill]' 'volumes: ["./kn-web/f:/f:ro"]'
    service kn-app "$APP" 'networks: [drill]' "environment: {A: \"$A\"}" 'volumes: ["./kn-net/g:/g:ro"]'
    service kn-lease alpine:3.25 'networks: [drill]' "environment: {L: \"${L:-1}\"}" 'profiles: [kiwi-leased]'
    printf 'networks:\n  drill:\n    ipam: {config: [{subnet: %s.0/24}]}\n' "$NET"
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
    if ks_docker_runs && ks_docker_up && (( ! KS_DOCKER_WHOLE )); then how=changed
    else docker compose --file "$KS_STACK_DIR/docker-compose.yml" down -t 1 >/dev/null 2>&1; /usr/local/bin/kiwi-stack up; rm -f "$KS_PENDING" "$(ks_pending_whole)"; how=whole; fi
}
files; /usr/local/bin/kiwi-stack up || { echo "the stack did not start"; exit 2; }
apply; want "nothing changed"
W=2; apply; want "a file kn-web mounts" kn-web
N=2; apply; want "a file kn-net mounts, kn-in lives in its network" kn-net kn-in
V=2; apply; want "a setting of kn-net" kn-net kn-in
I=2; apply; want "a setting of kn-in alone, in kn-net's network" kn-in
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

# an app that waits for its backup: its new version has another image and another setting, and its backup fails. What an
# earlier apply left due of it stays noted; the rest of the apply goes on. Once the backup works it gets all of it
KS_STACK_ENV=$work/etc/stack.env KS_WAITING=$work/etc/backup-waits KS_WENT_BACK=$work/none KS_SYSTEMD_DIR=$work/units KS_STACK_MODULES=(app) KS_STACK_AUTO_UPDATE=registry
backup() { printf '#!/bin/bash\nSERVICES[app]="kn-app"\necho "$1"; exit %s\n' "$1" > "$KS_STACK_DIR/kiwi/backup.sh"; chmod +x "$KS_STACK_DIR/kiwi/backup.sh"; }
offer() {       # what an apply brings: the bundle, and the backup before it
    KS_KEPT=() KS_KEPT_DUE=() KS_ASKED=() KS_WAITS=() KS_STACK_APPS=('app|kn-app||') KS_STACK_IMAGES=(alpine:3.25 "$APP") bundle=1
    KS_FILES[stack/docker-compose.yml]=$(compose | base64 -w0); KS_FILES[stack/kiwi/backup.sh]=$(base64 -w0 < "$KS_STACK_DIR/kiwi/backup.sh")
    ks_stack_backup_first
}
touch "$KS_STACK_DIR/kiwi/backup/last-success"; docker tag alpine:3.25 drill-app:2
mkdir -p "${KS_PENDING%/*}"; echo kn-app > "$KS_PENDING"; backup 1; APP=drill-app:2 A=2 W=6; offer
[[ ${KS_KEPT[*]} == kn-app ]] || { echo "WRONG: waits: ${KS_KEPT[*]:-none}"; bad=1; }
apply; want "an app that waits for its backup, with a new version and a restart it owes; and a file of kn-web" kn-web
[[ $how == changed && $(docker inspect -f '{{.Config.Image}}' kn-app) == drill-app:1 && $(cat "$KS_PENDING") == kn-app ]] && echo "ok: it runs its version, and its restart stays noted" || { echo "WRONG: $how, $(docker inspect -f '{{.Config.Image}}' kn-app), noted: $(cat "$KS_PENDING" 2>/dev/null)"; bad=1; }
backup 0; offer; apply; want "its backup works: it gets its new version" kn-app
[[ $(docker inspect -f '{{.Config.Image}}' kn-app) == drill-app:2 && ! -e $KS_PENDING ]] && echo "ok: the new version, nothing noted" || { echo "WRONG: not its new version, or still noted"; bad=1; }
bundle=''
touch "$work/refuse"; W=5; was=$(now); write; ks_docker_up; if (( ! KS_DOCKER_WHOLE )); then echo "WRONG: compose up failed and nobody said so"; bad=1; else echo "ok: compose up failed: the whole stack starts"; fi
(( ! bad )) && echo "docker-only-changed: passed"
exit "$bad"
