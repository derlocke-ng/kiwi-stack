#!/bin/bash
# Run tests/bridge-ipv6.sh docker or tests/bridge-ipv6.sh podman as root on a disposable
# systemd VM with the Compose plugin or Quadlet and docker.io/library/alpine:3.25.
# KS_BRIDGE_IMAGE may select another local image with sleep and ip.
# Booting with ipv6.disable=1 runs just the fallback test with the real kernel setting.
# Start each runtime on a fresh VM where the kernel learns the default route by RA.
# The router should advertise at least every ten minutes. The test waits for a renewal.
# Use a console independent of the stack. The runtime can change the VM's forwarding settings.
# The stack service is a stand-in. The network, container and generated Podman units are real.
# shellcheck disable=SC2034,SC1090,SC2154
set -euo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
rt=${1:-}
fail() { echo "$*" >&2; exit 1; }
[[ $EUID == 0 && ! -e /etc/kiwi-server/stack.env && ! -e /usr/local/bin/kiwi-stack ]] ||
    fail "Run this as root on a disposable VM without kiwi-stack."
[[ $rt == docker || $rt == podman ]] || fail "Pass docker or podman as the first argument."
# Check an actual router and address. Never toggle forwarding or add a default route for the test.
ipv6=0
if [[ -d /proc/sys/net/ipv6 && ( ! -r /sys/module/ipv6/parameters/disable || $(< /sys/module/ipv6/parameters/disable) != 1 ) ]]; then
    ipv6=1
    lan=$(ip -6 route show default proto ra | awk '/ expires / && !found {for(i=1;i<NF;i++) if($i=="dev"){print $(i+1); found=1}}')
    conf=/proc/sys/net/ipv6/conf
    [[ -n $lan && $(<"$conf/$lan/accept_ra") == 1 && $(<"$conf/$lan/forwarding") == 0 ]] ||
        fail "This test needs an advertised default route with accept_ra=1 and forwarding off."
    address=$(ip -6 -o address show dev "$lan" scope global dynamic | awk 'NR==1 {print $4}')
    [[ -n $address ]] || fail "This test needs a dynamic global IPv6 address on $lan."
fi
expiry() {
    local route
    route=$(ip -6 route show default dev "$lan" proto ra)
    [[ $route =~ expires[[:space:]]+([0-9]+)sec ]] || fail "The host lost its advertised default route on $lan."
    echo $((SECONDS + BASH_REMATCH[1]))
}
renewed() {
    local was now
    [[ $(<"$conf/$lan/accept_ra") == 2 && $(<"$conf/$lan/forwarding") == 1 ]] ||
        fail "The runtime did not enable IPv6 forwarding with router advertisements still accepted on $lan."
    was=$(expiry)
    echo "Waiting for the router to renew the host's route on $lan."
    local until=$((SECONDS + 660))
    while (( SECONDS < until )); do
        sleep 3
        now=$(expiry)
        if (( now > was + 1 )); then
            ip -6 -o address show dev "$lan" scope global | grep -F " $address " || fail "The host lost $address."
            echo "The host kept its IPv6 address and renewed its default route while forwarding."
            return
        fi
    done
    fail "The host's default route did not renew."
}
unset CONTAINER_HOST CONTAINER_CONNECTION DOCKER_CONTEXT DOCKER_HOST
if [[ $rt == docker ]]; then
    export DOCKER_HOST=unix:///var/run/docker.sock
    docker compose version
