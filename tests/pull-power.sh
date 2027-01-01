#!/usr/bin/env bash
# A pull and the power (lib.sh, ks_pull_mark and what follows): a runtime of folders stands in for podman and docker, and the
# power goes between every two steps. After it, the name leads to an image whose files are whole, or to none.
set -euo pipefail
cd "$(dirname "$0")/.."
d=$(mktemp -d); trap 'rm -rf "$d"' EXIT
# The stand-in: tags/NAME holds an ID, images/ID the word whole or torn, containers/NAME an ID, registry/NAME an ID or nothing.
# What a pull brings is torn on the disk until a sync of the images. layers/ID: what lies there without an image since a power
# cut; a pull takes it for present, and then nothing heals it but the removal of that image. STEP counts the calls that change something, the lines
# file included; with CUT=n the power goes right after the n-th
cat > "$d/rt" <<'R'
set -euo pipefail
export KS_PULLS=$d/state/image-pulls KS_PULLS_SAID=$d/run/images-said KS_BOOT_ID=$d/boot KS_PROC=$d/proc
. ./lib.sh
f() { printf '%s' "$1" | tr '/:' '__'; }
step() { local n; n=$(( $(cat "$d/steps") + 1 )); echo "$n" > "$d/steps"; echo "$n $*" >> "$d/did"; [[ $n != "${CUT:-0}" ]] || kill -KILL $$; }
unread() { local i; read -r i || return 1; if [[ $(cat "$d/images/$i") == dead && -e $d/blind ]]; then echo "Error: faccessat: no such file" >&2; return 125; fi; echo "$i"; }
runtime() {
    local i
    case "$1 ${2:-}" in
        "info "*) [[ ! -e $d/silent ]] || return 1; if [[ $* == *DriverStatus* ]]; then cat "$d/driver"; else echo "$d/images"; fi ;;
        # (an app's image that makes room for the next one)
        "image inspect") if [[ $* == *.Size* ]]; then echo 190000000; return; elif [[ $* == *RepoDigests* ]]; then cat "$d/digest" 2>/dev/null || true; return; fi
            i=${*: -1};  if [[ -e $d/tags/$(f "$i") ]]; then cat "$d/tags/$(f "$i")"; elif [[ -e $d/images/$i ]]; then echo "$i"; else return 1; fi | unread ;;
        "manifest inspect") [[ -e $d/registry/$(f "$3") ]] && echo '{"layers":[{"size":100000000}]}' ;;
        "ps -a") for i in "$d"/containers/*; do [[ ! -e $i ]] || echo "${i##*/} $(cat "$i")"; done ;;
        "rm -f") rm -f "$d/containers/$3"; step "rm $3" ;;
        "save "*) [[ $(cat "$d/images/$2") == whole ]] && echo "$2" ;;
        "load "*) read -r i || return 1; [[ -e $d/images/$i ]] || { if [[ -e $d/layers/$i ]]; then echo dead; else echo torn; fi > "$d/images/$i"; }; step "load $i"; echo "Loaded image: sha256:$i" ;;
        "pull "*)
            if [[ -s $d/goes ]]; then rm -f "$d/registry/$(f "$(cat "$d/goes")")"; elif [[ -e $d/goes ]]; then rm -f "$d"/registry/*; fi
            i=$(cat "$d/registry/$(f "$3")" 2>/dev/null) || true
            [[ -n $i ]] || { step "pull $3 fails"; echo "Error: pinging container registry x: dial tcp: i/o timeout" >&2; return 125; }
            [[ -e $d/images/$i ]] || { if [[ -e $d/layers/$i ]]; then echo dead; else echo torn; fi > "$d/images/$i"; }
            echo "$i" > "$d/tags/$(f "$3")"; [[ ! -e $d/once ]] || rm -f "$d"/registry/*; step "pull $3" ;;
        "images -q") if [[ ${4##*/} == *:* ]]; then cat "$d/tags/$(f "$4")"; else cat "$d/tags/$(f "$4")"_*; fi 2>/dev/null || true ;;       # (no tag: every tag of it)
        "images --no-trunc") for i in "$d"/tags/*; do echo "sha256:$(cat "$i") 1"; done; for i in "$d"/images/*; do cat "$d"/tags/* | grep -qxF "${i##*/}" || echo "sha256:${i##*/} <none>"; done ;;
        "image exists") [[ -e $d/tags/$(f "$3") ]] ;;
        "untag "*) rm -f "$d/tags/$(f "$3")"; step "untag $3" ;;
        "tag "*) i=$(cat "$d/tags/$(f "$2")" 2>/dev/null) || i=$2; [[ -e $d/images/$i ]] || return 1; echo "$i" > "$d/tags/$(f "$3")"; step "tag $2 $3" ;;
        "rmi "*)
            i=$(cat "$d/tags/$(f "$2")" 2>/dev/null) || { [[ -e $d/images/$2 ]] && i=$2; } || { echo "Error: $2: image not known" >&2; return 1; }
            if [[ $(cat "$d"/tags/* | grep -cxF "$i") -le 1 ]]; then
                ! cat "$d"/containers/* 2>/dev/null | grep -qxF "$i" || { echo "Error: image used by a container: image is in use" >&2; return 2; }
                rm -f "$d/images/$i" "$d/layers/$i"
                [[ $2 != "$i" ]] || grep -lxF "$i" "$d"/tags/* | xargs -r rm -f
            fi
            rm -f "$d/tags/$(f "$2")"; step "rmi $2" ;;
        *) echo "not expected: $*" >&2; return 99 ;;
    esac
}
ctr() {
    [[ ! -e $d/ctr-fails ]] || { echo "ctr: cannot dial" >&2; return 1; }
    case "$*" in
        "-n moby leases ls") echo "ID CREATED AT LABELS"; cat "$d/leases" ;;
        "-n moby leases rm --sync "*) sed -i "/^$6 /d" "$d/leases"; step "lease $6" ;;
        *) echo "not expected: ctr $*" >&2; return 99 ;;
    esac
}
KS_COPY=$d/state/image-copy KS_PENDING=$d/state/restart-pending KS_QUADLET_DIR=$d/state KS_STACK_PREFIX=km
df() { case "$*" in *avail*) printf 'Avail\n%s\n' "$(cat "$d/avail")" ;; *) printf 'Use%%\n 94%%\n' ;; esac; }
/usr/local/bin/kiwi-stack() { :; }
room() { KS_STACK_SERVICES=(km-app); KS_STACK_IMAGES=("$1"); ks_stack_make_room "$1"; }
systemctl() { [[ $1 != stop ]] || { step "$*"; return; }; [[ $* == "show -p KernelTimestamp --value" ]] || return 99; date -d "@$(cat "$d/kernel")" '+%a %Y-%m-%d %H:%M:%S %Z'; }
podman() { runtime "$@"; }; docker() { runtime "$@"; }; timeout() { shift; "$@"; }; sleep() { :; }
sync() { case "$1" in -f) for i in "$d"/images/*; do [[ ! -e $i || $(cat "$i") == dead ]] || echo whole > "$i"; done; step sync-images ;; *) command sync "$@" ;; esac; }
ks_replace() { [[ ! -e $d/full ]] || return 1; command mv -f "$1" "$2"; step "lines: $(tr '\n' ';' < "$2" | sed "s/ $(cat "$KS_BOOT_ID") [0-9]*//g")"; }
stat() { if [[ $1 == -c && $2 == %d ]]; then case ${*: -1} in "$d"*) echo 7 ;; *) echo "${OTHER:-7}" ;; esac; else command stat "$@"; fi; }
known() { KS_STACK_IMAGES=("$@"); trap 'echo "the role stopped: $BASH_COMMAND" >&2' ERR; set -E; ks_stack_pull; }       # (the trap of an apply)
KS_STACK_RUNTIME=$1; shift
"$@"
R
export d
fresh() { rm -rf "${d:?}"/{tags,images,layers,containers,registry,state,run,did,once}; mkdir -p "$d"/{tags,images,layers,containers,registry,state,run}; echo 0 > "$d/steps"; echo boot-1 > "$d/boot"; echo "[[Backing Filesystem extfs]]" > "$d/driver"; }
have() { echo "$2" > "$d/images/$1"; [[ -z ${3:-} ]] || echo "$1" > "$d/tags/$(printf '%s' "$3" | tr '/:' '__')"; }       # ID whole|torn [NAME]
at() { cat "$d/tags/$(printf '%s' "$1" | tr '/:' '__')" 2>/dev/null || echo none; }
offers() { echo "$2" > "$d/registry/$(printf '%s' "$1" | tr '/:' '__')"; }
go() { rc=0; out=$(bash "$d/rt" "$rt" "$@" 2>&1) || rc=$?; }
boots() { local i; for i in "$d"/images/*; do [[ ! -e $i || $(cat "$i") != torn ]] || echo dead > "$i"; done; echo "boot-$((RANDOM + 2))" > "$d/boot"; rm -rf "${d:?}/run"; mkdir "$d/run"; }
fail() { echo "$rt: $1"; echo "said: ${out:-}"; cat "$d/did" 2>/dev/null; head -v "$d"/tags/* "$d"/images/* 2>/dev/null; exit 1; }
# podman, a nearly full disk: an app stops and its image goes, so that the next one fits. The registry goes away right then, or
# the power does after any step: the app has an image all the same, the next one or its old one
rt=podman N=docker.io/library/app:2 O=docker.io/library/app:1
app() { fresh; rm -f "$d"/{goes,digest}; have old1 whole $O; echo old1 > "$d/containers/km-app"; offers $N new1; echo "${1:-250000000}" > "$d/avail"
    printf '[Container]\nImage=%s\n' $N > "$d/state/km-app.container"; echo docker.io/library/app@sha256:0ld > "$d/digest"; }
left() { local i n=0; for i in "$d"/state/image-copy*; do [[ ! -e $i ]] || n=$((n + 1)); done; echo $n; }
app; go room $N; [[ $(at $N) == new1 && $(cat "$d/images/new1") == whole && $(left) == 0 && ! -e $d/images/old1 ]] || fail "room: the next one came"
app; touch "$d/goes"; go room $N
[[ $(at $N) == old1 && $(cat "$d/images/old1") == whole && $(left) == 0 && $(cat "$d/state/pull-pending") == "$N" && ! -s $d/state/image-pulls ]] || fail "room: the registry went away"
[[ $out == *"runs on its earlier image again" ]] || fail "room: what is said"
last=$(cat "$d/steps")
cuts() { # here|away: the registry after the power cut. Both at the same time, each in a folder of its own
    local net=$1 cut again case id; export d=$d/$1; mkdir -p "$d"; cp "${d%/*}/rt" "$d/rt"
    for (( cut = 1; cut <= last; cut++ )); do for again in 0 1 2 3; do
    app; touch "$d/goes"; CUT=$cut go room $N; boots; rm "$d/goes"; case="room: cut after step $cut and $again after it, registry $net"
    [[ $net == here ]] && offers $N new1 || rm -f "$d"/registry/*
    if (( again )); then echo 0 > "$d/steps"; CUT=$again go known $N; boots; fi
    go ks_pulls_back; go known $N; id=$(at $N)
    [[ $id != none || ( $net == away && -e $d/containers/km-app && $(cat "$d/images/old1") == whole ) ]] || fail "$case: no image"
    [[ $id == none || $(cat "$d/images/$id") == whole ]] && [[ $(left) == 0 ]] || fail "$case: $id is torn"
    [[ $net == away || $id == new1 ]] || fail "$case: the next one is not here"
    done; done
}
# no room for a copy, and the registry has the old one still: its pull is written down like every other, so what a power cut
# leaves of it goes, and no container starts on it
olds() {
    local cut id; export d=$d/olds; mkdir -p "$d"; cp "${d%/*}/rt" "$d/rt"
    for (( cut = 0; cut <= 14; cut++ )); do
        app 150000000; offers docker.io/library/app@sha256:0ld old1; echo $N > "$d/goes"; CUT=$cut go room $N; boots; rm "$d/goes" "$d"/registry/*
        go ks_pulls_back; go known $N; id=$(at $N); case="room: the old one from the registry, cut after step $cut"
        (( cut )) || [[ $id == old1 ]] || fail "$case: no image"
        [[ $id == none || $(cat "$d/images/$id") == whole ]] || fail "$case: $id is torn"
    done
}
( cuts here ) & one=$!; ( cuts away ) & two=$!; ( olds ) & three=$!; wait $one; wait $two; wait $three
app 150000000; touch "$d/goes"; go room $N; [[ $(left) == 0 ]] && grep -q "stop km-app" "$d/did" || fail "room: none for a copy"
# an image no registry has goes only with a copy of it
app 150000000; rm "$d/digest"; go room $N; [[ $out == *"an image no registry has"* ]] && ! grep -qs "stop km-app" "$d/did" || fail "room: made here, and no copy"
app; rm "$d/digest"; touch "$d/goes"; go room $N; [[ $(at $N) == old1 ]] || fail "room: made here, and a copy"
rm -f "$d"/{goes,digest}
A=ghcr.io/k/vpn:1 B=docker.io/library/app:1

for rt in podman docker; do
    # a pull that brings another image: the line first, then the pull, the disk, and the line goes
    fresh; have old1 whole $A; offers $A new1; go ks_pull_image $A
    (( rc == 0 )) && [[ $(at $A) == new1 && $(cat "$d/images/new1") == whole && ! -s $d/state/image-pulls ]] || fail "a pull"
    [[ $(cut -d' ' -f2- "$d/did" | tr '\n' '|') == "lines: $A old1;|pull $A|sync-images|lines: |" ]] || fail "the order of a pull"
    # one that brings the same, or fails: nothing is written to the disk
    : > "$d/did"; go ks_pull_image $A; (( rc == 0 )) && ! grep -q sync-images "$d/did" && [[ ! -s $d/state/image-pulls ]] || fail "the same image"
    : > "$d/did"; rm -f "$d"/registry/*; go ks_pull_image $A; (( rc )) && ! grep -q sync-images "$d/did" && [[ $(at $A) == new1 && ! -s $d/state/image-pulls ]] || fail "a pull that fails"
    # the images on two file systems (docker, containerd): each once
    fresh; offers $A new1; OTHER=8 go ks_pull_image $A; [[ $(grep -c sync-images "$d/did") == $([[ $rt == docker ]] && echo 2 || echo 1) ]] || fail "each file system once"

    # the power goes after every step of a pull, and after every step of the way back, with the registry there and away
    for old in old1 none; do for net in here away; do
        for cut in 1 2 3 4; do for again in 0 1 2 3; do
            fresh; have other whole $B; [[ $old == none ]] || { have old1 whole $A; echo old1 > "$d/containers/km-vpn"; }; offers $A new1
            CUT=$cut go ks_pull_image $A
            boots; [[ $net == here ]] || rm -f "$d"/registry/*
            if (( again )); then echo 0 > "$d/steps"; CUT=$again go ks_pulls_back; boots; fi
            go ks_pulls_back; id=$(at $A); case="old $old, cut after step $cut and $again of the way back, registry $net"
            (( rc == 0 )) && [[ $(at $B) == other && ( ! -s $d/state/image-pulls || ( $cut != 4 && $(cut -d" " -f3- "$d/state/image-pulls") == "- - again" ) ) ]] || fail "$case: it ends"
            if (( cut < 4 )) && [[ $old != none ]]; then [[ $id == old1 ]] || fail "$case: the image from before"
            elif (( cut < 4 )); then [[ $id == none ]] || fail "$case: no image had the name"
            else [[ $id == new1 ]] || fail "$case: the pull was through"; fi
            [[ $id == none || $(cat "$d/images/$id") == whole ]] || fail "$case: $id is torn"
        done; done
        # and the next pull brings the new one whole
        offers $A new1; go ks_pull_image $A; [[ $(at $A) == new1 && $(cat "$d/images/new1") == whole ]] || fail "the pull after it"
    done; done

    # several of one pull: the one that came goes back, the other stays as it is
    fresh; have old1 whole $A; have old2 whole $B; go ks_pull_mark $A $B; have new1 torn $A; boots; go ks_pulls_back
    [[ $(at $A) == old1 && $(at $B) == old2 && ! -e $d/images/new1 && $(cat "$d/state/image-pulls") == "$B old2 - - again" ]] || fail "several of one pull"
    [[ $(cat "$d/run/images-said") == "$A: the power went while it was pulled. It is the image from before again (old1); the next update brings the new one" ]] || fail "what is said"
    # a name without a tag means latest, and not another tag of that repository; a registry's port is no tag
    C=localhost:5000/example/app; fresh; have other whole $C:testing; go ks_pull_mark $C
    [[ $(cut -d' ' -f1,2 "$d/state/image-pulls") == "$C none" ]] || fail "another tag of the repository"
    have last1 dead $C:latest; touch "$d/blind"; go ks_name_id $C; rm "$d/blind"; [[ $out == last1 ]] || fail "a name without a tag: $out"
    # the image from before cannot be read, and nothing came: it keeps its name
    fresh; have old1 dead $A; echo "$A old1 boot-0 1" > "$d/state/image-pulls"; touch "$d/blind"; go ks_pulls_back; rm "$d/blind"
    [[ $(at $A) == old1 && -e $d/images/old1 ]] || fail "the image from before cannot be read"
    # the disk is full after the pull: the line goes all the same, or a later start would take the image away that runs then
    fresh; have old1 whole $A; go ks_pull_mark $A; have new1 torn $A; touch "$d/full"; go ks_pulled 0 $A; rm "$d/full"
    [[ $(at $A) == new1 && $(cat "$d/images/new1") == whole && ! -e $d/state/image-pulls ]] || fail "a full disk"
    # the image from before is gone: what came goes all the same
    fresh; have old1 whole $A; go ks_pull_mark $A; rm "$d/images/old1"; have new1 torn $A; boots; go ks_pulls_back
    [[ $(at $A) == none && ! -e $d/images/new1 && $(cat "$d/run/images-said") == *"it is pulled again" ]] || fail "no image from before"
    # nothing came, and there was none before: not a word
    fresh; go ks_pull_mark $A; boots; go ks_pulls_back; [[ $(cut -d" " -f3- "$d/state/image-pulls") == "- - again" && ! -e $d/run/images-said && -z $out ]] || fail "nothing came"
    # a container is made of it: it stays, its name too, and it is said
    fresh; have old1 whole $A; go ks_pull_mark $A; have new1 torn $A; echo new1 > "$d/containers/theirs"; boots; go ks_pulls_back
    (( rc == 0 )) && [[ $(at $A) == new1 && -e $d/images/new1 && ! -s $d/state/image-pulls && $(cat "$d/run/images-said") == *"could not be removed: Error: image used"* ]] || fail "a container on it"
    # a start while a pull is under way: nothing happens. Its program was ended, and the power stayed: what came is written
    # to the disk and keeps its name, for the starts after it too
    fresh; have old1 whole $A; go ks_pull_mark $A; have new1 torn $A; mkdir -p "$d/proc/$(awk '{print $4}' "$d/state/image-pulls")"; go ks_pulls_back
    [[ $(at $A) == new1 && -s $d/state/image-pulls && $(cat "$d/images/new1") == torn && ! -e $d/run/images-said ]] || fail "a pull under way"
    rm -r "$d/proc"; go ks_pulls_back
    [[ $(at $A) == new1 && ! -s $d/state/image-pulls && $(cat "$d/images/new1") == whole && ! -e $d/run/images-said ]] || fail "its program was ended"
    # the runtime does not answer at the start: the line waits
    fresh; have old1 whole $A; go ks_pull_mark $A; have new1 torn $A; boots; touch "$d/silent"; go ks_pulls_back
    (( rc == 0 )) && [[ $(at $A) == new1 && -s $d/state/image-pulls ]] || fail "no answer"; rm "$d/silent"; go ks_pulls_back; [[ $(at $A) == old1 ]] || fail "it answers again"
    # an apply comes before the start: its first pull puts the others back first
    fresh; have old1 whole $A; have old2 whole $B; go ks_pull_mark $A; have new1 torn $A; boots; offers $B new2; go ks_pull_image $B
    [[ $(at $A) == old1 && $(at $B) == new2 && ! -s $d/state/image-pulls ]] || fail "another pull after the power cut"
    # Podman and Docker's older store: the layers are there and the image is not. The next pull is done twice, and no container
    # gets what came first
    line() { cat "$d/state/image-pulls" 2>/dev/null; }
    lost() { fresh; [[ $1 == none ]] || have "$1" whole $A; go ks_pull_mark $A; echo dead > "$d/layers/new1"; boots; go ks_pulls_back; offers $A new1; : > "$d/did"; }
    for blind in no yes; do for old in old1 none; do          # (Podman 6 cannot even read such an image)
        [[ $blind == no ]] || touch "$d/blind"
        back="tag old1 $A|"; [[ $old != none ]] || back="untag $A|"; [[ $rt:$old != docker:none ]] || back=''
        lost $old; [[ $(line) == "$A $old - - again" && $(at $A) == "$old" ]] || fail "$old: the next pull is done twice"
        boots; go ks_pulls_back; [[ $(line) == "$A $old - - again" ]] || fail "$old: also after another start"
        go ks_pull_image $A; (( rc == 0 )) && [[ $(at $A) == new1 && $(cat "$d/images/new1") == whole && -z $(line) ]] || fail "$old: pulled twice"
        [[ $(cut -d' ' -f2- "$d/did" | tr '\n' '|') == "lines: $A $old again;|pull $A|${back}rmi new1|pull $A|sync-images|lines: |" ]] || fail "$old: its order"
        # the power goes at every step of that, or only the program ends
        for cut in 1 2 3 4 5 6; do for power in goes stays; do
            lost $old; echo 0 > "$d/steps"; CUT=$cut go ks_pull_image $A; [[ $power == stays ]] || boots
            go ks_pulls_back; case="$old, cut after step $cut of a pull that is done twice, the power $power"; id=$(at $A)
            [[ $id == "$old" || ( $id == new1 && $(cat "$d/images/new1") == whole ) ]] || fail "$case: the name leads to $id"
            [[ $old == none || $id != none ]] || fail "$case: no image"
            go ks_pull_image $A; (( rc == 0 )) && [[ $(at $A) == new1 && $(cat "$d/images/new1") == whole && -z $(line) ]] || fail "$case: the pull after it"
        done; done
        # the registry does not answer, or not the second time: the image from before stays, and the next pull is done twice
        lost $old; rm "$d"/registry/*; go ks_pull_image $A
        (( rc )) && [[ $(at $A) == "$old" && $(line) == "$A $old - - again" ]] || fail "$old: no answer"
        lost $old; touch "$d/once"; go ks_pull_image $A
        (( rc )) && [[ $(at $A) == "$old" && $(line) == "$A $old - - again" && $out == *"dial tcp"* ]] || fail "$old: no answer the second time"
        # something uses what came: it stays, and is not used. (Docker cannot take the only name off such an image: docs/usage.md)
        lost $old; echo new1 > "$d/containers/theirs"; go ks_pull_image $A
        (( rc )) && [[ ( $(at $A) == "$old" || $rt:$old == docker:none ) && -e $d/images/new1 && $(line) == "$A $old - - again" && $out == *"could not be removed: Error: image used"* ]] || fail "$old: in use"
        lost $old; have new1 dead $B; go ks_pull_image $A
        (( rc )) && [[ ( $(at $A) == "$old" || $rt:$old == docker:none ) && $(at $B) == new1 && $out == *"it has another name, too" ]] || fail "$old: another name"
    done; done
    rm "$d/blind"
    # another image is pulled first: it may be made of the same layers, and is pulled twice as well
    lost old1; have b1 whole $B; offers $B new2; echo dead > "$d/layers/new2"; go ks_pull_image $B
    [[ $(at $B) == new2 && $(cat "$d/images/new2") == whole && $(line) == "$A old1 - - again" ]] || fail "another image first"
    go ks_pull_image $A; [[ $(at $A) == new1 && $(cat "$d/images/new1") == whole && -z $(line) ]] || fail "then the one that was cut"
    # the registry has the image from before again: the line goes, and nothing is removed
    lost old1; offers $A old1; go ks_pull_image $A; (( rc == 0 )) && [[ $(at $A) == old1 && -z $(line) ]] && ! grep -q "rmi\|sync" "$d/did" || fail "the image from before"
    # a name the stack no longer has: its line goes with the next apply
    lost old1; have b1 whole $B; go known $A $B; [[ $(line) == "$A old1 - - again" ]] || fail "the stack has the name"
    go known $B; (( rc == 0 )) && [[ -z $(line) ]] || fail "the stack no longer has the name"
    rm "$d/state/image-pulls"; go known $B; (( rc == 0 )) && [[ $out != *"the role stopped"* ]] || fail "no pull was written down: nothing to say"
    # several of one pull: one came, the registry of the other has an error. The one that came is settled, the other's line stays
    lost old1; have old2 whole $B; echo "$B old2 - - again" >> "$d/state/image-pulls"; go ks_pull_mark $A $B; have new1 dead $A; go ks_pulled 1 $A $B
    (( rc == 0 )) && [[ $(at $A) == new1 && $(cat "$d/images/new1") == whole && $(at $B) == old2 && $(line) == "$B old2 - - again" ]] || fail "one came, the other did not"
    # Docker's containerd store: the lease of the pull that was cut short goes, and only that one
    if [[ $rt == docker ]]; then
        T() { date -u -d "@$1" +%FT%TZ; }
        held() { fresh; mkdir -p "$d/proc"; echo "[[driver-type io.containerd.snapshotter.v1]]" > "$d/driver"; echo "btime ${1:-5000}" > "$d/proc/stat"; echo "${2:-5000}" > "$d/kernel"
            printf '%s\n' "container1 $(T 4000) -" "cut $(T 4000) containerd.io/gc.expire=$(T 32800),moby/prune.images=true" "now $(T 5100) containerd.io/gc.expire=$(T 33900),moby/prune.images=true" > "$d/leases"
            have old1 whole $A; go ks_pull_mark $A; }
        left() { cut -d' ' -f1 "$d/leases" | paste -sd' '; }
        held; boots; go ks_pulls_back; [[ $(left) == "container1 now" && ! -s $d/state/image-pulls ]] || fail "the lease of the cut pull: $(left)"
        held; go ks_pulls_back; [[ $(left) == "container1 cut now" ]] || fail "a pull that was ended by hand: $(left)"
        held; rm "$d/state/image-pulls"; boots; go ks_pulls_back; [[ $(left) == "container1 cut now" ]] || fail "no line: $(left)"
        held 5000 3900; boots; go ks_pulls_back; [[ $(left) == "container1 cut now" ]] || fail "the clock was set after the boot: $(left)"
        held 3900 5000; boots; go ks_pulls_back; [[ $(left) == "container1 cut now" ]] || fail "the clock was set back: $(left)"
        held; rm "$d/proc/stat"; boots; go ks_pulls_back; (( rc == 0 )) && [[ $(left) == "container1 cut now" && $out == *"no time of this boot"* && ! -s $d/state/image-pulls ]] || fail "no time"
        held; touch "$d/ctr-fails"; boots; go ks_pulls_back; rm "$d/ctr-fails"
        (( rc == 0 )) && [[ $out == *"its layers: ctr: cannot dial" && ! -s $d/state/image-pulls ]] || fail "ctr fails"
        held; echo "[[Backing Filesystem extfs]]" > "$d/driver"; boots; go ks_pulls_back; [[ $(left) == "container1 cut now" ]] || fail "the older store"
        # an image that came goes first, then what held its layers
        held; have new1 torn $A; boots; : > "$d/did"; go ks_pulls_back; [[ $(cut -d' ' -f2- "$d/did" | tr '\n' '|') == "rmi $A|tag old1 $A|lease cut|lines: |" ]] || fail "the order"
        rm -r "$d/proc" "$d/leases"
    fi
    # the line cannot be written: the pull goes on, and it is said
    fresh; offers $A new1; rmdir "$d/state"; : > "$d/state"; go ks_pull_image $A; rm -f "$d/state"
    (( rc == 0 )) && [[ $(at $A) == new1 && $out == *"could not write down that $A is pulled"* ]] || fail "no room for the line"
done
echo "a pull and the power: ok"
