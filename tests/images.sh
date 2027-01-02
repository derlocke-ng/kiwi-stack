#!/usr/bin/env bash
# The exit and last line an update over SSH gives its caller, after the machine has taken its names back.
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d)
trap 'rm -rf "$d"' EXIT
export KS_NOT_UPDATED=$d/not-updated KS_POSTPONED=$d/postponed KS_WENT_BACK=$d/went-back KS_APPLY_LOCK=$d/lock KS_UPDATE_WAITS="0 0"
export KIWI_STACK_LIB=$PWD/lib.sh KS_QUADLET_DIR=$d KS_PENDING=$d/restart-pending KS_APPLIED=$d/applied
{
    echo '#!/usr/bin/env bash'
    echo 'set -euo pipefail; if [[ $1 == stay ]]; then echo stay; exit; fi'
    sed -n '/^APPLY_LOCK=/,/^}/p; /^[rs][ey][a-z]*_file() {/,/^}/p; /^# The health checks of the containers/,/^# (the end of the health part)/p; /^KS_UPDATE_WAITS=/,/^update_verb() {/p' kiwi-stack | sed '$d'
    sed -n '/^update_verb() {/,/^}/p' kiwi-stack
    cat <<'RUN'
d=${KS_APPLY_LOCK%/*}
STACK_RUNTIME=podman STACK_SERVICES="a b c" STACK_DIR=$d
/usr/local/bin/kiwi-stack() { :; }
backup_first() { echo backup; }
old_images() { echo "$*" >> "$d/cleanup"; OLD_GONE=0; }
tight() { [[ $mode != bulk && $mode != flaky ]]; }
leans() { return 1; }; leave_first() { :; }; mesh_route() { :; }; logger() { :; }; sleep() { :; }
systemd-run() { echo retry >> "$d/retry"; }
systemctl() { if [[ $1 == restart ]]; then echo "$2" >> "$d/actions"; cp "$d/${2%.service}:1" "$d/${2%.service}"; fi; }
wait_well() { :; }
if [[ $mode == docker ]]; then
    STACK_RUNTIME=docker
    docker() { podman "$@"; }
    compose() {
        if [[ $1 == config ]]; then printf '%s\n' a:1 b:1 c:1; return 0; fi
        echo new > "$d/a:1"; echo "dial tcp: connection refused" >&2; return 1
    }
    up_all() { echo up >> "$d/actions"; }
fi
podman() {
    case "$1 $2" in
        "container inspect") case $4 in
            *State.Status*) echo "running|healthy||$5|100||" ;;
            *'|'*) echo "$(cat "$d/$5")|$5:1|true" ;;
            *) cat "$d/$5" ;;
        esac ;;
        "image inspect") cat "$d/$5" ;;
        "auto-update --dry-run")
            echo "a.service a:1 pending"; echo "c.service c:1 false"
            if [[ $mode == plan ]]; then echo "429 Too Many Requests" >&2; return 125; fi
            echo "b.service b:1 pending" ;;
        "auto-update --format")
            if [[ $mode == flaky ]]; then
                if [[ ! -e $d/first ]]; then touch "$d/first"; echo "b.service|b:1|failed"; echo "dial tcp: connection refused" >&2; return 125; fi
                echo "b.service|b:1|false"; return 0
            fi
            echo "a.service|a:1|true"; echo new > "$d/a"; echo new > "$d/a:1"
            echo "c.service|c:1|false"; echo "b.service|b:1|failed"
            echo "Error: no space left on device" >&2; return 125 ;;
        "pull -q")
            echo "$3" >> "$d/pulls"
            if [[ $3 == b:1 && ! -e $d/back ]]; then echo "network is unreachable" >&2; return 125; fi
            echo new > "$d/$3" ;;
        "tag "*) echo "tag $2 $3" >> "$d/actions"; echo "$2" > "$d/$3" ;;
        "rmi "*) echo "removed $2" >> "$d/actions" ;;
    esac
}
RUN
    sed -n '/^if \[\[ \$STACK_RUNTIME == podman \]\]; then$/,$p' kiwi-stack
} > "$d/stack"
chmod +x "$d/stack"
reset_stack() {
    for name in a b c a:1 b:1 c:1 old; do echo old > "$d/$name"; done
    : > "$d/actions"; : > "$d/cleanup"; : > "$d/retry"; : > "$KS_WENT_BACK"
}
run() { rc=0; mode=$1 "$d/stack" update "${@:2}" > "$d/out" 2>&1 || rc=$?; last=$(tail -1 "$d/out"); }
bad() { echo "$1 (exit $rc)"; cat "$d/out" "$d/actions"; exit 1; }
pulls() {
    reset_stack; run single
    [[ $rc == 75 && $last == "images: a:1=new b:1=network c:1=current" ]] || bad "partial pull"
    grep -qx 'not updated yet: b:1' "$d/out"
    [[ $(cat "$d/actions") == a.service && $(cat "$d/b") == old && $(cat "$KS_NOT_UPDATED") == b:1 && $(cat "$d/retry") == retry ]]
    touch "$d/back"; run single
    [[ $rc == 0 && ! -e $KS_NOT_UPDATED && $(cat "$d/b") == new && $last == "images: a:1=current b:1=new c:1=current" ]] || bad "retry"
    reset_stack; run plan
    [[ $rc == 75 && -s $KS_POSTPONED && ! -s $d/actions && $last == "images: a:1=rate-limit b:1=rate-limit c:1=current" ]] || bad "cut-off plan"
    reset_stack; run bulk
    [[ $rc == 125 && $last == "images: a:1=new b:1=no-space c:1=current" && $(cat "$d/cleanup") == room && -s $d/retry ]] || bad "bulk pull"
    reset_stack; run flaky
    [[ $rc == 0 && $last == "images: b:1=current" && ! -e $KS_NOT_UPDATED && ! -s $d/retry ]] || bad "the registry came back"
    reset_stack; run docker
    [[ $rc == 75 && $last == "images: a:1=fetched-network b:1=network c:1=network" && ! -s $d/actions && $(cat "$d/a") == old ]] || bad "compose pull cut short"
}
rollback() {
    reset_stack; echo "a a:1 broken old when kept unhealthy" > "$KS_WENT_BACK"
    run single --go-back a
    [[ $rc == 0 && $last == stay && ! -s $d/actions ]] && grep -q 'went back already' "$d/out" || bad "already on the earlier image"
    echo broken > "$d/a"; echo "a a:1 broken old when moved unhealthy" > "$KS_WENT_BACK"
    run single --go-back a
    [[ $rc == 0 && $(cat "$d/a") == old && $(cut -d' ' -f3,4 "$KS_WENT_BACK") == "broken old" ]] || bad "the name already points at the earlier image"
    for target in broken gone; do
        reset_stack; echo broken > "$d/a"; echo broken > "$d/a:1"; echo broken > "$d/broken"
        echo "a a:1 broken $target when kept unhealthy" > "$KS_WENT_BACK"; cp "$KS_WENT_BACK" "$d/before"
        run single --go-back a
        [[ $rc == 1 && ! -s $d/actions ]] && cmp "$d/before" "$KS_WENT_BACK" || bad "cannot restore $target"
    done
    reset_stack; echo broken > "$d/a"; echo broken > "$d/a:1"; echo "a a:1 broken old when back unhealthy" > "$KS_WENT_BACK"
    run single --go-back a
    [[ $rc == 0 && $(cat "$d/a") == old ]] || bad "the note alone does not say what runs"
}
# shellcheck disable=SC2034   # the role settings are read by lib.sh
apply_images() {
    . ./lib.sh
    KS_STACK_RUNTIME=podman KS_STACK_AUTO_UPDATE=off KS_STACK_IMAGES=(a:1 b:1 c:1) KS_STACK_SERVICES=(a b c)
    KS_STATE_DIR=$d KS_STACK=1 KS_STACK_USER=app KS_STACK_MODULES=(app) KS_STACK_PORTS=() KS_STACK_URLS=() KS_STACK_DIR=$d KS_STACK_UNITS=()
    for step in ks_stack_snapshot ks_took ks_ensure_user ks_ensure_podman ks_app_tools ks_stack_host_prep ks_stack_hosts ks_local_cache ks_stack_unpack ks_stack_install_cli ks_cache_near \
                ks_firewall_trust_stack ks_firewall_trust_mesh ks_firewall_inner ks_firewall_lan ks_firewall_ra ks_vlans ks_time_service ks_time_sync_at_boot ks_time_servers ks_reload ks_stack_units_before \
                ks_stack_units ks_enable ks_stack_verify ks_stack_stay ks_stack_ready ks_stack_leased ks_stack_units_after \
                ks_stack_old_images ks_stack_leave ks_mesh_route_again sync sleep /usr/local/bin/kiwi-stack; do eval "$step() { :; }"; done
    systemctl() { if [[ $1 == restart ]]; then echo "$2" >> "$d/actions"; fi; }
    podman() {
        case "$1 $2" in
            "info --format") return 1 ;;
            "pull -q") echo "$3" >> "$d/pulls"; [[ $3 != b:1 || -f $d/available ]] || { echo "429 Too Many Requests" >&2; return 125; }; echo new > "$d/$3" ;;
            "image exists") [[ -s $d/$3 ]] ;;
            "image inspect"|"container inspect") cat "$d/$5" ;;
        esac
    }
    reset_stack; : > "$d/pulls"
    for name in a b c; do echo "Image=$name:1" > "$d/$name.container"; done
    rc=0
    echo b > "$KS_PENDING"
    (ks_ask_newer b:1; ks_stack_apply) > "$d/out" 2>&1 || rc=$?
    [[ $rc == 76 && $(grep -c ^b "$d/pulls") == 3 && $(cat "$d/c:1") == new ]] || bad "an early pull that kept a copy"
    grep -qx 'not updated yet: b:1' "$d/out"
    [[ $(tail -1 "$d/out") == "images: a:1=new b:1=rate-limit c:1=new" ]] || bad "apply result"
    [[ $(cat "$d/pull-pending") == b:1 && $(cat "$d/actions") == $'a.service\nc.service' && $(cat "$KS_PENDING") == b ]]
    # A name given to a local copy must be asked for again even when an apply normally leaves local images alone.
    touch "$d/available"; : > "$d/actions"; : > "$d/pulls"; : > "$KS_PENDING"
    (KS_STACK_AUTO_UPDATE=registry; ks_stack_apply; ks_stack_waits) > "$d/out" 2>&1
    [[ ! -e $d/pull-pending && $(cat "$d/pulls") == b:1 && $(cat "$d/actions") == b.service ]] || bad "apply retry"
    [[ $(tail -1 "$d/out") == "images: a:1=here b:1=new c:1=here" ]] || bad "retry results"
    # Two waited, and only one of them comes: it restarts now, although the list of what waits no longer names it.
    reset_stack; : > "$d/pulls"; rm -f "$d/available"; : > "$KS_PENDING"; rc=0
    printf 'a:1\nb:1\n' > "$d/pull-pending"
    (KS_STACK_AUTO_UPDATE=registry; ks_stack_apply) > "$d/out" 2>&1 || rc=$?
    [[ $rc == 76 && $(cat "$d/actions") == a.service && $(cat "$d/pull-pending") == b:1 ]] || bad "one of two came"
}
# The number of a "too many requests", never a part of an image's version.
reasons() {
    eval "$(sed -n '/^REGISTRY_AWAY=/p; /^no_room() {/p; /^pull_reason() {/,/^}/p' kiwi-stack)"
    rc=0; : > "$d/out"; : > "$d/actions"
    [[ $(pull_reason "reading manifest 2.429.0 in registry/app:2.429.0: manifest unknown") == failed ]] || bad "a version with 429 in it"
    [[ $(pull_reason "unexpected status code 429") == rate-limit && $(pull_reason "HTTP 429: slow down") == rate-limit ]] || bad "the registry's 429"
}
pulls
rollback
reasons
apply_images
# The VPN changes repository, Control can give the earlier image the new tag, and Photos has only 90 MB even
# after its old image goes. One other change can go through. Use the same notes for an apply and for held.
# shellcheck disable=SC2034
waiting_images() {
    KS_STACK_AUTO_UPDATE=registry KS_STACK_PREFIX=kn KS_STACK_FILES=()
    KS_STACK_SERVICES=(kn-vpn-client kn-control kn-photos kn-web) KS_STACK_IMAGES=(tunnel:2 control:2 photos:2 web:2)
    KS_STACK_QUADLETS=("${KS_STACK_SERVICES[@]/%/.container}") KS_STACK_LEASED=(kn-control)
    ks_stack_unpack() {
        ks_stack_remember
        for i in "${!KS_STACK_SERVICES[@]}"; do echo "Image=${KS_STACK_IMAGES[i]}" > "$d/${KS_STACK_SERVICES[i]}.container"; done
        echo Environment=changed >> "$d/kn-control.container"
        ks_stack_compare; ks_stack_note_pending
    }
    df() { if [[ $* == *avail* ]]; then echo 30000000; else echo 98; fi; }
    systemctl() {
        case $1 in stop|restart|try-restart) echo "$*" >> "$d/actions" ;; esac
    }
    podman() {
        case "$1 $2" in
            "info --format") echo "$d" ;;
            "ps -a")
                for n in vpn-client control photos; do
                    if [[ $4 == *"Image}}"* ]]; then echo "kn-$n $n $n:1"; else echo "kn-$n $n"; fi
                done ;;
            "container inspect") if [[ $4 == *Running* ]]; then echo true; else echo "${5#kn-}"; fi ;;
            "image inspect") case $4 in
                *Size*) if [[ $5 == photos ]]; then echo 60000000; else echo 300000000; fi ;;
                *RepoDigests*) echo "$5@sha256:old" ;;
                *) cat "$d/$5" ;; esac ;;
            "image exists") [[ -s $d/$3 ]] ;;
            "manifest inspect") echo '{"layers":[{"size":60000000},{"size":100000000}]}' ;;
            "pull -q")
                echo "$3" >> "$d/pulls"
                [[ $3 == web:2 || -e $d/room || $3 == control:2 && -e $d/some ]] || { echo "no space left on device" >&2; return 125; }
                echo new > "$d/$3" ;;
            "tag "*) echo "$2" > "$d/$3" ;;
            "images -q") ;;                                                    # (which image has the name: none)
            "network ls") ;;                                                   # (held, when it is through: ks_firewall_inner)
            *) echo "podman $*" >> "$d/actions" ;;
        esac
    }
    for n in vpn-client control photos web; do echo "Image=$n:1" > "$d/kn-$n.container"; echo "$n" > "$d/$n:1"; done
    : > "$d/actions"; : > "$d/pulls"; rc=0
    (KS_STACK_FROM_THE_START=1; ks_stack_apply) > "$d/out" 2>&1 || rc=$?
    [[ $rc == 76 && $(tail -1 "$d/out") == "images: control:2=no-space photos:2=no-space tunnel:2=no-space web:2=new" ]] || bad "missing images"
    [[ $(cat "$d/actions") == "restart kn-web.service" && $(cat "$d/control:2") == control ]] || bad "an app lost its image or restarted"
    [[ $(cat "$d/kn-vpn-client.container") == Image=vpn-client:1 ]] || bad "VPN cannot start again"
    for n in kn-control kn-photos kn-vpn-client; do
        grep -qx "$n" "$KS_PENDING" && grep -q "$n.*wait" "$d/out" || bad "$n must wait"
    done
    [[ $(cat "$d/pull-pending") == $'control:2\nphotos:2\ntunnel:2' ]] || bad "images to try again"
    # The window cannot take a fallback tag for a successful pull, even after the working unit went back.
    sed "s|/etc/kiwi-server/|$d/|g" kiwi-stack > "$d/held"; chmod +x "$d/held"
    { declare -f podman systemctl; echo "d=$d STACK_RUNTIME=podman STACK_DIR=$d STACK_PREFIX=kn STACK_UNITS= STACK_SERVICES='${KS_STACK_SERVICES[*]}' STACK_LEASED=kn-control"; } > "$d/stack.env"
    : > "$d/actions"; rc=0
    KS_FSTAB=$d/none "$d/held" held > "$d/out" 2>&1 || rc=$?
    [[ $rc == 1 && ! -s $d/actions && $(wc -l < "$KS_PENDING") == 3 ]] || bad "held restarted an app without its new image"
    touch "$d/some"; : > "$d/pulls"; rc=0
    (KS_HOLD_RESTARTS=1; ks_stack_apply) > "$d/out" 2>&1 || rc=$?
    [[ $rc == 76 && $(sort -u "$d/pulls") == $'control:2\nphotos:2\ntunnel:2' && $(cat "$d/pull-pending") == $'photos:2\ntunnel:2' ]] || bad "a second partial pull"
    touch "$d/room"; : > "$d/pulls"
    (KS_HOLD_RESTARTS=1; ks_stack_apply; ks_stack_waits) > "$d/out" 2>&1 || bad "apply with room"
    [[ ! -s $d/actions && ! -e $d/pull-pending && $(sort -u "$d/pulls") == $'photos:2\ntunnel:2' ]] || bad "retry with fallback tags"
    mkdir -p "$d/kiwi/backup"; touch "$d/kiwi/backup/last-success"
    printf '#!/bin/sh\necho "$*" >> backups\n' > "$d/kiwi/backup.sh"; chmod +x "$d/kiwi/backup.sh"
    echo "photos kn-photos" > "$d/backup-pending"
    mv "$d/photos:2" "$d/away"; rc=0
    KS_FSTAB=$d/none "$d/held" held > "$d/out" 2>&1 || rc=$?
    [[ $rc == 1 && $(cat "$KS_PENDING") == kn-photos && $(sort "$d/actions") == $'restart kn-vpn-client.service\ntry-restart kn-control.service' ]] || bad "one image went before the window"
    [[ -s $d/backup-pending ]] || bad "the backup must wait with Photos"
    : > "$d/backups"
    mv "$d/away" "$d/photos:2"
    KS_FSTAB=$d/none "$d/held" held > "$d/out" 2>&1
    [[ ! -e $KS_PENDING && $(tail -1 "$d/actions") == "restart kn-photos.service" ]] || bad "held did not finish"
    [[ ! -e $d/backup-pending && $(tail -1 "$d/backups") == "backup photos" ]] || bad "held lost the backup before the restart"
}
waiting_images