fi
img=${KS_BRIDGE_IMAGE:-docker.io/library/alpine:3.25}
"$rt" image inspect "$img" >/dev/null || fail "The VM needs $img."
work=$(mktemp -d /run/ks6.XXXXXXXX)
trap 'rm -rf "$work"' EXIT
id=${work##*.}
net=ks6${id,,}
app=$net-app
export COMPOSE_PROJECT_NAME=$net
used=$("$rt" ps -a --format '{{.Names}}' && "$rt" network ls --format '{{.Name}}')
[[ $used != *"$net"* && ! -e /run/containers/systemd/$net ]] || fail "The test names are in use."
quad=$work/units
if [[ $rt == podman ]]; then
    quad=/run/containers/systemd/$net
    mkdir -p /run/containers/systemd
    mkdir "$quad"
fi
mkdir -p "$work/bundle/quadlets" "$work/stack"
: > "$work/stack/docker-compose.yml"
# Keep the drill's settings and installed quadlets separate from any other units.
sed -e "s|/etc/containers/systemd|$quad|g" -e "s|/etc/kiwi-server|$work/etc|g" \
    -e "s|systemctl stop kiwi-stack.target|systemctl stop $app.service|g" \
    -e "s|/run/kiwi-stack|$work/run|g" -e 's|/usr/local/bin/kiwi-stack|drill_cli|g' "$here/lib.sh" > "$work/lib.sh"
. "$work/lib.sh"
KS_RA_SYSCTL_DIR=$work/sysctl.d
KS_BUNDLE_DIR=$work/bundle KS_STACK_DIR=$work/stack KS_STACK_RUNTIME=$rt KS_STACK_SELF=$here/kiwi-stack
KS_STACK_PREFIX=$net KS_STACK_USER=root KS_VERSION=1 KS_STACK_MODULES=(app) KS_STACK_SERVICES=("$app")
KS_STACK_FILES=(docker-compose.yml:0600) KS_STACK_QUADLETS=() KS_STACK_DIRS=() KS_STACK_UNITS=()
KS_STACK_IMAGES=("$img") KS_STACK_VPN_CONTAINER='' KS_STACK_MESH_SUBNET='' KS_STACK_MESH_VIA=''
KS_STACK_LEASED=() KS_STACK_READY=()
if [[ $rt == podman ]]; then KS_STACK_FILES=(); KS_STACK_QUADLETS=("$net.network" "$app.container"); fi
compose() { docker compose --ansi never --file "$KS_STACK_DIR/docker-compose.yml" "$@"; }
cleanup() {
    set +e
    if [[ $rt == docker ]]; then
        if [[ -f $KS_STACK_DIR/docker-compose.yml ]]; then compose down -t 1; fi
    else
        command systemctl stop "$app.service" "$net-network.service"
        podman network rm "$net"
        rm -rf "$quad"
        command systemctl daemon-reload
    fi
    rm -rf "$work"
}
trap cleanup EXIT
drill_cli() {
    [[ $1 == up ]] || return 0
    if [[ $rt == docker ]]; then compose up --detach
    else command systemctl start "$app.service"; fi
}
systemctl() {
    case "$*" in
        "-q is-active kiwi-stack.service") [[ -e $work/active ]] ;;
        "stop kiwi-stack.service")
            if [[ $rt == docker ]]; then compose down -t 1; else command systemctl stop "$app.service"; fi
            rm -f "$work/active" ;;
        "restart kiwi-stack.service"|"start kiwi-stack.service")
            if [[ -e $work/active ]]; then systemctl stop kiwi-stack.service; fi
            drill_cli up && touch "$work/active" ;;
        *) command systemctl "$@" ;;
    esac
}
for step in ks_stack_hosts ks_stack_firewall ks_retire_docker ks_resolved_restore ks_stack_old_images ks_stack_preflight ks_stack_backup_first; do
    eval "$step() { :; }"
done
render() {
    cat > "$work/bundle/docker-compose.yml" <<YML
services:
  $app:
    container_name: $app
    image: $img
    command: [sleep, "9999"]
    stop_grace_period: 1s
    networks:
      local:
        ipv4_address: 172.31.96.2
networks:
  local:
    name: $net
    driver: bridge
    driver_opts:
      com.docker.network.enable_ipv6: "$1"
    ipam:
      config:
        - subnet: 172.31.96.0/24
          gateway: 172.31.96.1
YML
    printf '[Network]\nNetworkName=%s\nSubnet=172.31.96.0/24\nGateway=172.31.96.1\n' "$net" > "$work/bundle/quadlets/$net.network"
    printf '[Container]\nContainerName=%s\nImage=%s\nExec=sleep 9999\nStopTimeout=1\nNetwork=%s.network\nIP=172.31.96.2\n' \
        "$app" "$img" "$net" > "$work/bundle/quadlets/$app.container"
    if [[ $1 == true ]]; then
        sed -i '/^    driver: bridge/a\    enable_ipv6: true
            /^        ipv4_address:/a\        ipv6_address: fd54:96::2' "$work/bundle/docker-compose.yml"
        printf '        - subnet: fd54:96::/64\n          gateway: fd54:96::1\n' >> "$work/bundle/docker-compose.yml"
        printf 'IPv6=true\nSubnet=fd54:96::/64\nGateway=fd54:96::1\n' >> "$work/bundle/quadlets/$net.network"
        echo 'IP6=fd54:96::2' >> "$work/bundle/quadlets/$app.container"
    fi
}
now() {
    local field=Id
    [[ $rt != podman ]] || field=ID
    "$rt" network inspect --format "{{.$field}}" "$net"
    "$rt" container inspect --format '{{.Id}} {{.State.StartedAt}}' "$app"
}
check() {
    local field=EnableIPv6
    [[ $rt != podman ]] || field=IPv6Enabled
    [[ $("$rt" network inspect --format "{{.$field}}" "$net") == "$1" ]] || fail "The bridge has the wrong address family."
    "$rt" exec "$app" ip -4 addr show | grep -F '172.31.96.2/' || fail "The container lost its IPv4 address."
    if [[ $1 == true ]]; then
        "$rt" exec "$app" ip -6 addr show | grep -F 'fd54:96::2/' || fail "The container has no fixed IPv6 address."
    fi
}
apply() ( ks_stack_parts )
if (( ! ipv6 )); then
    render true
    before=$(sha256sum "$work/bundle/docker-compose.yml" "$work/bundle/quadlets/"*)
    apply
    check false
    after_apply=$(now)
    apply
    [[ $(now) == "$after_apply" ]] || fail "An unchanged apply restarted the IPv4 stack."
    [[ $(sha256sum "$work/bundle/docker-compose.yml" "$work/bundle/quadlets/"*) == "$before" ]] || fail "The bundle changed."
    echo "The IPv4 fallback passed on $rt with IPv6 disabled in the kernel."
    exit 0
