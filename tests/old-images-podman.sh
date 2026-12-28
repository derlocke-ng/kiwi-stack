#!/bin/bash
# The old images with podman itself: which images `kiwi-stack old-images` removes and which it leaves, in a store of images
# of its own (podman --root), without a network, without a machine. tests/check.sh has the same with a stand-in for both
# runtimes; this shows that podman lists, remembers and removes as the code reads it:
#   - an image whose name moved to a newer one is listed as <none> <none>, and podman keeps the names it had (NamesHistory);
#   - one without a name is removed by its ID, and podman refuses while a container was made from it.
#
#   tests/old-images-podman.sh [DIR]   the store is made in a new folder under DIR (default: $TMPDIR, else /tmp) and
#                                      removed at the end. The images are a few bytes each, made here (podman import).
# The containers are made and never started, and their health is a stand-in (all well, or not): what a check says is
# not this drill's subject. How full the disk is, too: 40 %, then 89 %, then 90 %.
# Not tried here: a name by its digest only (podman tag takes none), and docker.
# Ends with 1 when an image went that must stay, or stayed that must go. Not part of tests/check.sh: it needs podman.
# (what is set here is read by the part of kiwi-stack that is evaluated below)
# shellcheck disable=SC2034
set -uo pipefail
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "${1:-${TMPDIR:-/tmp}}/kiwi-stack-images.XXXXXX") || exit 2
P() { command podman --remote=false --root "$work/root" --runroot "$work/run" "$@"; }
# A remote podman would see the machine's containers, even in the cleanup after a failed first call.
trap 'command podman --remote=false unshare rm -rf "$work" 2>/dev/null || rm -rf "$work"' EXIT
root=$(P info --format '{{.Store.GraphRoot}}' 2>/dev/null) && [[ $root -ef $work/root ]] || { echo "podman does not run here in the test folder"; exit 2; }
trap 'P rm -f kn-control kn-web kn-db theirs >/dev/null 2>&1; command podman --remote=false unshare rm -rf "$work" 2>/dev/null || rm -rf "$work"' EXIT

