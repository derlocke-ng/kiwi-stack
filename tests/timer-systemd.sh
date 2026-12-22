#!/bin/bash
# A calendar timer that runs and gets another time fires AT ONCE when that time lies between its last run and now:
# systemd counts from the last run it has in memory with the calendar the timer has now, at the daemon-reload. The weekly
# image update (Persistent=true: its last run is its stamp) and the daily restart of the VPN client (its last run, or the
# moment it was started) are such timers: a changed `weekly_update` started the image update of a machine in the middle
# of the day (kiwi-server's pull request 998 found it with its own timer, the same way as here). An apply stops such a
# timer before systemd reads its new calendar, sets its stamp to now and starts it again (lib.sh, ks_timer).
#
#   tests/timer-systemd.sh [IMAGE]   a container whose first process is systemd, without any network (IMAGE: one that has
#                                    systemd and bash; default: kiwi-server's control image), the library of this
#                                    checkout in it, and a stand-in for kiwi-stack that only notes what it was run for:
#     1. the weekly update, last run three days ago, set to yesterday's weekday by writing the timer and reloading, as
#        ks_unit alone does: its next run is today, within the two hours its start is spread over (systemd's doing:
#        the fault; with no spread it starts at once)
#     2. the same through this checkout's ks_stack_units: its next run is the next such day
#     3. the daily VPN restart, set to a minute that began since the timer started, as ks_unit alone does: it starts
#     4. the same through ks_stack_units: it does not
#     5. the weekly update turned off by an apply and on again by the next, for yesterday's weekday (the stamp of its last
#        run is still on the disk): its next run is the next such day
#     6. its timer does not run when the apply comes with that day: the same
#     7. a part's own daily timer (KS_STACK_UNITS), set to a minute that began: written and read alone, it starts
#     8. the same as an apply writes the parts' units (the lines of ks_stack_unpack): it does not
#     9. such a timer whose time passes while the stack is stopped: started again, it starts what it is for
#    10. the same with kiwi-stack's timers_from_now before, as `kiwi-stack start` does: it does not
# Ends with 1 when 1, 3, 7 or 9 did not start anything (nothing proven) or one of the others did. Not part of tests/check.sh: it needs
# podman and about ten minutes. Touches no machine.
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
image=${1:-ghcr.io/derlocke-ng/kiwi-server-control:2}
name=kiwi-stack-timer-drill-$$
podman run -d --rm --name "$name" --systemd=always --network none -v "$here":/src:ro,z --entrypoint /usr/lib/systemd/systemd "$image" >/dev/null \
    || { echo "the container did not start"; exit 2; }
trap 'podman rm -f "$name" >/dev/null 2>&1' EXIT
inside() { podman exec -i "$name" "$@"; }
for _ in $(seq 60); do inside systemctl is-system-running 2>/dev/null | grep -qE 'running|degraded' && break; sleep 0.5; done