fi
render false
apply
check false
for dual in true false; do
    was=$(now)
    render "$dual"
    # Simulate an interrupted upgrade. The installed files already request IPv6 but the live bridge lacks it.
    if [[ $dual == true ]]; then
        cp "$work/bundle/docker-compose.yml" "$KS_STACK_DIR/"
        if [[ $rt == podman ]]; then cp "$work/bundle/quadlets/$net.network" "$quad/"; fi
    fi
    apply
    check "$dual"
    if [[ $dual == true ]]; then renewed; fi
    after_apply=$(now)
    [[ ${was%%$'\n'*} != "${after_apply%%$'\n'*}" && ${was#*$'\n'} != "${after_apply#*$'\n'}" ]] || fail "The bridge and container must both change."
    apply
    [[ $(now) == "$after_apply" ]] || fail "An unchanged apply replaced the bridge or restarted the container."
done
# Only the kernel capability probe sees a missing IPv6 stack. Never disable IPv6 on the VM.
render true
before=$(sha256sum "$work/bundle/docker-compose.yml" "$work/bundle/quadlets/"*)
KS_IPV6_SETTINGS=$work/missing apply
check false
[[ $(now) == "$after_apply" ]] || fail "The IPv4 fallback restarted a working stack."
[[ $(sha256sum "$work/bundle/docker-compose.yml" "$work/bundle/quadlets/"*) == "$before" ]] || fail "The bundle changed."
# The first durable decision is whole-pending. Record the writes of an uncut replacement and
# replay each prefix in its own session. The subshells in a pipeline must die with the apply.
cut_step() {
    echo "$*" >> "$work/steps"
    if [[ $(wc -l < "$work/steps") == "$cut" ]]; then kill -KILL -- "-$$"; fi
}
cut_apply() {
    local cut=$1 rc=0
    : > "$work/steps"
    {
        echo 'set -euo pipefail'
        declare -p "${!KS_@}" work rt net app quad cut
        declare -f
        for f in ks_replace ks_whole_done systemctl; do
            declare -f "$f" | sed "1s/^$f/real_$f/"
        done
        cat <<'SH'
ks_replace() { real_ks_replace "$@" || return 1; cut_step "${2##*/}"; }
ks_whole_done() { real_ks_whole_done "$@" || return 1; cut_step cleared; }
systemctl() {
    real_systemctl "$@" || return 1
    case $1 in stop|restart|daemon-reload) cut_step "$*" ;; esac
}
podman() {
    command podman "$@" || return 1
    if [[ $1 == network && $2 == rm ]]; then cut_step removed; fi
}
ks_stack_parts
SH
    } > "$work/apply"
    setsid --wait bash "$work/apply" || rc=$?
    if (( cut )); then
        [[ $rc == 137 && $(wc -l < "$work/steps") == "$cut" ]] || fail "The apply did not die at step $cut."
    else (( ! rc )) || fail "The uncut apply failed."; fi
}
cuts() {
    local dual way n file
    # The single app stands in for kiwi-stack.target. Use the installed files and the real CLI.
    sed -e "s|/etc/containers/systemd|$quad|g" -e "s|/etc/kiwi-server|$work/etc|g" \
        -e "s|/run/kiwi-stack|$work/run|g" -e "s|kiwi-stack.target|$app.service|g" "$here/kiwi-stack" > "$work/kiwi-stack"
    chmod 0755 "$work/kiwi-stack"
    for dual in true false; do
        render "$dual"
        cut_apply 0
        check "$dual"
        cp "$work/steps" "$work/$dual"
    done
    cmp "$work/true" "$work/false" || fail "The two directions have different writes."
    for ((n=1; n<=$(wc -l < "$work/true"); n++)); do
        for way in start apply; do
            for dual in true false; do
                render "$dual"
                echo "Cut $n after $(sed -n "${n}p" "$work/true"). Recover with $way on $rt for IPv6=$dual."
                cut_apply "$n"
                if [[ $way == start ]]; then
                    KIWI_STACK_LIB=$work/lib.sh KS_RA_SYSCTL_DIR=$work/sysctl.d "$work/kiwi-stack" start
                    touch "$work/active"
                else apply; fi
                check "$dual"
                expiry >/dev/null
                if [[ $rt == docker ]]; then cmp "$work/bundle/docker-compose.yml" "$KS_STACK_DIR/docker-compose.yml"
                else
                    for file in "${KS_STACK_QUADLETS[@]}"; do cmp "$work/bundle/quadlets/$file" "$quad/$file"; done
                fi
                [[ ! -e $(ks_pending_whole) && ! -e $KS_PENDING ]] || fail "A restart is still pending."
            done
        done
    done
}
cuts
echo "The bridge and container passed the IPv6 checks on $rt."