n=0
declare -A ID=()
made() {    # KEY [NAME]: a new image of a few bytes, under NAME when one is given; its ID is noted as KEY
    local key=$1
    n=$((n + 1)); mkdir -p "$work/t"; echo "$key $n" > "$work/t/f"; tar -C "$work/t" -cf "$work/t.tar" f
    ID[$key]=$(P import -q "$work/t.tar" ${2:+"$2"}) || { echo "podman import failed"; exit 2; }
    ID[$key]=${ID[$key]#sha256:}
}
C=registry.example/app/control:2
made c1 "$C"; made c2 "$C"; made c3 "$C"                 # a release built anew under the same name, three times
P create -q --name kn-control --network none "$C" /f >/dev/null     # (the control service on the third one for now)
made u1 "$C"; P create -q --name theirs --network none "$C" /f >/dev/null       # a container of somebody else on the next one
made c4 "$C"
P rm kn-control >/dev/null; P create -q --name kn-control --network none "$C" /f >/dev/null       # the control service on the newest
made n0 docker.io/library/nginx:1-alpine; made n1 docker.io/library/nginx:1-alpine
P create -q --name kn-web --network none docker.io/library/nginx:1-alpine /f >/dev/null
made k1 registry.example/db:16; P tag "${ID[k1]}" localhost/kiwi-stack-before:kn-db      # kept for a go-back once,
made b1 registry.example/db:16                           # the image kn-db went back from: its note names it
made d1 registry.example/db:16; P untag "${ID[k1]}" localhost/kiwi-stack-before:kn-db    # and that note is gone
P create -q --name kn-db --network none registry.example/db:16 /f >/dev/null
made o0 quay.io/other/tool:1; made o1 quay.io/other/tool:1          # another repository: an old copy and a named one
made m1 localhost/mine:1; P tag "${ID[m1]}" registry.example/app/control:9; P untag "${ID[m1]}"   # had a name of somebody's own
made z1                                                  # made here, never named

export KS_WENT_BACK=$work/went-back KS_IMAGES_STATE=$work/stack-images
eval "$(sed -n "/^ctr() {/p; /^image_id() {/p; /^WENT_BACK=/p; /^KEEP_TAG=/p; /^# Old images\./,/^# (the end of the old images)/p" "$here/kiwi-stack")"
STACK_RUNTIME=podman STACK_SERVICES="kn-control kn-web kn-db" STACK_READY=''
STACK_IMAGES="$C docker.io/library/nginx:1-alpine registry.example/db:16"
declare -A WAS_IMAGE=() JUDGED=()
podman() { P "$@"; }
WELL=0 USE=40 SICK=''
verify() { STILL_STARTING=0; return "$WELL"; }
look() { if [[ $1 == "$SICK" ]]; then echo "running|unhealthy|"; else echo "running|healthy|"; fi; }
df() { if [[ "$*" == *pcent* ]]; then printf 'Use%%\n %s%%\n' "$USE"; else command df "$@"; fi; }
logger() { :; }
echo "ran kn-control ${ID[c4]} ${ID[c3]}" > "$KS_IMAGES_STATE"
echo "kn-db registry.example/db:16 ${ID[b1]} ${ID[d1]} 2026-12-01T00:00:00Z back unhealthy" > "$KS_WENT_BACK"

key_of() { local k; for k in "${!ID[@]}"; do if [[ ${ID[$k]} == "$1" ]]; then echo "$k"; return; fi; done; echo "?"; }
listed() {  # every image as podman lists it, with this drill's key for it and the names podman remembers
    local id repo tag
    while read -r id repo tag; do
        id=${id#sha256:}
        printf '   %-3s %s %-34s %s\n' "$(key_of "$id")" "${id:0:12}" "$repo:$tag" "had: $(P image inspect -f '{{range .NamesHistory}}{{.}} {{end}}' "$id")"
    done < <(P images --no-trunc --format '{{.ID}} {{.Repository}} {{.Tag}}') | LC_ALL=C sort
}
left() { local id; while read -r id; do key_of "${id#sha256:}"; done < <(P images --no-trunc --format '{{.ID}}' | sort -u) | LC_ALL=C sort | tr '\n' ' ' | sed 's/ $//'; }
rc=0
is() {      # WHAT WANT: the images left are those
    local got; got=$(left)
    if [[ $got == "$2" ]]; then echo "   left, as it should be: $got"; else echo "   WRONG: left $got, and it should be $2"; rc=1; fi
}
echo "podman $(command podman --version | awk '{print $3}'), the images of the drill:"; listed
echo "1. not every container is well: nothing goes"
WELL=1; old_images quiet | sed 's/^/   /'; WELL=0
is all "b1 c1 c2 c3 c4 d1 k1 m1 n0 n1 o0 o1 u1 z1"
echo "2. all well: the old copies of the stack's own repositories go, by their IDs (c1 c2 n0 k1)"
old_images quiet | sed 's/^/   /'
is own "b1 c3 c4 d1 m1 n1 o0 o1 u1 z1"
echo "   stay: c3 (the control service ran it before), b1 (a note names it), u1 (a container was made from it),"
echo "   o0 o1 (another repository), m1 (it had a name of somebody's own), z1 (never named)"
echo "3. podman refuses one a container was made from, by its ID too:"
if P rmi "${ID[u1]}" > "$work/said" 2>&1; then echo "   WRONG: it removed it"; rc=1; else echo "   $(head -c 150 "$work/said" | head -n 1)"; fi
echo "4. a pull finds no room while the control service is not well: the image it ran before stays (c3)"
WELL=1 SICK=kn-control; old_images room | sed 's/^/   /'; WELL=0 SICK=''
is room "b1 c3 c4 d1 m1 n1 o0 o1 u1 z1"
echo "5. the disk 89 % full, all well: the image the control service ran before stays (c3); at 90 % it goes too"
USE=89; old_images quiet | sed 's/^/   /'
is before "b1 c3 c4 d1 m1 n1 o0 o1 u1 z1"
USE=90; old_images quiet | sed 's/^/   /'
is tight "b1 c4 d1 m1 n1 o0 o1 u1 z1"
echo "   $(grep '^ran kn-control' "$KS_IMAGES_STATE" | sed "s/${ID[c4]}/c4/")"
echo "old-images-podman: $([ $rc = 0 ] && echo passed || echo FAILED)"
exit $rc