inside bash -s <<'IN'
set -uo pipefail
. /src/lib.sh
ks_say() { :; }
command -v cmp >/dev/null || cmp() { [ "$(cat "${@: -2:1}")" = "$(cat "${@: -1}")" ]; }      # (an image without diffutils)
printf '#!/bin/sh\ndate "+$1 %%T" >> /ran\n' > /usr/local/bin/kiwi-stack; chmod +x /usr/local/bin/kiwi-stack
KS_ROLE=node KS_STACK_MODULES=(vpn-client) KS_STACK_RUNTIME=podman KS_STACK_PREFIX=kn KS_STACK_DIR=/tmp/stack KS_STACK_VPN_CONTAINER=kn-vpn-client
stamp=/var/lib/systemd/timers/stamp-kiwi-stack-update.timer
ran() { sleep 4; [ -s /ran ]; }
next() { systemctl show -p NextElapseUSecRealtime --value "$1"; }
soon() { local at; at=$(date -d "$(next "$1")" +%s 2>/dev/null) && (( at - $(date +%s) < 3 * 3600 )); }      # within the spread
fresh() {       # the two timers as an apply left them: the update's last run three days ago, the VPN restart far from now
    systemctl disable -q --now kiwi-stack-update.timer kiwi-stack-vpn-restart.timer 2>/dev/null
    rm -f /ran "$stamp" /etc/systemd/system/kiwi-stack-*.timer /etc/systemd/system/kiwi-stack-*.service; systemctl daemon-reload
    KS_ROLE_WEEKLY_UPDATE="$(LC_ALL=C date -d '3 days' +%a) *-*-* 00:00" KS_ROLE_DAILY_VPN_RESTART=$(date -d '11 hours' +%H:%M) ks_stack_units
    systemctl stop kiwi-stack-update.timer; mkdir -p "${stamp%/*}"; touch -d '3 days ago' "$stamp"; systemctl start kiwi-stack-update.timer
    if ran; then echo "a timer started something before anything changed: this drill proves nothing"; exit 2; fi
}
update_as() {   # the weekly update's timer as lib.sh writes it, with another calendar: only written and read (ks_unit)
    ks_unit kiwi-stack-update.timer <<UNIT
[Unit]
Description=Kiwi Server: weekly stack update

[Timer]
OnCalendar=$1:00
Persistent=true
RandomizedDelaySec=2h
FixedRandomDelay=true

[Install]
WantedBy=timers.target
UNIT
}
vpn_as() {
    ks_unit kiwi-stack-vpn-restart.timer <<UNIT
[Unit]
Description=Kiwi Server: daily VPN client restart

[Timer]
OnCalendar=*-*-* $1:00
Persistent=false

[Install]
WantedBy=timers.target
UNIT
}
minute() {      # a minute that began since the timers were started: wait for the next one to begin
    sleep $(( 61 - 10#$(date +%S) )); date +%H:%M
}
yesterday="$(LC_ALL=C date -d yesterday +%a) *-*-* 03:30"
rc=0

fresh
echo "1. the weekly update set to '$yesterday', written and read as ks_unit alone does (last run: $(date -r "$stamp" '+%a %F %R'), now: $(date '+%a %R'))"
update_as "$yesterday"
if ran; then echo "   the update STARTED AT ONCE ($(cat /ran)): the fault"
elif soon kiwi-stack-update.timer; then echo "   the update starts TODAY, at $(next kiwi-stack-update.timer): the fault"
else echo "   its next run is $(next kiwi-stack-update.timer): nothing proven"; rc=1; fi

fresh
echo "2. the same through this checkout's ks_stack_units"
KS_ROLE_WEEKLY_UPDATE=$yesterday KS_ROLE_DAILY_VPN_RESTART=$(date -d '11 hours' +%H:%M) ks_stack_units
if ran; then echo "   the update STARTED AT ONCE ($(cat /ran))"; rc=1
elif soon kiwi-stack-update.timer; then echo "   the update starts TODAY, at $(next kiwi-stack-update.timer)"; rc=1
else echo "   it did not start; its next run: $(next kiwi-stack-update.timer)"; fi

fresh
at=$(minute)
echo "3. the daily VPN restart set to $at, a minute that began since its timer started, as ks_unit alone does (now: $(date +%T))"
vpn_as "$at"
if ran; then echo "   the VPN client's restart STARTED AT ONCE ($(cat /ran)): the fault"; else echo "   it did not start: nothing proven"; rc=1; fi

fresh
at=$(minute)
echo "4. the same through this checkout's ks_stack_units ($at)"
KS_ROLE_WEEKLY_UPDATE="$(LC_ALL=C date -d '3 days' +%a) *-*-* 00:00" KS_ROLE_DAILY_VPN_RESTART=$at ks_stack_units
if ran; then echo "   the VPN client's restart STARTED AT ONCE ($(cat /ran))"; rc=1; else echo "   it did not start; its next run: $(next kiwi-stack-vpn-restart.timer)"; fi

later() {       # did the weekly update leave today alone?
    if ran; then echo "   the update STARTED AT ONCE ($(cat /ran))"; rc=1
    elif soon kiwi-stack-update.timer; then echo "   the update starts TODAY, at $(next kiwi-stack-update.timer)"; rc=1
    else echo "   it did not start; its next run: $(next kiwi-stack-update.timer)"; fi
}
far=$(date -d '11 hours' +%H:%M)

fresh
echo "5. the weekly update turned off by an apply, then on again with '$yesterday'"
KS_ROLE_WEEKLY_UPDATE="" KS_ROLE_DAILY_VPN_RESTART=$far ks_stack_units
echo "   off: its timer is $(systemctl is-active kiwi-stack-update.timer), the last run on the disk: $(date -r "$stamp" '+%a %F %R')"
KS_ROLE_WEEKLY_UPDATE=$yesterday KS_ROLE_DAILY_VPN_RESTART=$far ks_stack_units
later

fresh
echo "6. the weekly update's timer is stopped, then an apply with '$yesterday'"
systemctl stop kiwi-stack-update.timer
KS_ROLE_WEEKLY_UPDATE=$yesterday KS_ROLE_DAILY_VPN_RESTART=$far ks_stack_units
later

part=$(sed -n '/^ks_stack_unpack() {/,/^}/p' /src/lib.sh | sed -n '/^    for unit in "${KS_STACK_UNITS\[@\]}"; do$/,/^    done$/p')
[[ $part == *ks_timer* ]] || { echo "the parts' units are not written as this drill expects"; exit 2; }
eval "$(sed -n '/^timers_from_now() {/,/^}/p; /^host_units() {/p' /src/kiwi-stack)"
KS_SYSTEMD_DIR=/etc/systemd/system KS_STACK_UNITS=(kn-part.service kn-part.timer) STACK_UNITS=kn-part.timer
printf '[Unit]\nDescription=x\n[Service]\nType=oneshot\nExecStart=/usr/local/bin/kiwi-stack part\n' > /tmp/part.service
part_at() { printf '[Unit]\nDescription=x\n[Timer]\nOnCalendar=*-*-* %s:00\nAccuracySec=1s\n[Install]\nWantedBy=timers.target\n' "$1"; }
part_fresh() {      # its timer as an apply left it, at the time $1
    systemctl disable -q --now kn-part.timer 2>/dev/null; rm -f /ran /etc/systemd/system/kn-part.*; systemctl daemon-reload
    cp /tmp/part.service /etc/systemd/system/kn-part.service; part_at "$1" > /etc/systemd/system/kn-part.timer
    systemctl daemon-reload; systemctl enable -q --now kn-part.timer
}
part_fresh "$far"; at=$(minute)
echo "7. a part's daily timer set to $at, a minute that began since it started, only written and read (now: $(date +%T))"
part_at "$at" > /etc/systemd/system/kn-part.timer; systemctl daemon-reload; systemctl restart kn-part.timer
if ran; then echo "   it STARTED ITS SERVICE AT ONCE ($(cat /ran)): the fault"; else echo "   it did not start: nothing proven"; rc=1; fi

part_fresh "$far"; at=$(minute)
echo "8. the same as an apply writes the parts' units ($at)"
KS_FILES[unit/kn-part.service]=$(base64 -w0 < /tmp/part.service); KS_FILES[unit/kn-part.timer]=$(part_at "$at" | base64 -w0)
units() { local unit; eval "$part"; }; units; ks_reload; systemctl restart kn-part.timer
if ran; then echo "   it STARTED ITS SERVICE AT ONCE ($(cat /ran))"; rc=1; else echo "   it did not start; its next run: $(next kn-part.timer)"; fi

stopped() {         # started, stopped before its time, and that time passes
    minute >/dev/null; part_fresh "$(date -d '1 minute' +%H:%M)"; systemctl stop kn-part.timer; minute >/dev/null
}
stopped
echo "9. its time passed while the stack was stopped; started again (now: $(date +%T))"
host_units restart
if ran; then echo "   it STARTED ITS SERVICE AT ONCE ($(cat /ran)): the fault"; else echo "   it did not start: nothing proven"; rc=1; fi

stopped
echo "10. the same as kiwi-stack start does it (now: $(date +%T))"
timers_from_now; host_units restart
if ran; then echo "   it STARTED ITS SERVICE AT ONCE ($(cat /ran))"; rc=1
elif [[ "$(systemctl is-enabled kn-part.timer) $(systemctl is-active kn-part.timer)" != "enabled active" ]]; then echo "   it is not on any more"; rc=1
else echo "   it did not start; its next run: $(next kn-part.timer)"; fi
exit $rc
IN
rc=$?
echo "timer-systemd: $([ $rc = 0 ] && echo passed || echo "FAILED ($rc)")"
exit $rc
